/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import InstrumentationSemanticConventions
import OpenTelemetryApi
import XCTest

/// Checks that CPU and memory readings reach the exported OTLP, and that the simulator, which has
/// no battery, reports none.
final class VitalsTests: XCTestCase {
  private let cpuKey = FederatedSemanticConventions.Process.cpuUtilization.rawValue
  private let memoryKey = FederatedSemanticConventions.Process.memoryUsage.rawValue
  private let batteryKey = FederatedSemanticConventions.Hw.batteryCharge.rawValue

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
    let resources = OTLPOutput.spans.map { ($0.resource, $0.span.attributes) }
      + OTLPOutput.logs.map { ($0.resource, $0.record.attributes) }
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

  private func telemetry() throws -> [(name: String, attributes: ProtoAttributes)] {
    XCTAssertFalse(OTLPOutput.spans.isEmpty)
    XCTAssertFalse(OTLPOutput.logs.isEmpty)
    return OTLPOutput.spans.map { ($0.span.name, $0.span.attributes) }
      + OTLPOutput.logs.map { ($0.record.eventName, $0.record.attributes) }
  }
}
