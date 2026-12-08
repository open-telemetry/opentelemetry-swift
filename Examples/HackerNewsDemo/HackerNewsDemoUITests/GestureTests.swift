/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import XCTest

// Drives the `gestures` launch, which Scripts/run-integration-tests.sh runs through this test
// because code can't make these gestures: an interactive pop, one cancelled halfway, and a sheet
// swiped down. The app flushes and completes once the test sends it to the background, the runner
// ends it once its completion marker arrives, and the integration assertions check the navigation
// it reported.
final class GestureTests: XCTestCase {
  // The runner passes these as TEST_RUNNER_<name>, and xcodebuild hands them to this test without
  // the prefix. The app needs them to reach the collector and the status server.
  private static let forwardedEnvironment = ["OTEL_EXPORTER_OTLP_ENDPOINT", "INTEGRATION_STATUS_BASE_URL"]
  private static let firstStory = "Fixture story 1"
  private static let timeout: TimeInterval = 30
  // Longer than the runner's wait for the completion marker, so the runner times out first and
  // says which marker is missing.
  private static let completionTimeout: TimeInterval = 150

  @MainActor
  func testGestures() {
    let app = XCUIApplication()
    app.launchArguments = [
      "--integrationTestMode", "--integrationLaunch", IntegrationLaunch.gestures.rawValue,
      "--sessionTimeout", "3600", "--restorePersistedSession", "false",
    ]
    for name in Self.forwardedEnvironment {
      app.launchEnvironment[name] = ProcessInfo.processInfo.environment[name]
    }
    app.launch()

    let story = app.staticTexts[Self.firstStory]
    let info = app.buttons[UITestIdentifier.storyInfoButton]
    XCTAssertTrue(story.waitForExistence(timeout: Self.timeout), "the story list")

    // An interactive pop all the way back to the list.
    story.tap()
    XCTAssertTrue(info.waitForExistence(timeout: Self.timeout), "the comments")
    swipeFromLeftEdge(app, to: 0.8)
    XCTAssertTrue(info.waitForNonExistence(timeout: Self.timeout), "back on the list")

    // An interactive pop let go early, which leaves the comments on screen.
    story.tap()
    XCTAssertTrue(info.waitForExistence(timeout: Self.timeout), "the comments")
    swipeFromLeftEdge(app, to: 0.15)
    XCTAssertTrue(info.waitForExistence(timeout: Self.timeout), "still on the comments")

    // The info sheet, swiped down.
    info.tap()
    let sheet = app.navigationBars.firstMatch
    XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: Self.timeout), "the info sheet")
    sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
    XCTAssertTrue(app.buttons["Done"].waitForNonExistence(timeout: Self.timeout), "the sheet closed")

    // In the background the app flushes and completes. Ending the test would end the app, so this
    // waits for the runner to end it once the completion marker reached the collector.
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: Self.completionTimeout), "the runner ended the app")
  }

  @MainActor
  private func swipeFromLeftEdge(_ app: XCUIApplication, to x: CGFloat) {
    app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
      .press(forDuration: 0.05,
             thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)),
             withVelocity: .slow,
             thenHoldForDuration: 0.1)
  }
}
