/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import InstrumentationSemanticConventions
import OpenTelemetryApi
@testable import OpenTelemetrySdk
@testable import Vitals
import XCTest

final class VitalsProcessorTests: XCTestCase {
  private let cpuKey = FederatedSemanticConventions.Process.cpuUtilization.rawValue
  private let memoryKey = FederatedSemanticConventions.Process.memoryUsage.rawValue
  private let batteryKey = FederatedSemanticConventions.Hw.batteryCharge.rawValue

  private let expected: [String: AttributeValue] = [
    "process.cpu.utilization": .double(0.25),
    "process.cpu.percentage": .double(25),
    "process.cpu.used_time": .double(1),
    "process.cpu.available_time": .double(4),
    "process.memory.usage": .int(2_048),
    "hw.battery.charge": .double(0.5)
  ]

  private var process: FakeProcessReader!

  override func setUp() {
    super.setUp()
    process = FakeProcessReader(processors: 4)
    process.memory = 2_048
  }

  /// A manager one second in, with every reading available. Built on the main thread, where tests
  /// run, so the battery is read at once.
  private func makeManager(battery: FakeBattery? = FakeBattery()) -> VitalsManager {
    let manager = VitalsManager(process, battery: battery)
    process.advance(second, cpuTime: second)
    return manager
  }

  func testTheAttributeKeys() {
    XCTAssertEqual(cpuKey, "process.cpu.utilization")
    XCTAssertEqual(memoryKey, "process.memory.usage")
    XCTAssertEqual(batteryKey, "hw.battery.charge")
  }

  // MARK: - Spans

  func testASpanCarriesEveryReading() throws {
    XCTAssertEqual(try attributes(of: span(VitalsSpanProcessor(vitalsManager: makeManager()))), expected)
  }

  func testASpanKeepsTheReadingsItStartedWith() throws {
    let span = span(VitalsSpanProcessor(vitalsManager: makeManager()))
    process.memory = 4_096
    process.advance(second)
    span.end()

    XCTAssertEqual(try attributes(of: span), expected)
  }

  func testASpanLacksAReadingThatIsUnavailable() throws {
    let span = span(VitalsSpanProcessor(vitalsManager: makeManager(battery: nil)))

    XCTAssertEqual(try attributes(of: span), expected.filter { $0.key != batteryKey })
  }

  func testASpanKeepsItsOwnReadingAndGetsTheRest() throws {
    let span = span(VitalsSpanProcessor(vitalsManager: makeManager())) {
      $0.setAttribute(key: self.memoryKey, value: 7)
    }

    XCTAssertEqual(try attributes(of: span), expected.merging([memoryKey: .int(7)]) { $1 })
  }

  func testACPUReadingIsStampedWholeOrNotAtAll() throws {
    let cpuKeys = expected.keys.filter { $0.hasPrefix("process.cpu.") }
    XCTAssertEqual(cpuKeys.count, 4)
    for key in cpuKeys {
      let span = span(VitalsSpanProcessor(vitalsManager: makeManager())) { $0.setAttribute(key: key, value: 7.0) }

      XCTAssertEqual(try attributes(of: span),
                     expected.filter { !cpuKeys.contains($0.key) }.merging([key: .double(7)]) { $1 })
    }
  }

  func testTheSpanProcessorReadsAManagerRegisteredAfterIt() throws {
    let previous = VitalsManagerProvider.getInstance()
    defer { VitalsManagerProvider.register(vitalsManager: previous) }
    let processor = VitalsSpanProcessor()

    VitalsManagerProvider.register(vitalsManager: makeManager())

    XCTAssertEqual(try attributes(of: span(processor)), expected)
  }

  @MainActor
  func testASpanStartedByAnObserverOfTheMonitoringChangeIsStamped() throws {
    let battery = FakeBattery(monitoring: false)
    let processor = VitalsSpanProcessor(vitalsManager: makeManager(battery: battery))
    var inner: [String: AttributeValue] = [:]
    battery.onMonitoringChange = {
      inner = (try? self.attributes(of: self.span(processor))) ?? [:]
    }

    XCTAssertEqual(try attributes(of: span(processor)), expected)
    XCTAssertEqual(inner, expected.filter { $0.key != batteryKey })
  }

  // MARK: - Log records

  func testALogRecordCarriesEveryReadingAndItsOwnAttributes() {
    let next = RecordingLogRecordProcessor()
    VitalsLogRecordProcessor(nextProcessor: next, vitalsManager: makeManager())
      .onEmit(logRecord: record(["own": .string("kept")]))

    XCTAssertEqual(next.records.map(\.attributes), [expected.merging(["own": .string("kept")]) { $1 }])
  }

  func testALogRecordKeepsItsOwnReadingAndGetsTheRest() {
    let next = RecordingLogRecordProcessor()
    VitalsLogRecordProcessor(nextProcessor: next, vitalsManager: makeManager())
      .onEmit(logRecord: record([batteryKey: .double(0.1)]))

    XCTAssertEqual(next.records.map(\.attributes), [expected.merging([batteryKey: .double(0.1)]) { $1 }])
  }

  func testARecordIsForwardedWhenNothingIsAvailable() {
    let next = RecordingLogRecordProcessor()
    let manager = VitalsManager(process, configuration: VitalsConfig(cpu: false, memory: false, battery: false))
    VitalsLogRecordProcessor(nextProcessor: next, vitalsManager: manager).onEmit(logRecord: record())

    XCTAssertEqual(next.records.map(\.attributes), [[:]])
  }

  func testTheLogProcessorReadsAManagerRegisteredAfterIt() {
    let previous = VitalsManagerProvider.getInstance()
    defer { VitalsManagerProvider.register(vitalsManager: previous) }
    let next = RecordingLogRecordProcessor()
    let processor = VitalsLogRecordProcessor(nextProcessor: next)

    VitalsManagerProvider.register(vitalsManager: makeManager())
    processor.onEmit(logRecord: record())

    XCTAssertEqual(next.records.map(\.attributes), [expected])
  }

  func testShutdownAndForceFlushReachTheNextProcessor() {
    let next = RecordingLogRecordProcessor(result: .failure)
    let processor = VitalsLogRecordProcessor(nextProcessor: next, vitalsManager: makeManager())

    XCTAssertEqual(processor.forceFlush(explicitTimeout: 3), .failure)
    XCTAssertEqual(processor.shutdown(explicitTimeout: 4), .failure)
    XCTAssertEqual(next.forceFlushTimeouts, [3])
    XCTAssertEqual(next.shutdownTimeouts, [4])
  }

  // MARK: - Helpers

  private func span(_ processor: VitalsSpanProcessor, configure: (SpanBuilder) -> Void = { _ in }) -> Span {
    let builder = TracerProviderBuilder().add(spanProcessor: processor).build()
      .get(instrumentationName: "test").spanBuilder(spanName: "span")
    configure(builder)
    return builder.startSpan()
  }

  private func attributes(of span: Span) throws -> [String: AttributeValue] {
    try XCTUnwrap(span as? ReadableSpan).getAttributes()
  }

  private func record(_ attributes: [String: AttributeValue] = [:]) -> ReadableLogRecord {
    ReadableLogRecord(resource: Resource(attributes: [:]),
                      instrumentationScopeInfo: InstrumentationScopeInfo(),
                      timestamp: Date(),
                      attributes: attributes)
  }
}

private final class RecordingLogRecordProcessor: LogRecordProcessor {
  private let result: ExportResult
  private(set) var records: [ReadableLogRecord] = []
  private(set) var shutdownTimeouts: [TimeInterval?] = []
  private(set) var forceFlushTimeouts: [TimeInterval?] = []

  init(result: ExportResult = .success) {
    self.result = result
  }

  func onEmit(logRecord: ReadableLogRecord) {
    records.append(logRecord)
  }

  func shutdown(explicitTimeout: TimeInterval?) -> ExportResult {
    shutdownTimeouts.append(explicitTimeout)
    return result
  }

  func forceFlush(explicitTimeout: TimeInterval?) -> ExportResult {
    forceFlushTimeouts.append(explicitTimeout)
    return result
  }
}
