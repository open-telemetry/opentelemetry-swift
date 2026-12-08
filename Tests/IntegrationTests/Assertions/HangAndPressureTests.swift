/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import XCTest

/// The `hang-and-pressure` launch. What it should record comes with hang (#1348) and pressure
/// (#1350) instrumentation; until then this checks that each flow ran.
final class HangAndPressureTests: XCTestCase {
  private static let debugScope = "HackerNewsDemo.Debug"
  private static let hangTarget = "/delay/2000"

  private let output = OTLPOutput.launch(.hangAndPressure)

  func testTheSheetBlockedOnTheSlowRequest() {
    XCTAssertEqual(output.requests.filter { $0.target == Self.hangTarget }.count, 1)
  }

  func testTheLoadTestsRan() {
    let events = output.logs.filter { $0.scope.name == Self.debugScope }.map(\.record.eventName)
    XCTAssertTrue(events.contains("CPU Test Completed"))
    XCTAssertTrue(events.contains("Memory Test Completed"))
  }
}
