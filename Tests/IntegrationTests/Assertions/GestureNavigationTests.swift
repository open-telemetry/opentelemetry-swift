/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import XCTest

/// The navigation the screen instrumentation reports for the `gestures` launch, which
/// HackerNewsDemoUITests drives with gestures code can't make. Keep in sync with `GestureTests`.
final class GestureNavigationTests: XCTestCase {
  private typealias Navigation = ReportedNavigation

  private static let list = "HackerNewsViewController"
  private static let comments = "CommentsViewController"

  /// One event per step, in sequence order. The pop let go halfway reports none.
  private static let expected: [Navigation] = [
    Navigation(destination: list, type: "initial", screenType: Navigation.uikit),
    Navigation(destination: comments, type: "push", screenType: Navigation.uikit),
    // The interactive pop, all the way.
    Navigation(destination: list, type: "pop", screenType: Navigation.uikit),
    Navigation(destination: comments, type: "push", screenType: Navigation.uikit),
    Navigation(destination: "Story Info", type: "modal", screenType: Navigation.swiftui),
    // The sheet, swiped down.
    Navigation(destination: comments, type: "dismiss", screenType: Navigation.uikit),
  ]

  func testEachGestureReportsItsNavigation() {
    let observed = Navigation.events(in: .gestures)
    XCTAssertEqual(observed, Self.expected, "observed:\n" + observed.map(\.description).joined(separator: "\n"))
  }

  /// The comments stayed on screen, so they were never left (r4773345495 on #1321).
  func testACancelledPopReportsNoNavigation() {
    let observed = Navigation.events(in: .gestures)
    let pops = observed.filter { $0.type == "pop" }
    XCTAssertEqual(pops.count, 1, "one pop for the gesture that went all the way: \(observed)")
  }
}
