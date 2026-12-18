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

  private let threadIDKey = SemanticConventions.Thread.id.rawValue
  private let isMainKey = FederatedSemanticConventions.Thread.isMain.rawValue

  // Tests run, and these are built, on the main thread.
  private let expected: [String: AttributeValue] = [
    "thread.id": .int(currentThreadID()),
    "thread.is_main": .bool(true),
    "process.cpu.utilization": .double(0.25),
    "process.cpu.used_time": .double(1),
    "process.cpu.available_time": .double(4),
    "process.memory.usage": .int(2_048),
    "hw.battery.charge": .double(0.5)
  ]

  /// What fits in each number of free attribute slots, from 0 to 7: whole groups, in the order CPU,
  /// thread, memory, battery.
  private var fittingBySlots: [[String: AttributeValue]] {
    let cpu = expected.filter { $0.key.hasPrefix("process.cpu.") }
    let thread = expected.filter { [threadIDKey, isMainKey].contains($0.key) }
    let memory = expected.filter { $0.key == memoryKey }
    let union = { (groups: [[String: AttributeValue]]) in groups.reduce(into: [:]) { $0.merge($1) { $1 } } }
    return [[:], memory, thread, cpu, union([cpu, memory]), union([cpu, thread]), union([cpu, thread, memory]), expected]
  }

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
    XCTAssertEqual(cpuKeys.count, 3)
    for key in cpuKeys {
      let span = span(VitalsSpanProcessor(vitalsManager: makeManager())) { $0.setAttribute(key: key, value: 7.0) }

      XCTAssertEqual(try attributes(of: span),
                     expected.filter { !cpuKeys.contains($0.key) }.merging([key: .double(7)]) { $1 })
    }
  }

  func testASpanGetsOnlyTheGroupsThatFitItsAttributeLimit() throws {
    for (slots, fitting) in fittingBySlots.enumerated() {
      let limits = SpanLimits().settingAttributeCountLimit(UInt(1 + slots))
      let span = span(VitalsSpanProcessor(vitalsManager: makeManager()), limits: limits) {
        $0.setAttribute(key: "own", value: "kept")
      }

      XCTAssertEqual(try attributes(of: span), fitting.merging(["own": .string("kept")]) { $1 }, "\(slots) free")
    }
  }

  // MARK: - Threads

  func testASpanAndALogRecordCarryTheThreadTheyStartOn() throws {
    let manager = makeManager()
    let next = RecordingLogRecordProcessor()
    let logs = VitalsLogRecordProcessor(nextProcessor: next, vitalsManager: manager)
    var stamped: [String: AttributeValue]?
    var other = 0
    let done = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      other = currentThreadID()
      stamped = try? self.attributes(of: self.span(VitalsSpanProcessor(vitalsManager: manager)))
      logs.onEmit(logRecord: self.record())
      done.signal()
    }
    XCTAssertEqual(done.wait(timeout: .now() + 10), .success)

    XCTAssertNotEqual(other, currentThreadID())
    XCTAssertEqual(stamped?[threadIDKey], .int(other))
    XCTAssertEqual(stamped?[isMainKey], .bool(false))
    XCTAssertEqual(next.records.first?.attributes[threadIDKey], .int(other))
    XCTAssertEqual(next.records.first?.attributes[isMainKey], .bool(false))
  }

  func testTheThreadIsStampedWholeOrNotAtAll() throws {
    for (key, value) in [threadIDKey: AttributeValue.int(7), isMainKey: .bool(false)] {
      let span = span(VitalsSpanProcessor(vitalsManager: makeManager())) { $0.setAttribute(key: key, value: value) }

      XCTAssertEqual(try attributes(of: span),
                     expected.filter { ![threadIDKey, isMainKey].contains($0.key) }.merging([key: value]) { $1 })
    }
  }

  func testTheThreadCanBeOptedOutOf() throws {
    let manager = VitalsManager(process, battery: FakeBattery(), configuration: VitalsConfig(thread: false))
    process.advance(second, cpuTime: second)

    XCTAssertEqual(try attributes(of: span(VitalsSpanProcessor(vitalsManager: manager))),
                   expected.filter { ![threadIDKey, isMainKey].contains($0.key) })
  }

  // MARK: - Registered managers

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

  func testALogRecordGetsOnlyTheGroupsThatFitItsLimits() {
    for (slots, fitting) in fittingBySlots.enumerated() {
      let next = RecordingLogRecordProcessor()
      VitalsLogRecordProcessor(nextProcessor: next, vitalsManager: makeManager(), logLimits: LogLimits(maxAttributeCount: 1 + slots))
        .onEmit(logRecord: record(["own": .string("kept")]))

      XCTAssertEqual(next.records.map(\.attributes), [fitting.merging(["own": .string("kept")]) { $1 }], "\(slots) free")
    }
  }

  func testALogRecordGetsNoReadingsWhenItsLimitAllowsNoAttributes() {
    let next = RecordingLogRecordProcessor()
    VitalsLogRecordProcessor(nextProcessor: next, vitalsManager: makeManager(), logLimits: LogLimits(maxAttributeCount: 0))
      .onEmit(logRecord: record())

    XCTAssertEqual(next.records.map(\.attributes), [[:]])
  }

  func testARecordIsForwardedWhenNothingIsAvailable() {
    let next = RecordingLogRecordProcessor()
    let manager = VitalsManager(process, configuration: VitalsConfig(cpu: false, memory: false, battery: false, thread: false))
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

  // MARK: - app.vitals

  func testAnAppVitalsEventKeepsItsOwnReadingsAndGetsTheBatteryButNoThread() {
    let manager = makeManager()
    let next = RecordingLogRecordProcessor()
    let cpuReads = process.cpuReads
    let memoryReads = process.memoryReads

    VitalsLogRecordProcessor(nextProcessor: next, vitalsManager: manager)
      .onEmit(logRecord: record([memoryKey: .int(7)], eventName: "app.vitals", scope: "io.opentelemetry.vitals"))

    let stamped = expected.filter { !$0.key.hasPrefix("process.") && ![threadIDKey, isMainKey].contains($0.key) }
    XCTAssertEqual(next.records.first?.attributes, stamped.merging([memoryKey: .int(7)]) { $1 })
    XCTAssertEqual(process.cpuReads, cpuReads)
    XCTAssertEqual(process.memoryReads, memoryReads)
  }

  func testAnAppVitalsRecordOfAnotherScopeIsStampedLikeAnyOther() {
    let next = RecordingLogRecordProcessor()

    VitalsLogRecordProcessor(nextProcessor: next, vitalsManager: makeManager())
      .onEmit(logRecord: record(eventName: "app.vitals", scope: "other"))

    XCTAssertEqual(next.records.first?.attributes, expected)
  }

  // MARK: - Helpers

  private func span(_ processor: VitalsSpanProcessor,
                    limits: SpanLimits = SpanLimits(),
                    configure: (SpanBuilder) -> Void = { _ in }) -> Span {
    let builder = TracerProviderBuilder().with(spanLimits: limits).add(spanProcessor: processor).build()
      .get(instrumentationName: "test").spanBuilder(spanName: "span")
    configure(builder)
    return builder.startSpan()
  }

  private func attributes(of span: Span) throws -> [String: AttributeValue] {
    try XCTUnwrap(span as? ReadableSpan).getAttributes()
  }

  private func record(_ attributes: [String: AttributeValue] = [:],
                      eventName: String? = nil,
                      scope: String = "") -> ReadableLogRecord {
    ReadableLogRecord(resource: Resource(attributes: [:]),
                      instrumentationScopeInfo: InstrumentationScopeInfo(name: scope),
                      timestamp: Date(),
                      attributes: attributes,
                      eventName: eventName)
  }
}

/// The thread's identifier by another route than the module's, the Mach one.
private func currentThreadID() -> Int {
  var info = thread_identifier_info_data_t()
  let words = MemoryLayout<thread_identifier_info_data_t>.size / MemoryLayout<natural_t>.size
  var count = mach_msg_type_number_t(words)
  let port = mach_thread_self()
  defer { mach_port_deallocate(mach_task_self_, port) }
  let result = withUnsafeMutablePointer(to: &info) { pointer in
    pointer.withMemoryRebound(to: integer_t.self, capacity: words) {
      thread_info(port, thread_flavor_t(THREAD_IDENTIFIER_INFO), $0, &count)
    }
  }
  return result == KERN_SUCCESS ? Int(info.thread_id) : -1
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
