/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
@testable import Vitals
import XCTest

/// The observers of the system visibility, with notifications posted by the test. Tests run on the
/// main thread.
final class AppVisibilityTests: XCTestCase {
  private final class Changes: @unchecked Sendable {
    private let lock = NSLock()
    private var _all: [Bool?] = []

    var all: [Bool?] {
      lock.withLock { _all }
    }

    func append(_ change: Bool?) {
      lock.withLock { _all.append(change) }
    }
  }

  /// The first notification the observers follow, and the visibility it reports.
  private func firstChange() -> (Notification.Name, Bool?)? {
    MainActor.assumeIsolated { SystemAppVisibility.changes.first }
  }

  private func post(_ name: Notification.Name) {
    NotificationCenter.default.post(name: name, object: nil)
  }

  private func post() throws {
    try post(XCTUnwrap(firstChange()?.0))
  }

  private func expected(_ count: Int) -> [Bool?] {
    let current = MainActor.assumeIsolated { SystemAppVisibility.readIsVisible() }
    let first = firstChange()?.1 ?? current
    return [current] + Array(repeating: first, count: count - 1)
  }

  func testStartingOnTheMainThreadReportsAtOnceAndThenEachChange() throws {
    let changes = Changes()
    let visibility = SystemAppVisibility()

    visibility.start { changes.append($0) }
    XCTAssertEqual(changes.all, expected(1))

    try post()
    XCTAssertEqual(changes.all, expected(2))

    visibility.stop()
    try post()
    XCTAssertEqual(changes.all, expected(2))
  }

  func testNotificationsPostedOffTheMainThreadAreIgnored() throws {
    let changes = Changes()
    let visibility = SystemAppVisibility()
    visibility.start { changes.append($0) }
    let name = try XCTUnwrap(firstChange()?.0)
    let posted = expectation(description: "posted off the main thread")
    DispatchQueue.global().async {
      self.post(name)
      DispatchQueue.main.async { posted.fulfill() }
    }

    wait(for: [posted], timeout: 10)
    XCTAssertEqual(changes.all, expected(1))
    visibility.stop()
  }

  func testStoppingBeforeAnOffMainStartReachesTheMainThreadObservesNothing() throws {
    let changes = Changes()
    let visibility = SystemAppVisibility()
    let started = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      visibility.start { changes.append($0) }
      visibility.stop()
      started.signal()
    }
    XCTAssertEqual(started.wait(timeout: .now() + 10), .success)

    // Queued after the main-thread setup the start queued, so that has run once this has.
    let setUp = expectation(description: "main-thread setup ran")
    DispatchQueue.main.async { setUp.fulfill() }
    wait(for: [setUp], timeout: 10)
    try post()

    XCTAssertTrue(changes.all.isEmpty)
  }
}
