/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import IntegrationShared
import XCTest

// Names mirror IntegrationTestScenario in Examples/HackerNewsDemo.
enum Scenario {
  static let scope = "HackerNewsDemo.IntegrationTest"
  static let rootSpanName = "integration.test.root"
  static let childSpanName = "integration.test.child"
  static let completionSpanName = "integration.test.complete"
  static let logBody = "integration test log"
  static let logEventName = "integration.test.event"
  static let attributeKey = "integration.test.attribute"
  static let attributeValue = "hello"
  static let statusCodes: [Int64] = [200, 404, 500]
  static let secondSessionSpanName = "integration.test.second-session"
  static let heartbeatSpanName = "integration.test.heartbeat"
  static let probeSpanName = "integration.test.probe"
  static let launchAttributeKey = "integration.test.launch"
  static let processStartSpanName = "integration.test.process-start"
  static let sceneConnectSpanName = "integration.test.scene-will-connect"
  static let foregroundSpanName = "integration.test.will-enter-foreground"
  static let activeSpanName = "integration.test.did-become-active"
  static let backgroundSpanName = "integration.test.did-enter-background"
  static let taskRoleAttributeKey = "integration.test.task-role"
  static let scenarioFailedSpanName = "integration.test.scenario-failed"
  static let failureReasonAttributeKey = "integration.test.failure-reason"
  static let foregroundLogBody = "integration test foreground log"
  static let backgroundLogBody = "integration test background log"
  static let foregroundLogCount = 3
  static let offlineSpanName = "integration.test.offline"
  static let offlineSpanCount = 3

  typealias Launch = IntegrationLaunch

  // Session config the runner passes to each launch.
  static let maxLifetimeSeconds: TimeInterval = 3
}

final class CustomTelemetryTests: XCTestCase {
  private var scenarioSpans: [ExportedSpan] {
    OTLPOutput.spans.filter { $0.scope.name == Scenario.scope }
  }

  func testRootSpanIsExportedWithAttributes() throws {
    let root = try XCTUnwrap(scenarioSpans.first { $0.span.name == Scenario.rootSpanName })
    XCTAssertEqual(root.span.kind, .client)
    XCTAssertEqual(root.span.attributes.string(Scenario.attributeKey), Scenario.attributeValue)
    XCTAssertTrue(root.span.parentSpanID.isEmpty)
    XCTAssertGreaterThan(root.span.startTimeUnixNano, 0)
    XCTAssertGreaterThanOrEqual(root.span.endTimeUnixNano, root.span.startTimeUnixNano)
  }

  func testChildSpanIsLinkedToRoot() throws {
    let root = try XCTUnwrap(scenarioSpans.first { $0.span.name == Scenario.rootSpanName })
    let child = try XCTUnwrap(scenarioSpans.first { $0.span.name == Scenario.childSpanName })
    XCTAssertEqual(child.span.traceID, root.span.traceID)
    XCTAssertEqual(child.span.parentSpanID, root.span.spanID)
    XCTAssertEqual(child.span.kind, .internal)
    XCTAssertEqual(child.span.events.map(\.name), ["child.event"])
  }

  func testCompletionMarkerIsExportedOnce() {
    XCTAssertEqual(scenarioSpans.filter { $0.span.name == Scenario.completionSpanName }.count, 1)
  }

  func testLogRecordIsExported() throws {
    let log = try XCTUnwrap(OTLPOutput.logs.first { $0.scope.name == Scenario.scope })
    XCTAssertEqual(log.record.body.stringValue, Scenario.logBody)
    XCTAssertEqual(log.record.eventName, Scenario.logEventName)
    XCTAssertEqual(log.record.severityText, "INFO")
    XCTAssertEqual(log.record.severityNumber, .info)
    XCTAssertEqual(log.record.attributes.string(Scenario.attributeKey), Scenario.attributeValue)
    XCTAssertGreaterThan(log.record.timeUnixNano, 0)
  }
}
