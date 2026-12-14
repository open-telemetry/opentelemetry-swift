/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import InstrumentationSemanticConventions
import OpenTelemetryApi
import XCTest

/// Checks that CPU and memory readings reach the exported OTLP, that the simulator, which has no
/// battery, reports none, and that the demo keeps telemetry about an earlier time from Vitals.
final class VitalsTests: XCTestCase {
  private let cpuKey = FederatedSemanticConventions.Process.cpuUtilization.rawValue
  private let memoryKey = FederatedSemanticConventions.Process.memoryUsage.rawValue
  private let batteryKey = FederatedSemanticConventions.Hw.batteryCharge.rawValue

  /// The launch spans and crash reports, which the demo routes around the Vitals processors.
  private static let scopesAboutThePast: Set<String> = ["io.opentelemetry.lifecycle", "io.opentelemetry.kscrash"]

  func testEverySpanAndLogRecordCarriesTheMemoryFootprint() throws {
    for (name, attributes) in try telemetry() {
      let memory = try XCTUnwrap(attributes.int(memoryKey), "no \(memoryKey) on \(name)")
      // An app's footprint is megabytes, so this also rules out a wrong unit.
      XCTAssertTrue((1 << 20 ..< 1 << 33).contains(memory), "\(memory) on \(name)")
    }
  }

  func testCPUUtilizationIsAFractionOfTheAvailableCPUs() throws {
    let readings = try telemetry().compactMap { $0.attributes.double(cpuKey) }

    XCTAssertFalse(readings.isEmpty)
    XCTAssertTrue(readings.allSatisfy { (0 ... 1).contains($0) }, "\(readings)")
    XCTAssertTrue(readings.contains { $0 > 0 }, "\(readings)")
  }

  func testEveryCPUReadingAgreesWithItsNumeratorAndDenominator() throws {
    for (name, attributes) in try telemetry() {
      guard let utilization = attributes.double(cpuKey) else { continue }
      let used = try XCTUnwrap(attributes.double(FederatedSemanticConventions.Process.cpuUsedTime.rawValue), name)
      let available = try XCTUnwrap(attributes.double(FederatedSemanticConventions.Process.cpuAvailableTime.rawValue), name)

      XCTAssertEqual(used / available, utilization, accuracy: 1e-9, name)
    }
  }

  func testEachProcessHasOneMainThreadAndOthersAreNotIt() throws {
    var mainThreads: [Int64: Set<Int64>] = [:]
    var otherThreads: [Int64: Set<Int64>] = [:]
    let resources = OTLPOutput.spans.filter { !Self.scopesAboutThePast.contains($0.scope.name) }
      .map { ($0.resource, $0.span.attributes) }
      + OTLPOutput.logs.filter { !Self.scopesAboutThePast.contains($0.scope.name) }
      .map { ($0.resource, $0.record.attributes) }
    for (resource, attributes) in resources {
      let process = try XCTUnwrap(resource.int("process.pid"))
      let thread = try XCTUnwrap(attributes.int(SemanticConventions.Thread.id.rawValue))
      let isMain = try XCTUnwrap(attributes.bool(FederatedSemanticConventions.Thread.isMain.rawValue))
      if isMain {
        mainThreads[process, default: []].insert(thread)
      } else {
        otherThreads[process, default: []].insert(thread)
      }
    }

    XCTAssertFalse(mainThreads.isEmpty)
    XCTAssertFalse(otherThreads.isEmpty)
    for (process, threads) in mainThreads {
      XCTAssertEqual(threads.count, 1, "process \(process)")
      XCTAssertTrue(threads.isDisjoint(with: otherThreads[process] ?? []), "process \(process)")
    }
  }

  func testTheSimulatorReportsNoBattery() throws {
    for (name, attributes) in try telemetry() {
      XCTAssertNil(attributes[batteryKey], name)
    }
  }

  func testLaunchSpansAndCrashReportsCarryNoReadings() throws {
    var past: [(name: String, attributes: ProtoAttributes)] = []
    for output in [OTLPOutput.main, OTLPOutput.launch(.crashReport)] {
      past += output.spans.filter { Self.scopesAboutThePast.contains($0.scope.name) }.map { ($0.span.name, $0.span.attributes) }
      past += output.logs.filter { Self.scopesAboutThePast.contains($0.scope.name) }.map { ($0.record.eventName, $0.record.attributes) }
    }

    XCTAssertTrue(past.contains { $0.name == "device.crash" })
    for (name, attributes) in past {
      for key in [cpuKey, memoryKey, batteryKey, SemanticConventions.Thread.id.rawValue] {
        XCTAssertNil(attributes[key], "\(key) on \(name)")
      }
    }
  }

  private func telemetry() throws -> [(name: String, attributes: ProtoAttributes)] {
    XCTAssertFalse(OTLPOutput.spans.isEmpty)
    XCTAssertFalse(OTLPOutput.logs.isEmpty)
    return OTLPOutput.spans.filter { !Self.scopesAboutThePast.contains($0.scope.name) }
      .map { ($0.span.name, $0.span.attributes) }
      + OTLPOutput.logs.filter { !Self.scopesAboutThePast.contains($0.scope.name) }
      .map { ($0.record.eventName, $0.record.attributes) }
  }
}

/// Checks the periodic `app.vitals` events of the vitals launch, which runs with three-second windows.
final class PeriodicVitalsTests: XCTestCase {
  private static let eventName = "app.vitals"
  private static let scopeName = "io.opentelemetry.vitals"

  private let utilizationKey = FederatedSemanticConventions.Process.cpuUtilization.rawValue
  private let usedKey = FederatedSemanticConventions.Process.cpuUsedTime.rawValue
  private let availableKey = FederatedSemanticConventions.Process.cpuAvailableTime.rawValue
  private let countKey = FederatedSemanticConventions.Process.cpuCount.rawValue
  private let memoryKey = FederatedSemanticConventions.Process.memoryUsage.rawValue
  private let basisKey = FederatedSemanticConventions.Process.memoryBasis.rawValue

  private var events: [ExportedLog] {
    OTLPOutput.launch(.vitals).logs
      .filter { $0.record.eventName == Self.eventName }
      .sorted { $0.record.timeUnixNano < $1.record.timeUnixNano }
  }

  private var windows: [ExportedLog] {
    events.filter { $0.record.attributes[utilizationKey] != nil }
  }

  func testEventsComeFromTheVitalsScope() {
    XCTAssertGreaterThanOrEqual(events.count, 3)
    for event in events {
      XCTAssertEqual(event.scope.name, Self.scopeName)
    }
  }

  func testEachMemoryReadingNamesItsBasis() {
    XCTAssertFalse(events.isEmpty)
    for event in events where event.record.attributes[memoryKey] != nil {
      XCTAssertEqual(event.record.attributes.string(basisKey), "phys_footprint")
    }
  }

  func testLaunchesWithoutAnIntervalHaveNoEvents() {
    for launch in [Scenario.Launch.main, .maxLifetime, .logLimits, .appStartResume] {
      let logs = OTLPOutput.launch(launch).logs
      XCTAssertFalse(logs.isEmpty, launch.rawValue)
      XCTAssertFalse(logs.contains { $0.record.eventName == Self.eventName }, launch.rawValue)
    }
  }

  func testTheFirstEventIsMemoryOnlyTwoSecondsAfterTheAppBecomesVisible() throws {
    let foreground = try XCTUnwrap(OTLPOutput.launch(.vitals).spans.first { $0.span.name == Scenario.foregroundSpanName })
    // Before the first window ends, as the interval is longer than the memory reading's delay.
    let event = try XCTUnwrap(events.first)
    let memory = try XCTUnwrap(event.record.attributes.int(memoryKey))

    // The marker and the manager observe the same notification, in either order, so allow a
    // little before two seconds; the unit tests check the delay exactly. Timers on a loaded
    // runner can fire a few seconds late, but the reading still comes before a second window
    // could end.
    let delay = Double(event.record.timeUnixNano) / 1e9 - Double(foreground.span.startTimeUnixNano) / 1e9
    XCTAssertTrue((1.9 ... 2 * Scenario.vitalsEventIntervalSeconds + 2).contains(delay), "\(delay)")
    XCTAssertTrue((1 << 20 ..< 1 << 33).contains(memory), "\(memory)")
    for key in [utilizationKey, usedKey, availableKey, countKey] {
      XCTAssertNil(event.record.attributes[key], key)
    }
  }

  func testEachWindowIsMeasuredWholeOverAboutTheInterval() throws {
    XCTAssertGreaterThanOrEqual(windows.count, 2)
    for window in windows {
      let attributes = window.record.attributes
      let utilization = try XCTUnwrap(attributes.double(utilizationKey))
      let used = try XCTUnwrap(attributes.double(usedKey))
      let available = try XCTUnwrap(attributes.double(availableKey))
      let count = try XCTUnwrap(attributes.int(countKey))
      let memory = try XCTUnwrap(attributes.int(memoryKey))

      XCTAssertGreaterThan(count, 0)
      XCTAssertEqual(used / available, utilization, accuracy: 1e-9)
      XCTAssertTrue((0 ... 1).contains(utilization), "\(utilization)")
      // A window over twice the interval would carry no CPU at all.
      let length = available / Double(count)
      XCTAssertTrue((0.9 * Scenario.vitalsEventIntervalSeconds ... 2 * Scenario.vitalsEventIntervalSeconds).contains(length), "\(length)")
      XCTAssertTrue((1 << 20 ..< 1 << 33).contains(memory), "\(memory)")
    }
  }

  func testTheBusyThreadShowsInTheCPUTimeUsed() {
    let used = windows.compactMap { $0.record.attributes.double(usedKey) }

    // The scenario keeps a thread busy through the first windows, so one used at least half a
    // CPU's time, whatever the number of CPUs.
    XCTAssertTrue(used.contains { $0 > 0.5 * Scenario.vitalsEventIntervalSeconds }, "\(used)")
  }
}

/// Checks that the periodic `app.vitals` events don't count as activity for `Sessions`: in the
/// vitals-session launch the session times out after five seconds, while events come every two
/// seconds for about thirteen.
final class PassiveVitalsSessionTests: XCTestCase {
  private static let sessionIdKey = "session.id"

  private var output: OTLPOutput {
    OTLPOutput.launch(.vitalsSession)
  }

  private var events: [ExportedLog] {
    output.logs.filter { $0.record.eventName == "app.vitals" }.sorted { $0.record.timeUnixNano < $1.record.timeUnixNano }
  }

  private func sessionId(of name: String) throws -> String {
    let span = try XCTUnwrap(output.spans.first { $0.span.name == name }, name)
    return try XCTUnwrap(span.span.attributes.string(Self.sessionIdKey), "no session on \(name)")
  }

  func testTheSessionTimesOutDespiteTheEvents() throws {
    XCTAssertGreaterThanOrEqual(events.count, 4)

    let first = try sessionId(of: Scenario.foregroundSpanName)
    let last = try sessionId(of: Scenario.probeSpanName)

    XCTAssertNotEqual(first, last, "the events kept the first session alive")
  }

  func testEventsCarryTheSessionWhileItLastsAndNoneAfterwards() throws {
    let first = try sessionId(of: Scenario.foregroundSpanName)
    let ids = events.map { $0.record.attributes.string(Self.sessionIdKey) }

    XCTAssertTrue(ids.contains(first), "no event in the first session: \(ids)")
    XCTAssertTrue(ids.contains(nil), "every event had a session: \(ids)")
    // The first session's events come first: once one has no session, none carries the first again.
    let firstNone = try XCTUnwrap(ids.firstIndex(of: nil))
    XCTAssertFalse(ids[firstNone...].contains(first), "an event came back to the first session: \(ids)")
    XCTAssertEqual(ids.firstIndex(of: first), 0, "the first event isn't in the first session: \(ids)")
  }
}
