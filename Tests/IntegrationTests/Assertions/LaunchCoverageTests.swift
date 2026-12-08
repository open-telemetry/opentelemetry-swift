/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import IntegrationShared
import XCTest

/// Every launch on the list ran to its completion marker, so a launch the runner skipped fails
/// here rather than leaving its assertions with nothing to check.
final class LaunchCoverageTests: XCTestCase {
  func testNoScenarioStoppedEarly() {
    for launch in IntegrationLaunch.allCases {
      let failures = OTLPOutput.launch(launch).spans.filter { $0.span.name == Scenario.scenarioFailedSpanName }
      XCTAssertTrue(failures.isEmpty, "'\(launch.rawValue)' stopped early: \(failures.map { $0.span.attributes.string(Scenario.failureReasonAttributeKey) ?? "?" })")
    }
  }

  func testEveryLaunchCompleted() {
    for launch in IntegrationLaunch.allCases {
      let completions = OTLPOutput.launch(launch).spans.filter { $0.span.name == Scenario.completionSpanName }
      XCTAssertFalse(completions.isEmpty, "the runner didn't complete the '\(launch.rawValue)' launch")
    }
  }
}
