/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import InstrumentationSemanticConventions
import OpenTelemetryApi
import Sessions

/// Holds the screens on display, names the one the user is looking at, and reports each change.
///
/// One tracker serves the whole process. `ScreenInstrumentation.install(configuration:)` creates
/// it, the UIKit and SwiftUI instrumentations feed it, and `ScreenSpanProcessor` and
/// `ScreenLogRecordProcessor` read it to stamp `app.screen.name` on every span and log record.
/// Applications that navigate by neither path call `setCurrent(screen:)` themselves, which
/// reports the screen as `manual`.
///
/// Both front ends report into one stack. Each screen they report is an entry, held weakly
/// through the object that shows it: a view controller, or the state SwiftUI keeps for a view.
/// The current screen is the entry that most recently appeared among those still visible, so a
/// screen leaving, however it leaves, makes the one beneath it current again, and a late report
/// from one front end never replaces a newer screen from the other.
///
/// A change does three things, in this order: it records the transition, it emits one
/// `app.navigation.complete` event, and it posts `ScreenChangeNotification`. The event is emitted
/// for every `setCurrent(screen:)` call that changes the screen, and for changes the front ends
/// detect only when `recordsNavigation` is on.
///
/// Each event carries `app.navigation.sequence`, its position within the current session, and
/// that session's `session.id`, so the number and the session always agree.
public final class ScreenTracker: @unchecked Sendable {
  /// One screen a front end or `setCurrent(screen:)` reported.
  private final class Entry {
    weak var owner: AnyObject?
    var screen: String
    let type: ScreenType
    var attributes: [String: AttributeValue]
    var isVisible = true
    /// When this screen last appeared, in appearance order. The current screen is the visible
    /// entry with the highest.
    var shownAt: Int
    /// Where this screen stood when it was last current, or `nil` if it never was. Screens
    /// dropped since that appeared after it were above it, so their number tells a pop from a pop
    /// to an earlier screen.
    var shownWhenCurrent: Int?
    /// How the user got here, from the front end that reported it, used when it becomes current.
    var navigation: NavigationType?
    /// Screens that must leave before this one can be current.
    var waitsFor: [Entry] = []

    init(owner: AnyObject, screen: String, type: ScreenType, attributes: [String: AttributeValue], shownAt: Int) {
      self.owner = owner
      self.screen = screen
      self.type = type
      self.attributes = attributes
      self.shownAt = shownAt
    }
  }

  /// A navigation type that labels the next change, from a front end that sees the cause
  /// before the screens report it.
  private struct Expectation {
    let type: NavigationType
    let labelsNewScreens: Bool
    /// Tells this expectation's checks from those of the one it replaced.
    let id: Int
    /// The checks that ran on time since it was set, each one `expectationCheckInterval` the
    /// main thread was free to show another screen.
    var checksOnTime = 0
  }

  /// One change to report, taken under `lock` and reported after it.
  private struct Change {
    let screen: String
    let previous: String?
    let type: ScreenType
    let navigation: NavigationType?
    let attributes: [String: AttributeValue]
    let numbered: (session: Session, sequence: Int)?
  }

  /// Owns the one entry that `setCurrent(screen:)` reports.
  private final class ManualScreen {}

  /// Entries kept at once. A screen that leaves without a callback is dropped when its owner is
  /// freed, but one kept alive off screen would otherwise stay forever.
  static let maxEntries = 64

  /// How long an expectation waits for the change it labels, counted only while the main thread
  /// is free. A SwiftUI pop or dismissal is decided about 0.6 seconds after the navigation state
  /// changes. A hang between the change and the screen it leads to delays that screen, so it
  /// does not use up the wait.
  static let expectationLifetime: TimeInterval = 2.0

  /// How often a waiting expectation checks that the main thread is free. A check that runs more
  /// than this late ran after a hang, and does not count toward `expectationLifetime`.
  static let expectationCheckInterval: TimeInterval = 0.5

  /// Runs a block on the main queue after a delay, passing it the time it runs.
  typealias Schedule = (TimeInterval, @escaping @Sendable (Date) -> Void) -> Void

  static func scheduleOnMainQueue(_ delay: TimeInterval, _ block: @escaping @Sendable (Date) -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { block(Date()) }
  }

  /// Guards every field below, so a transition and its number are taken together and numbers
  /// rise in transition order. Never held while calling out: reading the session and saving the
  /// count both run observers, which may change the screen again.
  private let lock = NSLock()
  private var entries: [Entry] = []
  private var current: Entry?
  private var _currentScreen: String?
  private var _previousScreen: String?
  private var _currentScreenType: ScreenType?
  private var currentSince: Date?
  private var appearances = 0
  /// When each entry dropped since the last change had appeared. A returning screen counts those
  /// that were above it to tell a pop from a pop to an earlier screen.
  private var droppedSinceChange: [Int] = []
  private var expectation: Expectation?
  private var expectationsSet = 0
  private let manualScreen = ManualScreen()
  private let schedule: Schedule

  private let sessionManager: SessionManager?
  let navigationSequence: NavigationSequence

  /// Whether the front ends emit `app.navigation.complete` for the changes they detect.
  public let recordsNavigation: Bool

  /// Whether the front ends measure `app.screen.time_to_first_draw`.
  public let recordsTimeToFirstDraw: Bool

  /// - Parameters:
  ///   - configuration: Which signals the front ends record.
  ///   - sessionManager: The session that numbers navigations. Defaults to
  ///     `SessionManagerProvider.getInstance()`, read at each navigation.
  ///   - userDefaults: Where the navigation count persists across restarts. The tracker writes
  ///     one key there.
  ///   - schedule: Runs the checks that expire an expectation. Defaults to the main queue.
  init(configuration: ScreenInstrumentationConfiguration = .init(),
       sessionManager: SessionManager? = nil,
       userDefaults: UserDefaults = .standard,
       schedule: @escaping Schedule = ScreenTracker.scheduleOnMainQueue) {
    recordsNavigation = configuration.recordsNavigation
    recordsTimeToFirstDraw = configuration.recordsTimeToFirstDraw
    self.sessionManager = sessionManager
    navigationSequence = NavigationSequence(defaults: userDefaults)
    self.schedule = schedule
  }

  /// The screen the user is looking at, or `nil` before the first screen appears.
  public var currentScreen: String? {
    lock.withLock { _currentScreen }
  }

  /// What reported `currentScreen`, or `nil` before the first screen appears.
  public var currentScreenType: ScreenType? {
    lock.withLock { _currentScreenType }
  }

  /// The screen that was visible before `currentScreen`.
  public var previousScreen: String? {
    lock.withLock { _previousScreen }
  }

  /// Records that `screen` is now visible, and emits `app.navigation.complete` whatever
  /// `recordsNavigation` says.
  ///
  /// The screen stays current until a front end reports a newer one or another call replaces
  /// it. When a screen that appeared after it leaves, it is current again. Setting the current
  /// name again without a navigation type does nothing.
  ///
  /// - Parameters:
  ///   - screen: A stable name for the screen.
  ///   - type: What reported the screen. Defaults to `manual`.
  ///   - navigation: How the user got there, when known. With a value, the event is emitted even
  ///     if `screen` is already current.
  ///   - timestamp: When the screen appeared. Defaults to now.
  ///   - attributes: Extra attributes for the event.
  public func setCurrent(screen: String,
                         type: ScreenType = .manual,
                         navigation: NavigationType? = nil,
                         timestamp: Date = Date(),
                         attributes: [String: AttributeValue] = [:]) {
    let session = readSession()
    let change: Change? = lock.withLock {
      guard _currentScreen != screen || navigation != nil else { return nil }
      entries.removeAll { $0.owner === manualScreen }
      appearances += 1
      let entry = Entry(owner: manualScreen, screen: screen, type: type, attributes: attributes, shownAt: appearances)
      entries.append(entry)
      trimEntries()
      return makeCurrent(entry,
                         at: timestamp,
                         navigation: navigation ?? (_currentScreen == nil ? .initial : nil),
                         emits: true,
                         session: session)
    }
    report(change, timestamp: timestamp)
  }

  /// Records that the screen `owner` shows appeared.
  ///
  /// A new screen goes on top of the stack and becomes current. A screen already in the stack is
  /// visible again, and becomes current unless it waits for screens above it to leave.
  ///
  /// - Parameters:
  ///   - owner: The object whose lifetime is the screen's, held weakly.
  ///   - navigation: How the user got here, when the front end knows.
  ///   - waitsForCoveringScreens: Whether a returning screen stays behind the visible screens a
  ///     front end reported over it, from either front end, until they leave. SwiftUI reports a
  ///     returning screen before the one above it leaves, while the user can still cancel the
  ///     gesture. Screens set with `setCurrent(screen:)` never block it.
  /// - Returns: Whether the screen is waiting for screens above it to leave.
  @discardableResult
  func appear(_ owner: AnyObject,
              screen: String,
              type: ScreenType,
              navigation: NavigationType?,
              attributes: [String: AttributeValue] = [:],
              waitsForCoveringScreens: Bool = false,
              timestamp: Date = Date()) -> Bool {
    let session = recordsNavigation ? readSession() : nil
    var isWaiting = false
    let change: Change? = lock.withLock {
      appearances += 1
      if let entry = entries.first(where: { $0.owner === owner }) {
        entry.waitsFor = waitsForCoveringScreens
          ? entries.filter { $0.owner !== manualScreen && $0.shownAt > entry.shownAt && $0.isVisible && $0.owner != nil }
          : []
        isWaiting = !entry.waitsFor.isEmpty
        entry.screen = screen
        entry.attributes = attributes
        entry.isVisible = true
        entry.shownAt = appearances
        entry.navigation = navigation ?? entry.navigation
      } else {
        let entry = Entry(owner: owner, screen: screen, type: type, attributes: attributes, shownAt: appearances)
        entry.navigation = navigation
        entries.append(entry)
        trimEntries()
      }
      return settle(session: session, now: timestamp)
    }
    report(change, timestamp: timestamp)
    return isWaiting
  }

  /// Records that the screen `owner` shows disappeared.
  ///
  /// - Parameters:
  ///   - removed: Whether the screen is gone for good, such as a popped or dismissed view
  ///     controller. A covered screen stays in the stack, hidden, until it appears again or its
  ///     owner is freed.
  ///   - revealing: How the user gets to the screen this one reveals, when the front end knows.
  ///   - settles: Whether to pick the current screen now. A front end that learns only later
  ///     whether the screen was removed passes `false`, and calls `resolve(timestamp:)` then.
  func disappear(_ owner: AnyObject,
                 removed: Bool,
                 revealing navigation: NavigationType? = nil,
                 settles: Bool = true,
                 timestamp: Date = Date()) {
    let session = recordsNavigation ? readSession() : nil
    var expectationID: Int?
    let change: Change? = lock.withLock {
      guard let entry = entries.first(where: { $0.owner === owner }) else { return nil }
      // A UIKit screen popped from over a returning SwiftUI screen gets no later callback that
      // would settle, so its own disappearance lets the waiting screen become current.
      let unblocks = entry.type == .uikit && entries.contains { $0.isVisible && $0.waitsFor.contains { $0 === entry } }
      entry.isVisible = false
      entry.navigation = nil
      if removed {
        drop(entry)
      }
      if let navigation {
        expectationID = setExpectation(navigation, labelsNewScreens: false)
      }
      return settles || unblocks ? settle(session: session, now: timestamp) : nil
    }
    report(change, timestamp: timestamp)
    if let expectationID {
      scheduleExpectationCheck(expectationID, due: timestamp.addingTimeInterval(Self.expectationCheckInterval))
    }
  }

  /// Picks the current screen again, after dropping screens whose owners were freed.
  func resolve(timestamp: Date = Date()) {
    let session = recordsNavigation ? readSession() : nil
    let change: Change? = lock.withLock { settle(session: session, now: timestamp) }
    report(change, timestamp: timestamp)
  }

  /// When the time to first draw of a screen built at `loadTime` and shown at `shownTime` starts.
  ///
  /// A screen built before the current screen became current, such as a tab built at launch or
  /// a destination built with the link that leads to it, was waiting rather than loading for the
  /// user, so its time starts when it is shown.
  func firstDrawStart(loadTime: Date, shownTime: Date) -> Date {
    lock.withLock {
      guard let currentSince, loadTime < currentSince else { return loadTime }
      return shownTime
    }
  }

  /// Labels the next change with `type`, as a front end does when it sees the cause before the
  /// screens report it.
  ///
  /// - Parameter labelsNewScreens: Whether a new screen may take the label, or only a screen the
  ///   change returns to.
  func expect(_ type: NavigationType, labelsNewScreens: Bool = true, now: Date = Date()) {
    let id = lock.withLock { setExpectation(type, labelsNewScreens: labelsNewScreens) }
    scheduleExpectationCheck(id, due: now.addingTimeInterval(Self.expectationCheckInterval))
  }

  /// Counts a check toward the expectation's lifetime if it ran on time, drops the expectation
  /// once the lifetime is used up, and schedules the next check otherwise.
  private func checkExpectation(_ id: Int, due: Date, now: Date) {
    let isWaiting: Bool = lock.withLock {
      guard var expectation, expectation.id == id else { return false }
      if now.timeIntervalSince(due) <= Self.expectationCheckInterval {
        expectation.checksOnTime += 1
      }
      guard Double(expectation.checksOnTime) * Self.expectationCheckInterval < Self.expectationLifetime else {
        self.expectation = nil
        return false
      }
      self.expectation = expectation
      return true
    }
    if isWaiting {
      scheduleExpectationCheck(id, due: now.addingTimeInterval(Self.expectationCheckInterval))
    }
  }

  private func scheduleExpectationCheck(_ id: Int, due: Date) {
    schedule(Self.expectationCheckInterval) { [weak self] now in
      self?.checkExpectation(id, due: due, now: now)
    }
  }

  // MARK: - Under the lock

  /// Makes the newest visible screen current, if it changed. Call with `lock` held.
  private func settle(session: Session?, now: Date) -> Change? {
    for entry in entries where entry.owner == nil {
      drop(entry)
    }
    let candidates = entries.filter { entry in
      entry.isVisible && !entry.waitsFor.contains { blocker in
        blocker.isVisible && blocker.owner != nil && entries.contains { $0 === blocker }
      }
    }
    guard let top = candidates.max(by: { $0.shownAt < $1.shownAt }) else { return nil }
    top.waitsFor = []
    guard top !== current || top.screen != _currentScreen else {
      top.navigation = nil
      return nil
    }

    let navigation: NavigationType?
    if _currentScreen == nil {
      navigation = consumeExpectation(returning: false) ?? top.navigation ?? .initial
    } else if let shownWhenCurrent = top.shownWhenCurrent {
      navigation = consumeExpectation(returning: true)
        ?? top.navigation
        ?? Self.navigation(removing: droppedSinceChange.filter { $0 > shownWhenCurrent }.count)
    } else {
      navigation = consumeExpectation(returning: false) ?? top.navigation
    }
    return makeCurrent(top, at: now, navigation: navigation, emits: recordsNavigation, session: session)
  }

  /// Records `entry` as current and takes its number when it emits. Call with `lock` held.
  private func makeCurrent(_ entry: Entry,
                           at timestamp: Date,
                           navigation: NavigationType?,
                           emits: Bool,
                           session readSession: Session?) -> Change {
    currentSince = timestamp
    _previousScreen = _currentScreen
    _currentScreen = entry.screen
    _currentScreenType = entry.type
    current = entry
    entry.shownWhenCurrent = entry.shownAt
    entry.navigation = nil
    droppedSinceChange = []

    var numbered: (session: Session, sequence: Int)?
    if emits, let readSession {
      // A session started since the read takes this number, so a late transition never
      // numbers an old session after a newer one has started counting.
      let session = (sessionManager ?? SessionManagerProvider.getInstance()).peekSession() ?? readSession
      numbered = (session, navigationSequence.next(sessionId: session.id))
    }
    return Change(screen: entry.screen,
                  previous: _previousScreen,
                  type: entry.type,
                  navigation: navigation,
                  attributes: entry.attributes,
                  numbered: numbered)
  }

  /// Removes `entry` from the stack. Call with `lock` held.
  private func drop(_ entry: Entry) {
    guard let index = entries.firstIndex(where: { $0 === entry }) else { return }
    entries.remove(at: index)
    droppedSinceChange.append(entry.shownAt)
  }

  /// Keeps the stack within `maxEntries`, dropping the oldest hidden screens first. Call with
  /// `lock` held.
  private func trimEntries() {
    while entries.count > Self.maxEntries {
      let others = entries.filter { $0 !== current }
      guard let oldest = others.filter({ !$0.isVisible }).min(by: { $0.shownAt < $1.shownAt })
        ?? others.min(by: { $0.shownAt < $1.shownAt }),
        let index = entries.firstIndex(where: { $0 === oldest }) else { return }
      entries.remove(at: index)
    }
  }

  /// Replaces the expectation, and returns the id its checks carry. Call with `lock` held.
  private func setExpectation(_ type: NavigationType, labelsNewScreens: Bool) -> Int {
    expectationsSet += 1
    expectation = Expectation(type: type, labelsNewScreens: labelsNewScreens, id: expectationsSet)
    return expectationsSet
  }

  /// Takes the expectation if it may label this change. Call with `lock` held.
  private func consumeExpectation(returning: Bool) -> NavigationType? {
    guard let expectation, returning || expectation.labelsNewScreens else { return nil }
    self.expectation = nil
    return expectation.type
  }

  /// The kind of navigation that removing `count` screens makes.
  static func navigation(removing count: Int) -> NavigationType? {
    switch count {
    case ..<1: nil
    case 1: .pop
    default: .popTo
    }
  }

  // MARK: - Reporting

  /// Reads the session before taking `lock`: starting a session emits events that
  /// `ScreenLogRecordProcessor` stamps by reading `currentScreen`, and posts a notification whose
  /// observers may change the screen again.
  private func readSession() -> Session {
    (sessionManager ?? SessionManagerProvider.getInstance()).getSession()
  }

  private func report(_ change: Change?, timestamp: Date) {
    guard let change else { return }
    if let numbered = change.numbered {
      emitNavigationComplete(change, session: numbered.session, sequence: numbered.sequence, timestamp: timestamp)
    }
    NotificationCenter.default.post(name: ScreenChangeNotification, object: change.screen)
  }

  /// Emits one `app.navigation.complete` event, matching `opentelemetry-android`.
  ///
  /// The event carries its own `app.screen.name` and the session it was numbered in. The
  /// processors keep attributes a record already has, and by the time they run, another
  /// navigation or a new session may have replaced what they would read.
  private func emitNavigationComplete(_ change: Change, session: Session, sequence: Int, timestamp: Date) {
    var eventAttributes = change.attributes.merging(session.samplingAttributes) { _, sessionValue in sessionValue }
    eventAttributes[SemanticConventions.App.screenName.rawValue] = .string(change.screen)
    eventAttributes[FederatedSemanticConventions.App.navigationDestinationName.rawValue] = .string(change.screen)
    eventAttributes[FederatedSemanticConventions.App.screenType.rawValue] = .string(change.type.attributeValue)
    eventAttributes[FederatedSemanticConventions.App.navigationSequence.rawValue] = .int(sequence)
    if let previous = change.previous {
      eventAttributes[FederatedSemanticConventions.App.screenPreviousName.rawValue] = .string(previous)
    }
    if let navigation = change.navigation {
      eventAttributes[FederatedSemanticConventions.App.navigationType.rawValue] = .string(navigation.attributeValue)
    }

    Self.logger(for: change.type).logRecordBuilder()
      .setEventName(FederatedSemanticConventions.EventName.appNavigationComplete.rawValue)
      .setTimestamp(timestamp)
      .setAttributes(eventAttributes)
      .emit()
  }

  private static func logger(for type: ScreenType) -> Logger {
    OpenTelemetry.instance.loggerProvider.get(instrumentationScopeName: type.scope)
  }

  private static func tracer(for type: ScreenType) -> Tracer {
    OpenTelemetry.instance.tracerProvider.get(instrumentationName: type.scope)
  }

  /// Records one `app.screen.time_to_first_draw` span, from a screen's creation to the first
  /// frame that displayed it.
  ///
  /// It records whatever `recordsTimeToFirstDraw` says, which only stops the front ends from
  /// measuring.
  ///
  /// The span is a root. It is built after the frame, so whatever span is active then did not
  /// cause the screen.
  ///
  /// The caller owns the "first" part: it must call this once per screen instance. UIKit keeps
  /// that flag on the view controller, SwiftUI in `@State`, so two windows showing the same
  /// screen each report their own span.
  public func recordTimeToFirstDraw(screen: String,
                                    type: ScreenType,
                                    loadTime: Date,
                                    drawTime: Date,
                                    attributes: [String: AttributeValue] = [:]) {
    let builder = Self.tracer(for: type)
      .spanBuilder(spanName: FederatedSemanticConventions.SpanName.appScreenTimeToFirstDraw.rawValue)
      .setNoParent()
      .setStartTime(time: loadTime)
      .setAttribute(key: SemanticConventions.App.screenName.rawValue, value: screen)
      .setAttribute(key: FederatedSemanticConventions.App.screenType.rawValue, value: type.attributeValue)

    for (key, value) in attributes {
      builder.setAttribute(key: key, value: value)
    }

    builder.startSpan().end(time: drawTime)
  }
}
