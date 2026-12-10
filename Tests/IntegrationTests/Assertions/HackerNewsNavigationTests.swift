/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import XCTest

/// The navigation the screen instrumentation reports for the `hn-browse` launch, which goes
/// through the real Hacker News screens. Keep in sync with `HackerNewsBrowseScenario`.
final class HackerNewsNavigationTests: XCTestCase {
  private typealias Navigation = ReportedNavigation

  private static let comments = "CommentsViewController"
  private static let storyInfo = "Story Info"
  // The carousel in the comments screen and its cards, which are part of that screen.
  private static let carouselScreens: Set = ["StoryCarouselViewController", "CarouselCardViewController"]

  /// One event per step, in sequence order. The carousel swipes and the feed changes report none.
  private static let expected: [Navigation] = [
    Navigation(destination: "HackerNewsViewController", type: "initial", screenType: Navigation.uikit),
    Navigation(destination: comments, type: "push", screenType: Navigation.uikit),
    // A SwiftUI sheet the UIKit comments screen presents, then closes.
    Navigation(destination: storyInfo, type: "modal", screenType: Navigation.swiftui),
    Navigation(destination: comments, type: "dismiss", screenType: Navigation.uikit),
    Navigation(destination: "ArticleViewController", type: "push", screenType: Navigation.uikit),
    Navigation(destination: comments, type: "pop", screenType: Navigation.uikit),
    Navigation(destination: "UserViewController", type: "push", screenType: Navigation.uikit),
    Navigation(destination: "HackerNewsViewController", type: "pop_to", screenType: Navigation.uikit),
  ]

  private var observed: [Navigation] {
    Navigation.events(in: .hnBrowse)
  }

  func testEachStepReportsItsDestinationAndType() {
    let observed = observed
    XCTAssertEqual(observed, Self.expected, "observed:\n" + observed.map(\.description).joined(separator: "\n"))
  }

  /// The carousel's pages belong to the comments screen (#1321).
  func testCarouselPagesAreNotScreens() {
    let carousel = observed.filter { $0.destination.map(Self.carouselScreens.contains) == true }
    XCTAssertTrue(carousel.isEmpty, "carousel pages reported as screens: \(carousel)")
  }

  /// Closing the SwiftUI sheet makes the UIKit screen that presented it current again (#1321).
  func testThePresenterIsCurrentAfterTheSheetCloses() throws {
    let observed = observed
    let sheet = try XCTUnwrap(observed.firstIndex { $0.destination == Self.storyInfo }, "the sheet")
    XCTAssertEqual(observed.dropFirst(sheet + 1).first, Navigation(destination: Self.comments, type: "dismiss", screenType: Navigation.uikit))
  }
}
