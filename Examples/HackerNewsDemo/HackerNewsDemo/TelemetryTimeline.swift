/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Combine
import Foundation
import OpenTelemetryApi
import OpenTelemetryProtocolExporterCommon
import OpenTelemetrySdk
import SwiftProtobuf

/// One span or log record as the SDK handed it to the processors, kept for the in-app timeline.
struct TimelineEntry: Identifiable, Equatable {
  enum Kind: String, Equatable {
    case span
    case log
    case event
  }

  struct Attribute: Hashable {
    let key: String
    let value: String
  }

  struct SpanEvent: Hashable {
    let timestamp: Date
    let name: String
    let attributes: [Attribute]
  }

  let id: String
  let kind: Kind
  let name: String
  let scope: String
  let timestamp: Date
  let endTime: Date?
  let traceId: String?
  let spanId: String?
  let parentSpanId: String?
  let spanKind: SpanKind?
  let status: Status?
  let severity: Severity?
  let body: String?
  /// A short line picked from well-known attributes, such as an HTTP span's status and URL.
  let summary: String?
  let attributes: [Attribute]
  let events: [SpanEvent]
  /// The name with numbers and ids masked, so "Generated Span 12 of 500" and
  /// "Generated Span 13 of 500" count as one kind of record.
  let groupName: String
  /// Encoded only when the detail view asks: at a high record rate, encoding every span twice
  /// on the thread that ends it would cost more than the span.
  private let encodeOTLP: () -> String

  /// The record as OTLP/JSON, the shape a collector receives, with its resource and scope.
  var rawJSON: String { encodeOTLP() }

  /// Records of the same kind, scope and masked name.
  var groupKey: String { "\(kind.rawValue) \(scope) \(groupName)" }

  static func == (lhs: TimelineEntry, rhs: TimelineEntry) -> Bool {
    lhs.id == rhs.id && lhs.endTime == rhs.endTime && lhs.status == rhs.status
  }

  var isInFlight: Bool { kind == .span && endTime == nil }

  var duration: TimeInterval? { endTime.map { $0.timeIntervalSince(timestamp) } }

  var isError: Bool {
    if status?.isError == true { return true }
    if let severity { return severity >= .error }
    return false
  }

  init(span: SpanData) {
    id = "span-\(span.spanId.hexString)"
    kind = .span
    name = span.name
    scope = span.instrumentationScope.name
    timestamp = span.startTime
    endTime = span.hasEnded ? span.endTime : nil
    traceId = span.traceId.hexString
    spanId = span.spanId.hexString
    parentSpanId = span.parentSpanId?.hexString
    spanKind = span.kind
    status = span.status
    severity = nil
    body = nil
    summary = Self.summary(span.attributes)
    attributes = Self.sorted(span.attributes)
    events = span.events.map {
      SpanEvent(timestamp: $0.timestamp, name: $0.name, attributes: Self.sorted($0.attributes))
    }
    groupName = Self.maskedName(span.name)
    encodeOTLP = { Self.otlpJSON(SpanAdapter.toProtoResourceSpans(spanDataList: [span]).first) }
  }

  init(log: ReadableLogRecord) {
    id = "log-\(UUID().uuidString)"
    kind = log.eventName == nil ? .log : .event
    name = log.eventName ?? log.body?.description ?? "log"
    scope = log.instrumentationScopeInfo.name
    timestamp = log.timestamp
    endTime = nil
    let spanContext = log.spanContext.flatMap { $0.isValid ? $0 : nil }
    traceId = spanContext?.traceId.hexString
    spanId = nil
    parentSpanId = spanContext?.spanId.hexString
    spanKind = nil
    status = nil
    severity = log.severity
    body = log.body?.description
    summary = log.eventName == nil ? nil : body ?? Self.summary(log.attributes) ?? log.attributes["session.id"]?.description
    attributes = Self.sorted(log.attributes)
    events = []
    groupName = Self.maskedName(name)
    encodeOTLP = { Self.otlpJSON(LogRecordAdapter.toProtoResourceRecordLog(logRecordList: [log]).first) }
  }

  private static let idPattern = try! NSRegularExpression(pattern: "\\b[0-9A-Fa-f]{8,}(?:-[0-9A-Fa-f]{4,})*\\b")
  private static let numberPattern = try! NSRegularExpression(pattern: "\\d+(?:\\.\\d+)?")

  static func maskedName(_ name: String) -> String {
    let withoutIds = idPattern.stringByReplacingMatches(
      in: name, range: NSRange(name.startIndex..., in: name), withTemplate: "‹id›"
    )
    return numberPattern.stringByReplacingMatches(
      in: withoutIds, range: NSRange(withoutIds.startIndex..., in: withoutIds), withTemplate: "#"
    )
  }

  private static func summary(_ attributes: [String: AttributeValue]) -> String? {
    let status = (attributes["http.response.status_code"] ?? attributes["http.status_code"])?.description
    if let url = (attributes["url.full"] ?? attributes["http.url"])?.description,
       let components = URLComponents(string: url) {
      return [status, (components.host ?? "") + components.path].compactMap { $0 }.joined(separator: " ")
    }
    return attributes["app.start.type"]?.description
  }

  private static func sorted(_ attributes: [String: AttributeValue]) -> [Attribute] {
    attributes.map { Attribute(key: $0.key, value: $0.value.description) }.sorted { $0.key < $1.key }
  }

  private static func otlpJSON(_ message: (some SwiftProtobuf.Message)?) -> String {
    guard let message else { return "{}" }
    do {
      let object = try JSONSerialization.jsonObject(with: message.jsonUTF8Data())
      let data = try JSONSerialization.data(
        withJSONObject: hexIds(object),
        options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      )
      return String(decoding: data, as: UTF8.self)
    } catch {
      return "Could not encode as JSON: \(error)"
    }
  }

  /// OTLP/JSON writes trace and span ids as hex, where the protobuf JSON mapping writes base64.
  private static func hexIds(_ value: Any) -> Any {
    if let array = value as? [Any] { return array.map(hexIds) }
    guard let object = value as? [String: Any] else { return value }
    return object.reduce(into: [String: Any]()) { result, pair in
      if ["traceId", "spanId", "parentSpanId"].contains(pair.key),
         let base64 = pair.value as? String,
         let bytes = Data(base64Encoded: base64) {
        result[pair.key] = bytes.map { String(format: "%02x", $0) }.joined()
      } else {
        result[pair.key] = hexIds(pair.value)
      }
    }
  }
}

/// What the SDK produced in this launch, newest first, for the Telemetry tab and the floating bar.
///
/// Processors hand records over from any thread with `enqueue`. The timeline applies them on
/// the main queue at most five times a second, so a load test that emits thousands of records a
/// second redraws the UI a few times instead of once per record. It holds a bounded window of
/// records so a long session cannot grow memory, keeps running statistics for every record since
/// the last clear, and never emits telemetry itself.
final class TelemetryTimeline: ObservableObject {
  static let shared = TelemetryTimeline()

  static let capacity = 500
  private static let flushInterval: TimeInterval = 0.2
  private static let rememberedSpanLimit = 5000
  private static let barEnabledKey = "HackerNewsDemo.TelemetryBar.enabled"

  enum Change: Equatable {
    case started
    case ended
    case emitted
  }

  struct Latest: Equatable {
    let entry: TimelineEntry
    let change: Change
  }

  /// What the Telemetry tab draws: the live state, or the state when the person paused it.
  struct Snapshot {
    let entries: [TimelineEntry]
    let aggregates: [String: TimelineAggregate]
    let total: TimelineAggregate?
    let aggregateIdByEntryId: [String: String]
    let takenAt: Date?
  }

  @Published private(set) var entries: [TimelineEntry] = []
  @Published private(set) var latest: Latest?
  @Published private(set) var droppedCount = 0
  /// Statistics per kind of record since the last clear, keyed by `TimelineAggregate.id`.
  @Published private(set) var aggregates: [String: TimelineAggregate] = [:]
  /// Statistics over every record since the last clear.
  @Published private(set) var total: TimelineAggregate?
  @Published private(set) var pausedSnapshot: Snapshot?
  @Published var isBarEnabled: Bool {
    didSet { UserDefaults.standard.set(isBarEnabled, forKey: Self.barEnabledKey) }
  }

  enum Filter: String, CaseIterable, Identifiable {
    case all = "All"
    case spans = "Spans"
    case logs = "Logs"
    case events = "Events"

    var id: String { rawValue }

    func includes(_ kind: TimelineEntry.Kind) -> Bool {
      switch self {
      case .all: true
      case .spans: kind == .span
      case .logs: kind == .log
      case .events: kind == .event
      }
    }

    func includes(_ entry: TimelineEntry) -> Bool { includes(entry.kind) }
  }

  /// The Telemetry tab's segment. Kept here so the floating bar can open the tab on events.
  @Published var filter = Filter.all

  /// Set by the scene so the floating bar can switch to the Telemetry tab.
  var showTimeline: (() -> Void)?

  private let pendingLock = NSLock()
  private var pending: [(entry: TimelineEntry, change: Change)] = []
  private var isFlushScheduled = false

  private var aggregateStore: [String: TimelineAggregate] = [:]
  private var totalStore: TimelineAggregate?
  private var aggregateIdBySpanId: [String: String] = [:]
  private var rememberedSpanIds: [String] = []
  private var aggregateIdByEntryId: [String: String] = [:]

  private init() {
    isBarEnabled = UserDefaults.standard.bool(forKey: Self.barEnabledKey)
  }

  var isPaused: Bool { pausedSnapshot != nil }

  var shown: Snapshot {
    pausedSnapshot ?? Snapshot(
      entries: entries, aggregates: aggregates, total: total,
      aggregateIdByEntryId: aggregateIdByEntryId, takenAt: nil
    )
  }

  /// Records that arrived after the person paused the tab.
  var countSincePause: Int {
    guard let pausedSnapshot else { return 0 }
    return (total?.count ?? 0) - (pausedSnapshot.total?.count ?? 0)
  }

  var inFlightCount: Int { shown.entries.lazy.filter(\.isInFlight).count }

  func entries(inTrace traceId: String) -> [TimelineEntry] {
    shown.entries.filter { $0.traceId == traceId }.sorted { $0.timestamp < $1.timestamp }
  }

  func togglePause() {
    pausedSnapshot = isPaused ? nil : Snapshot(
      entries: entries, aggregates: aggregates, total: total,
      aggregateIdByEntryId: aggregateIdByEntryId, takenAt: Date()
    )
  }

  /// Hands a record to the timeline. Safe to call from any thread.
  func enqueue(_ entry: TimelineEntry, change: Change) {
    pendingLock.lock()
    pending.append((entry, change))
    let needsFlush = !isFlushScheduled
    isFlushScheduled = true
    pendingLock.unlock()

    if needsFlush {
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.flushInterval) { [self] in flush() }
    }
  }

  func clear() {
    entries.removeAll()
    latest = nil
    droppedCount = 0
    aggregateStore.removeAll()
    totalStore = nil
    aggregateIdBySpanId.removeAll()
    rememberedSpanIds.removeAll()
    aggregateIdByEntryId.removeAll()
    aggregates = [:]
    total = nil
    pausedSnapshot = nil
  }

  private func flush() {
    pendingLock.lock()
    let batch = pending
    pending = []
    isFlushScheduled = false
    pendingLock.unlock()

    guard let last = batch.last else { return }
    let knownIds = Set(entries.lazy.map(\.id))
    var newestById: [String: TimelineEntry] = [:]
    var arrivalOrder: [String] = []
    for (entry, change) in batch {
      if newestById[entry.id] == nil, !knownIds.contains(entry.id) { arrivalOrder.append(entry.id) }
      newestById[entry.id] = entry
      aggregate(entry, change: change)
    }

    var next = arrivalOrder.reversed().compactMap { newestById[$0] }
    next += entries.lazy.map { newestById[$0.id] ?? $0 }
    if next.count > Self.capacity {
      droppedCount += next.count - Self.capacity
      next.removeLast(next.count - Self.capacity)
    }
    let keptIds = Set(next.lazy.map(\.id))
    aggregateIdByEntryId = aggregateIdByEntryId.filter { keptIds.contains($0.key) }

    entries = next
    aggregates = aggregateStore
    total = totalStore
    latest = Latest(entry: last.entry, change: last.change)
  }

  /// Counts the record under its kind and its parent's kind, so the aggregated view can show
  /// the hierarchy: a span inside `app.start` counts apart from one with no parent.
  private func aggregate(_ entry: TimelineEntry, change: Change) {
    let parentId = entry.parentSpanId.flatMap { aggregateIdBySpanId[$0] }
    let id = entry.spanId.flatMap { aggregateIdBySpanId[$0] }
      ?? [parentId, entry.groupKey].compactMap { $0 }.joined(separator: " › ")
    if aggregateStore[id] == nil {
      aggregateStore[id] = TimelineAggregate(id: id, parentId: parentId, entry: entry)
    }
    aggregateIdByEntryId[entry.id] = id

    switch change {
    case .started:
      if let spanId = entry.spanId { remember(spanId: spanId, aggregateId: id) }
      aggregateStore[id]?.spanStarted()
    case .ended, .emitted:
      aggregateStore[id]?.add(entry, endsFlight: change == .ended)
      if totalStore == nil {
        totalStore = TimelineAggregate(id: "all", parentId: nil, kind: entry.kind, name: "All records", scope: "", at: entry.timestamp)
      }
      totalStore?.add(entry, endsFlight: false)
    }
  }

  private func remember(spanId: String, aggregateId: String) {
    if aggregateIdBySpanId.updateValue(aggregateId, forKey: spanId) == nil {
      rememberedSpanIds.append(spanId)
    }
    guard rememberedSpanIds.count > Self.rememberedSpanLimit else { return }
    let forgotten = rememberedSpanIds.prefix(Self.rememberedSpanLimit / 2)
    for spanId in forgotten { aggregateIdBySpanId[spanId] = nil }
    rememberedSpanIds.removeFirst(forgotten.count)
  }
}

/// Copies every span into the timeline when it starts and again when it ends.
///
/// A processor rather than an exporter: it sees spans the moment they start, with no batching
/// delay, and sees what the exporters will be handed, after the processors registered before it,
/// such as `SessionSpanProcessor`, have stamped their attributes.
struct TimelineSpanProcessor: SpanProcessor {
  let isStartRequired = true
  let isEndRequired = true

  func onStart(parentContext: SpanContext?, span: ReadableSpan) {
    TelemetryTimeline.shared.enqueue(TimelineEntry(span: span.toSpanData()), change: .started)
  }

  mutating func onEnd(span: ReadableSpan) {
    TelemetryTimeline.shared.enqueue(TimelineEntry(span: span.toSpanData()), change: .ended)
  }

  mutating func shutdown(explicitTimeout: TimeInterval?) {}

  func forceFlush(timeout: TimeInterval?) {}
}

/// Copies every log record into the timeline, then passes it on unchanged.
///
/// Chained after `SessionLogRecordProcessor` and in front of the batch processor, so the
/// timeline shows the same session-stamped record the exporter receives.
final class TimelineLogRecordProcessor: LogRecordProcessor {
  private let nextProcessor: LogRecordProcessor

  init(nextProcessor: LogRecordProcessor) {
    self.nextProcessor = nextProcessor
  }

  func onEmit(logRecord: ReadableLogRecord) {
    TelemetryTimeline.shared.enqueue(TimelineEntry(log: logRecord), change: .emitted)
    nextProcessor.onEmit(logRecord: logRecord)
  }

  func forceFlush(explicitTimeout: TimeInterval?) -> ExportResult {
    nextProcessor.forceFlush(explicitTimeout: explicitTimeout)
  }

  func shutdown(explicitTimeout: TimeInterval?) -> ExportResult {
    nextProcessor.shutdown(explicitTimeout: explicitTimeout)
  }
}
