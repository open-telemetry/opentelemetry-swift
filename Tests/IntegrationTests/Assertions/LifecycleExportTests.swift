/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import XCTest

final class LifecycleExportTests: XCTestCase {
  private func scenarioLogs(_ launch: Scenario.Launch, body: String) -> [ExportedLog] {
    OTLPOutput.launch(launch).logs.filter { $0.scope.name == Scenario.scope && $0.record.body.stringValue == body }
  }

  /// The runner killed the app as soon as it completed, so the log written in the background
  /// arrived because the flush reached the exporter, not on the batch processor's schedule (#1193).
  func testLogsFlushedInTheBackgroundReachTheCollector() {
    XCTAssertEqual(scenarioLogs(.backgroundFlush, body: Scenario.foregroundLogBody).count, Scenario.foregroundLogCount)
    XCTAssertEqual(scenarioLogs(.backgroundFlush, body: Scenario.backgroundLogBody).count, 1)
  }

  /// Exported while the collector was down, then sent again once it was up.
  func testWhatWasExportedWhileTheCollectorWasDownArrives() {
    let offline = OTLPOutput.launch(.collectorDown).spans.filter { $0.span.name == Scenario.offlineSpanName }
    XCTAssertEqual(offline.count, Scenario.offlineSpanCount)
  }
}
