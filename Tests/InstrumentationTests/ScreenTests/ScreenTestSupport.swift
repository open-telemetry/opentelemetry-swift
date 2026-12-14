/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import OpenTelemetryApi
@testable import OpenTelemetrySdk
@testable import ScreenInstrumentation
import Sessions

/// Collects the log records a processor is handed.
final class RecordingLogRecordProcessor: LogRecordProcessor, @unchecked Sendable {
  private let lock = NSLock()
  private var _records: [ReadableLogRecord] = []
  private var _shutdownCount = 0
  private var _forceFlushCount = 0

  var records: [ReadableLogRecord] { lock.withLock { _records } }
  var shutdownCount: Int { lock.withLock { _shutdownCount } }
  var forceFlushCount: Int { lock.withLock { _forceFlushCount } }

  func onEmit(logRecord: ReadableLogRecord) {
    lock.withLock { _records.append(logRecord) }
  }

  func shutdown(explicitTimeout: TimeInterval?) -> ExportResult {
    lock.withLock { _shutdownCount += 1 }
    return .success
  }

  func forceFlush(explicitTimeout: TimeInterval?) -> ExportResult {
    lock.withLock { _forceFlushCount += 1 }
    return .success
  }
}

/// Collects the spans a processor sees end.
final class RecordingSpanProcessor: SpanProcessor, @unchecked Sendable {
  var isStartRequired = false
  var isEndRequired = true

  private let lock = NSLock()
  private var _spans: [SpanData] = []

  var spans: [SpanData] { lock.withLock { _spans } }

  func onStart(parentContext: SpanContext?, span: ReadableSpan) {}

  func onEnd(span: ReadableSpan) {
    let data = span.toSpanData()
    lock.withLock { _spans.append(data) }
  }

  func shutdown(explicitTimeout: TimeInterval?) {}

  func forceFlush(timeout: TimeInterval?) {}
}

/// A span the processors can write attributes to.
final class StubReadableSpan: ReadableSpan, @unchecked Sendable {
  var capturedAttributes: [String: AttributeValue] = [:]

  var hasEnded = false
  var latency: TimeInterval = 0
  var kind: SpanKind = .internal
  var instrumentationScopeInfo = InstrumentationScopeInfo()
  var name = "StubSpan"
  var context: SpanContext = .create(traceId: TraceId.random(),
                                     spanId: SpanId.random(),
                                     traceFlags: TraceFlags(),
                                     traceState: TraceState())
  var isRecording = true
  var status: Status = .unset
  var description = "StubReadableSpan"

  func getAttributes() -> [String: AttributeValue] { capturedAttributes }

  func setAttributes(_ attributes: [String: AttributeValue]) {
    capturedAttributes.merge(attributes) { _, new in new }
  }

  func setAttribute(key: String, value: AttributeValue?) {
    guard let value else { return }
    capturedAttributes[key] = value
  }

  func end() {}
  func end(time: Date) {}

  func toSpanData() -> SpanData {
    SpanData(traceId: context.traceId,
             spanId: context.spanId,
             traceFlags: context.traceFlags,
             traceState: TraceState(),
             resource: Resource(attributes: [String: AttributeValue]()),
             instrumentationScope: InstrumentationScopeInfo(),
             name: name,
             kind: kind,
             startTime: Date(),
             endTime: Date(),
             hasRemoteParent: false)
  }

  func updateName(name: String) { self.name = name }

  func addEvent(name: String) {}
  func addEvent(name: String, attributes: [String: AttributeValue]) {}
  func addEvent(name: String, timestamp: Date) {}
  func addEvent(name: String, attributes: [String: AttributeValue], timestamp: Date) {}
  func recordException(_ exception: SpanException) {}
  func recordException(_ exception: any SpanException, timestamp: Date) {}
  func recordException(_ exception: any SpanException, attributes: [String: AttributeValue]) {}
  func recordException(_ exception: any SpanException,
                       attributes: [String: AttributeValue],
                       timestamp: Date) {}
  func addLink(spanContext: SpanContext, attributes: [String: AttributeValue]) {}
}

enum ScreenTestFixtures {
  /// A tracker whose sessions and navigation count stay in memory and its own defaults suite, so
  /// no test writes the shared session record that the Sessions tests read.
  static func makeTracker(configuration: ScreenInstrumentationConfiguration = .init(),
                          schedule: @escaping ScreenTracker.Schedule = ScreenTracker.scheduleOnMainQueue) -> ScreenTracker {
    let sessionManager = try! SessionManager(persistence: InMemorySessionPersistence())
    let defaults = UserDefaults(suiteName: "ScreenTests.\(UUID().uuidString)")!
    return ScreenTracker(configuration: configuration, sessionManager: sessionManager, userDefaults: defaults, schedule: schedule)
  }

  /// Registers providers that record everything, and returns what they recorded.
  @discardableResult
  static func registerRecordingProviders() -> (spans: RecordingSpanProcessor, logs: RecordingLogRecordProcessor) {
    let spanProcessor = RecordingSpanProcessor()
    let logProcessor = RecordingLogRecordProcessor()

    OpenTelemetry.registerTracerProvider(tracerProvider:
      TracerProviderBuilder().add(spanProcessor: spanProcessor).build())
    OpenTelemetry.registerLoggerProvider(loggerProvider:
      LoggerProviderBuilder().with(processors: [logProcessor]).build())

    return (spanProcessor, logProcessor)
  }

  static func logRecord(attributes: [String: AttributeValue] = [:]) -> ReadableLogRecord {
    ReadableLogRecord(resource: Resource(attributes: [:]),
                      instrumentationScopeInfo: InstrumentationScopeInfo(),
                      timestamp: Date(),
                      observedTimestamp: Date(),
                      spanContext: nil,
                      severity: .info,
                      body: .string("test"),
                      attributes: attributes)
  }

  static func string(_ value: AttributeValue?) -> String? {
    guard case let .string(string)? = value else { return nil }
    return string
  }
}

#if canImport(Darwin)
  import InstrumentationCommon

  /// Holds each read until the test fires it, standing in for the display link.
  final class FakeFirstFrameReader: FirstFrameReader, @unchecked Sendable {
    private let lock = NSLock()
    private var completions: [UUID: (Date) -> Void] = [:]
    private var _cancelledCount = 0

    var pendingCount: Int { lock.withLock { completions.count } }
    var cancelledCount: Int { lock.withLock { _cancelledCount } }

    func readFirstFrame(_ completion: @escaping (Date) -> Void) -> FirstFrameRead {
      let id = UUID()
      lock.withLock { completions[id] = completion }
      return Read(reader: self, id: id)
    }

    /// Reports `time` as the next displayed frame to every pending read.
    func fire(at time: Date) {
      let pending = lock.withLock {
        defer { completions.removeAll() }
        return Array(completions.values)
      }
      pending.forEach { $0(time) }
    }

    private func cancel(_ id: UUID) {
      lock.withLock {
        if completions.removeValue(forKey: id) != nil { _cancelledCount += 1 }
      }
    }

    private struct Read: FirstFrameRead {
      let reader: FakeFirstFrameReader
      let id: UUID

      func cancel() { reader.cancel(id) }
    }
  }
#endif

/// Holds a session record in memory, so a second manager over it acts like a relaunch.
final class InMemorySessionPersistence: SessionPersistence, @unchecked Sendable {
  private let lock = NSLock()
  private var data: Data?

  func read() -> Data? { lock.withLock { data } }

  func write(_ data: Data) -> Bool {
    lock.withLock { self.data = data }
    return true
  }

  func clear() -> Bool {
    lock.withLock { data = nil }
    return true
  }
}
