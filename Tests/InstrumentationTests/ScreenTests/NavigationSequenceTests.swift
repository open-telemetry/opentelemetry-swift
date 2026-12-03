/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import InstrumentationSemanticConventions
import OpenTelemetryApi
@testable import OpenTelemetrySdk
@testable import ScreenInstrumentation
import Sessions
import XCTest

final class NavigationSequenceTests: XCTestCase {
  private var logs: RecordingLogRecordProcessor!
  private var persistence: InMemorySessionPersistence!
  private var sessionManager: SessionManager!
  private var suiteName: String!
  private var defaults: UserDefaults!

  override func setUpWithError() throws {
    try super.setUpWithError()
    logs = ScreenTestFixtures.registerRecordingProviders().logs
    persistence = InMemorySessionPersistence()
    sessionManager = try SessionManager(persistence: persistence)
    suiteName = "NavigationSequenceTests.\(UUID().uuidString)"
    defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suiteName)
    super.tearDown()
  }

  func testFirstNavigationInASessionIsOne() {
    makeTracker().setCurrent(screen: "Stories", type: .uikit)

    XCTAssertEqual(sequences(), [1])
  }

  func testNumbersEachNavigationInOrder() {
    let tracker = makeTracker()
    tracker.setCurrent(screen: "Stories", type: .uikit)
    tracker.setCurrent(screen: "Comments", type: .uikit)
    tracker.setCurrent(screen: "Stories", type: .swiftui)

    XCTAssertEqual(sequences(), [1, 2, 3])
  }

  func testSettingTheSameScreenUsesNoNumber() {
    let tracker = makeTracker()
    tracker.setCurrent(screen: "Stories", type: .uikit)
    tracker.setCurrent(screen: "Stories", type: .uikit)
    tracker.setCurrent(screen: "Comments", type: .uikit)

    XCTAssertEqual(sequences(), [1, 2])
  }

  func testStartsAgainAtOneInANewSession() {
    let tracker = makeTracker()
    tracker.setCurrent(screen: "Stories", type: .uikit)
    tracker.setCurrent(screen: "Comments", type: .uikit)

    sessionManager.resetSession()
    tracker.setCurrent(screen: "Settings", type: .uikit)

    XCTAssertEqual(sequences(), [1, 2, 1])
  }

  func testContinuesAcrossARestartThatResumesTheSession() throws {
    let tracker = makeTracker()
    tracker.setCurrent(screen: "Stories", type: .uikit)
    tracker.setCurrent(screen: "Comments", type: .uikit)
    let sessionId = sessionManager.getSession().id
    drainMainQueue()

    let relaunchedManager = try SessionManager(persistence: persistence)
    XCTAssertEqual(relaunchedManager.getSession().id, sessionId)
    ScreenTracker(sessionManager: relaunchedManager, userDefaults: defaults)
      .setCurrent(screen: "Stories", type: .uikit)

    XCTAssertEqual(sequences(), [1, 2, 3])
  }

  func testKeepsOneKeyAcrossSessions() {
    let tracker = makeTracker()
    for screen in ["Stories", "Comments", "Settings"] {
      tracker.setCurrent(screen: screen, type: .uikit)
      sessionManager.resetSession()
    }
    drainMainQueue()

    let keys = defaults.persistentDomain(forName: suiteName)?.keys.sorted() ?? []
    XCTAssertEqual(keys, [NavigationSequence.defaultsKey])
  }

  func testCountsTheSessionTheEventIsStampedWith() throws {
    let recording = RecordingLogRecordProcessor()
    OpenTelemetry.registerLoggerProvider(loggerProvider: LoggerProviderBuilder()
      .with(processors: [SessionLogRecordProcessor(nextProcessor: recording, sessionManager: sessionManager)])
      .build())
    let tracker = makeTracker()
    tracker.setCurrent(screen: "Stories", type: .uikit)
    sessionManager.resetSession()
    tracker.setCurrent(screen: "Comments", type: .uikit)

    let events = recording.records.filter {
      $0.eventName == FederatedSemanticConventions.EventName.appNavigationComplete.rawValue
    }
    XCTAssertEqual(events.count, 2)
    let sessionIds = events.map { ScreenTestFixtures.string($0.attributes[SemanticConventions.Session.id.rawValue]) }
    XCTAssertNotNil(sessionIds[0])
    XCTAssertNotEqual(sessionIds[0], sessionIds[1])
    XCTAssertEqual(events.map { sequence($0) }, [1, 1])
  }

  func testEventCarriesTheSessionItWasNumberedInOverTheProcessors() throws {
    let recording = RecordingLogRecordProcessor()
    let otherManager = try SessionManager(persistence: InMemorySessionPersistence())
    OpenTelemetry.registerLoggerProvider(loggerProvider: LoggerProviderBuilder()
      .with(processors: [SessionLogRecordProcessor(nextProcessor: recording, sessionManager: otherManager)])
      .build())

    makeTracker().setCurrent(screen: "Stories", type: .uikit)

    let event = try XCTUnwrap(recording.records.first {
      $0.eventName == FederatedSemanticConventions.EventName.appNavigationComplete.rawValue
    })
    let session = try XCTUnwrap(sessionManager.peekSession())
    XCTAssertEqual(ScreenTestFixtures.string(event.attributes[SemanticConventions.Session.id.rawValue]), session.id)
    XCTAssertEqual(ScreenTestFixtures.string(event.attributes[SessionConstants.sessionSamplingDecision]),
                   session.samplingDecision.rawValue)
    XCTAssertEqual(sequence(event), 1)
  }

  func testConcurrentChangesNumberTransitionsInOrder() {
    let tracker = makeTracker()
    let names = (0 ..< 200).map { "Screen\($0)" }
    let group = DispatchGroup()
    for name in names {
      DispatchQueue.global().async(group: group) {
        tracker.setCurrent(screen: name, type: .uikit)
      }
    }
    group.wait()

    let events = navigationEventsInSequenceOrder()
    let expectedSequences: [Int?] = Array(1 ... names.count)
    XCTAssertEqual(events.map { sequence($0) }, expectedSequences)

    // Read in sequence order, each event leaves the screen the one before it entered.
    let destinations = events.map {
      ScreenTestFixtures.string($0.attributes[FederatedSemanticConventions.App.navigationDestinationName.rawValue])
    }
    let previousNames = events.map {
      ScreenTestFixtures.string($0.attributes[FederatedSemanticConventions.App.screenPreviousName.rawValue])
    }
    XCTAssertEqual(previousNames, [nil] + destinations.dropLast())
  }

  func testANavigationFromAUserDefaultsObserverCompletes() throws {
    try skipWithoutUserDefaultsChangeNotifications()
    let tracker = makeTracker()
    let nested = expectation(description: "the observer's navigation")
    let observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                          object: defaults,
                                                          queue: nil) { _ in
      guard tracker.currentScreen == "Stories" else { return }
      tracker.setCurrent(screen: "Comments", type: .uikit)
      nested.fulfill()
    }
    defer { NotificationCenter.default.removeObserver(observer) }

    DispatchQueue.global().async {
      tracker.setCurrent(screen: "Stories", type: .uikit)
    }

    wait(for: [nested], timeout: 10)
    drainMainQueue()
    XCTAssertEqual(sequences(), [1, 2])
  }

  func testConcurrentNavigationsBesideAMainQueueUserDefaultsObserverComplete() throws {
    try skipWithoutUserDefaultsChangeNotifications()
    let tracker = makeTracker()
    let observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                          object: defaults,
                                                          queue: .main) { _ in
      _ = tracker.currentScreen
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    let count = 100

    let worker = expectation(description: "the worker's navigations")
    DispatchQueue.global().async {
      for index in 0 ..< count {
        tracker.setCurrent(screen: "Worker\(index)", type: .uikit)
      }
      worker.fulfill()
    }
    for index in 0 ..< count {
      tracker.setCurrent(screen: "Main\(index)", type: .uikit)
    }

    wait(for: [worker], timeout: 10)
    XCTAssertEqual(sequences().count, 2 * count)

    // The saves wait for the main queue, so drain them before the observer goes.
    drainMainQueue()
  }

  func testANavigationFromAnotherThreadNotifiesUserDefaultsObserversOnTheMainThread() throws {
    try skipWithoutUserDefaultsChangeNotifications()
    let tracker = makeTracker()
    let notified = expectation(description: "the save's notification")
    notified.assertForOverFulfill = false
    let observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                          object: defaults,
                                                          queue: nil) { _ in
      XCTAssertTrue(Thread.isMainThread)
      notified.fulfill()
    }
    defer { NotificationCenter.default.removeObserver(observer) }

    DispatchQueue.global().async {
      tracker.setCurrent(screen: "Stories", type: .uikit)
    }

    wait(for: [notified], timeout: 10)
  }

  func testANavigationFromASessionStartObserverKeepsTheJourneyInOrder() {
    let tracker = makeTracker()
    let observer = NotificationCenter.default.addObserver(forName: Notification.Name(SessionConstants.sessionEventNotification),
                                                          object: nil,
                                                          queue: nil) { _ in
      guard tracker.currentScreen != "Onboarding" else { return }
      tracker.setCurrent(screen: "Onboarding", type: .uikit)
    }
    defer { NotificationCenter.default.removeObserver(observer) }

    tracker.setCurrent(screen: "Stories", type: .uikit)

    let events = navigationEventsInSequenceOrder()
    XCTAssertEqual(events.map { sequence($0) }, [1, 2])
    let destinations = events.map {
      ScreenTestFixtures.string($0.attributes[FederatedSemanticConventions.App.navigationDestinationName.rawValue])
    }
    let previousNames = events.map {
      ScreenTestFixtures.string($0.attributes[FederatedSemanticConventions.App.screenPreviousName.rawValue])
    }
    XCTAssertEqual(destinations, ["Onboarding", "Stories"])
    XCTAssertEqual(previousNames, [nil, "Onboarding"])
  }

  func testManualNavigationTakesTheNextNumber() {
    let tracker = makeTracker()
    tracker.setCurrent(screen: "Stories", type: .uikit)
    tracker.setCurrent(screen: "Checkout")
    tracker.setCurrent(screen: "Settings", type: .swiftui)

    XCTAssertEqual(sequences(), [1, 2, 3])
  }

  // MARK: - Helpers

  /// swift-corelibs-foundation posts `UserDefaults.didChangeNotification` only when a whole domain
  /// changes, not from `set(_:forKey:)`, so no observer runs inside a save there.
  private func skipWithoutUserDefaultsChangeNotifications() throws {
    #if !canImport(Darwin)
      throw XCTSkip("set(_:forKey:) posts no UserDefaults.didChangeNotification on this platform")
    #endif
  }

  /// Runs the main queue until every save scheduled so far has run.
  private func drainMainQueue() {
    let drained = expectation(description: "the main queue reached this point")
    DispatchQueue.main.async { drained.fulfill() }
    wait(for: [drained], timeout: 10)
  }

  private func makeTracker() -> ScreenTracker {
    ScreenTracker(sessionManager: sessionManager, userDefaults: defaults)
  }

  private func sequences() -> [Int?] {
    logs.records
      .filter { $0.eventName == FederatedSemanticConventions.EventName.appNavigationComplete.rawValue }
      .map { sequence($0) }
  }

  private func navigationEventsInSequenceOrder() -> [ReadableLogRecord] {
    logs.records
      .filter { $0.eventName == FederatedSemanticConventions.EventName.appNavigationComplete.rawValue }
      .sorted { (sequence($0) ?? 0) < (sequence($1) ?? 0) }
  }

  private func sequence(_ record: ReadableLogRecord) -> Int? {
    guard case let .int(value)? = record.attributes[FederatedSemanticConventions.App.navigationSequence.rawValue] else {
      return nil
    }
    return value
  }
}
