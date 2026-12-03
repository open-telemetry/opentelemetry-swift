/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
@testable import Sessions
import SharedTestUtils
import XCTest

final class SessionUserDefaultsObserverTests: XCTestCase {
  private var suiteName: String!
  private var userDefaults: UserDefaults!

  override func setUp() {
    super.setUp()
    suiteName = "io.opentelemetry.session-observer-tests.\(UUID().uuidString)"
    userDefaults = UserDefaults(suiteName: suiteName)
    userDefaults.removePersistentDomain(forName: suiteName)
  }

  override func tearDown() {
    userDefaults.removePersistentDomain(forName: suiteName)
    userDefaults = nil
    suiteName = nil
    super.tearDown()
  }

  func testObserverOnWritingThreadCanAccessSessionDuringWrite() throws {
    try assertSessionChangesFinishWithObserver(on: nil)
  }

  func testObserverOnAnotherQueueCanAccessSessionWhileWriterWaits() throws {
    let observerQueue = OperationQueue()
    observerQueue.maxConcurrentOperationCount = 1
    try assertSessionChangesFinishWithObserver(on: observerQueue)
  }

  func testObserverStartingASessionOnEveryWriteDoesNotKeepTheWriterWriting() throws {
    #if !canImport(Darwin)
      throw XCTSkip("set(_:forKey:) posts no UserDefaults.didChangeNotification on this platform")
    #endif
    let persistence = UserDefaultsSessionPersistence(userDefaults: userDefaults, namespace: "observer-test")
    let manager = try SessionManager(configuration: SessionConfig(sessionTimeout: 0), persistence: persistence)
    let observedChanges = ConcurrentCounter()
    let observer = NotificationCenter.default.addObserver(
      forName: UserDefaults.didChangeNotification,
      object: userDefaults,
      queue: nil
    ) { _ in
      observedChanges.increment()
      manager.getSession()
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    let finished = XCTestExpectation(description: "Session access finished")

    DispatchQueue.global().async {
      manager.getSession()
      finished.fulfill()
    }

    guard XCTWaiter().wait(for: [finished], timeout: 10) == .completed else {
      XCTFail("A UserDefaults observer that starts a session on every write kept the writer writing")
      return
    }
    XCTAssertGreaterThan(observedChanges.value, 0)
    XCTAssertNotNil(persistence.read())
  }

  private func assertSessionChangesFinishWithObserver(on observerQueue: OperationQueue?) throws {
    #if !canImport(Darwin)
      throw XCTSkip("set(_:forKey:) posts no UserDefaults.didChangeNotification on this platform")
    #endif
    let persistence = UserDefaultsSessionPersistence(userDefaults: userDefaults, namespace: "observer-test")
    let manager = try SessionManager(persistence: persistence)
    let observedChanges = ConcurrentCounter()
    let observer = NotificationCenter.default.addObserver(
      forName: UserDefaults.didChangeNotification,
      object: userDefaults,
      queue: observerQueue
    ) { _ in
      observedChanges.increment()
      manager.getSession()
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    let finished = XCTestExpectation(description: "Session changes finished")

    DispatchQueue.global().async {
      manager.getSession()
      manager.resetSession()
      manager.endSession()
      finished.fulfill()
    }

    guard XCTWaiter().wait(for: [finished], timeout: 10) == .completed else {
      XCTFail("Session changes deadlocked while a UserDefaults observer accessed the session")
      return
    }
    XCTAssertGreaterThan(observedChanges.value, 0)
    XCTAssertNotNil(persistence.read())
  }
}
