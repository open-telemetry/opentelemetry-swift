/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import InstrumentationSemanticConventions
import OpenTelemetryApi
import Sessions

/// Holds the name of the screen the user is looking at, and reports each change.
///
/// One tracker serves the whole process. The UIKit and SwiftUI instrumentations feed it, and
/// `ScreenSpanProcessor` and `ScreenLogRecordProcessor` read it to stamp `app.screen.name` on
/// every span and log record. Applications that navigate by neither path call
/// `setCurrent(screen:)` themselves, which reports the screen as `manual`.
///
/// A change does three things, in this order: it records the transition, it emits one
/// `app.navigation.complete` event, and it posts `ScreenChangeNotification`. Setting the same
/// name again without a navigation type does nothing, so a screen that reappears without an
/// intervening screen produces no second event. A front end that knows the kind of navigation
/// passes it, and the event is emitted even when the name repeats, because a push of a second
/// instance of the same screen is still a navigation.
///
/// Each event carries `app.navigation.sequence`, its position within the current session, and
/// that session's `session.id`, so the number and the session always agree.
public final class ScreenTracker: @unchecked Sendable {
  /// Guards the screens and the navigation count, so a transition and its number are taken
  /// together and numbers rise in transition order. Never held while calling out: reading the
  /// session and saving the count both run observers, which may set the screen again.
  private let lock = NSLock()
  private var _currentScreen: String?
  private var _previousScreen: String?
  private var _currentScreenType: ScreenType?
  private var _recordsTimeToFirstDraw: Bool
  private var _tracksNavigation: Bool
  private let sessionManager: SessionManager?
  let navigationSequence: NavigationSequence

  /// - Parameters:
  ///   - recordsTimeToFirstDraw: Whether `recordTimeToFirstDraw` records a span.
  ///     Defaults to `true`.
  ///   - tracksNavigation: Whether the front ends follow the navigation stack and report
  ///     `app.navigation.type`. Defaults to `true`.
  ///   - sessionManager: The session that numbers navigations. Defaults to
  ///     `SessionManagerProvider.getInstance()`, read at each navigation.
  ///   - userDefaults: Where the navigation count persists across restarts. Defaults to
  ///     `.standard`. The tracker writes one key there.
  public init(recordsTimeToFirstDraw: Bool = true,
              tracksNavigation: Bool = true,
              sessionManager: SessionManager? = nil,
              userDefaults: UserDefaults = .standard) {
    _recordsTimeToFirstDraw = recordsTimeToFirstDraw
    _tracksNavigation = tracksNavigation
    self.sessionManager = sessionManager
    navigationSequence = NavigationSequence(defaults: userDefaults)
  }

  /// Whether a screen records an `app.screen.time_to_first_draw` span.
  ///
  /// The tracker holds this rather than either front end, so turning it off reaches UIKit and
  /// SwiftUI alike. Set it before the first screen appears.
  public var recordsTimeToFirstDraw: Bool {
    get { lock.withLock { _recordsTimeToFirstDraw } }
    set { lock.withLock { _recordsTimeToFirstDraw = newValue } }
  }

  /// Whether the front ends follow the navigation stack and report `app.navigation.type`.
  ///
  /// On by default. Turned off, the current screen is the last one to appear, a dismissed sheet
  /// leaves its name behind, and no event carries a navigation type. The UIKit front end reads
  /// this at install, so set it before installing.
  public var tracksNavigation: Bool {
    get { lock.withLock { _tracksNavigation } }
    set { lock.withLock { _tracksNavigation = newValue } }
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

  /// Records that `screen` is now visible.
  ///
  /// - Parameters:
  ///   - screen: The new screen name. Ignored when it already is the current screen.
  ///   - type: What reported it. Defaults to `.manual`, for a screen the application reports
  ///     itself; the UIKit and SwiftUI front ends pass their own type.
  ///   - navigation: How the user got there, when known. Ignored when `tracksNavigation` is
  ///     off. With a value, the event is emitted even if `screen` is already current.
  ///   - timestamp: When the screen appeared. Defaults to now.
  ///   - logger: Where to emit `app.navigation.complete`. Defaults to the scope for `type`.
  ///   - attributes: Extra attributes for the event.
  public func setCurrent(screen: String,
                         type: ScreenType = .manual,
                         navigation: NavigationType? = nil,
                         timestamp: Date = Date(),
                         logger: Logger? = nil,
                         attributes: [String: AttributeValue] = [:]) {
    // Read before taking `lock`: starting a session emits events that `ScreenLogRecordProcessor`
    // stamps by reading `currentScreen`, and posts a notification whose observers may set the
    // screen again.
    let sessionManager = self.sessionManager ?? SessionManagerProvider.getInstance()
    let readSession = sessionManager.getSession()
    let numbered: (previous: String?, navigation: NavigationType?, session: Session, sequence: Int)? = lock.withLock {
      // The first screen of the process is `initial` unless the caller says otherwise.
      let navigation = _tracksNavigation ? navigation ?? (_currentScreen == nil ? .initial : nil) : nil
      guard _currentScreen != screen || navigation != nil else { return nil }
      _previousScreen = _currentScreen
      _currentScreen = screen
      _currentScreenType = type
      // A session started since the read above takes this number, so a late transition never
      // numbers an old session after a newer one has started counting.
      let session = sessionManager.peekSession() ?? readSession
      return (_previousScreen, navigation, session, navigationSequence.next(sessionId: session.id))
    }
    guard let numbered else { return }

    emitNavigationComplete(screen: screen,
                           previousScreen: numbered.previous,
                           session: numbered.session,
                           sequence: numbered.sequence,
                           navigation: numbered.navigation,
                           type: type,
                           timestamp: timestamp,
                           logger: logger ?? Self.logger(for: type),
                           attributes: attributes)

    NotificationCenter.default.post(name: ScreenChangeNotification, object: screen)
  }

  /// Emits one `app.navigation.complete` event, matching `opentelemetry-android`.
  ///
  /// The event carries its own `app.screen.name` and the session it was numbered in. The
  /// processors keep attributes a record already has, and by the time they run, another
  /// navigation or a new session may have replaced what they would read.
  private func emitNavigationComplete(screen: String,
                                      previousScreen: String?,
                                      session: Session,
                                      sequence: Int,
                                      navigation: NavigationType?,
                                      type: ScreenType,
                                      timestamp: Date,
                                      logger: Logger,
                                      attributes: [String: AttributeValue]) {
    var eventAttributes = attributes.merging(session.samplingAttributes) { _, sessionValue in sessionValue }
    eventAttributes[SemanticConventions.App.screenName.rawValue] = .string(screen)
    eventAttributes[FederatedSemanticConventions.App.navigationDestinationName.rawValue] = .string(screen)
    eventAttributes[FederatedSemanticConventions.App.screenType.rawValue] = .string(type.attributeValue)
    eventAttributes[FederatedSemanticConventions.App.navigationSequence.rawValue] = .int(sequence)
    if let previousScreen {
      eventAttributes[FederatedSemanticConventions.App.screenPreviousName.rawValue] = .string(previousScreen)
    }
    if let navigation {
      eventAttributes[FederatedSemanticConventions.App.navigationType.rawValue] = .string(navigation.attributeValue)
    }

    logger.logRecordBuilder()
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
    guard recordsTimeToFirstDraw else { return }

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
