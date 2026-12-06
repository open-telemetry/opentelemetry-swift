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
  enum Kind: String, CaseIterable, Equatable {
    case span
    case log
    case event
  }

  struct Attribute: Hashable {
    let key: String
    let value: String
  }

  struct SpanEvent: Hashable, Identifiable {
    /// The event's position in its span, so identical events stay distinct rows.
    let id: Int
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

  static func id(spanId: String) -> String { "span-\(spanId)" }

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
    id = Self.id(spanId: span.spanId.hexString)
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
    events = span.events.enumerated().map {
      SpanEvent(id: $0.offset, timestamp: $0.element.timestamp, name: $0.element.name, attributes: Self.sorted($0.element.attributes))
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
    summary = log.eventName == nil ? nil : body ?? Self.summary(log.attributes) ?? log.attributes[SemanticConventions.Session.id.rawValue]?.description
    attributes = Self.sorted(log.attributes)
    events = []
    groupName = Self.maskedName(name)
    encodeOTLP = { Self.otlpJSON(LogRecordAdapter.toProtoResourceRecordLog(logRecordList: [log]).first) }
  }

  // `URLSessionInstrumentation` still emits the old HTTP keys under its default semantic
  // convention, and the current `SemanticConventions` no longer names them.
  private static let legacyStatusCodeKey = "http.status_code"
  private static let legacyURLKey = "http.url"
  // `FederatedSemanticConventions.App.startType`, which lives in a target the app cannot link.
  private static let appStartTypeKey = "app.start.type"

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
    let status = (attributes[SemanticConventions.Http.responseStatusCode.rawValue] ?? attributes[legacyStatusCodeKey])?.description
    if let url = (attributes[SemanticConventions.Url.full.rawValue] ?? attributes[legacyURLKey])?.description,
       let components = URLComponents(string: url) {
      return [status, (components.host ?? "") + components.path].compactMap { $0 }.joined(separator: " ")
    }
    return attributes[appStartTypeKey]?.description
  }

  private static func sorted(_ attributes: [String: AttributeValue]) -> [Attribute] {
    attributes.map { Attribute(key: $0.key, value: $0.value.description) }.sorted { $0.key < $1.key }
  }

  private static func otlpJSON(_ message: (some SwiftProtobuf.Message)?) -> String {
    guard let message else { return "{}" }
    do {
      // OTLP/JSON writes enums as integers, where the protobuf JSON mapping writes their names.
      var options = JSONEncodingOptions()
      options.alwaysPrintEnumsAsInts = true
      let object = try JSONSerialization.jsonObject(with: message.jsonUTF8Data(options: options))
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
/// Processors hand records over from any thread with `enqueue`. The timeline turns them into
/// entries on a background queue and applies them on the main queue at most five times a second,
/// so a load test that emits thousands of records a second redraws the UI a few times instead of
/// once per record. It holds a bounded window of records so a long session cannot grow memory,
/// keeps running statistics for every record since the last clear, and never emits telemetry
/// itself.
final class TelemetryTimeline: ObservableObject {
  static let shared = TelemetryTimeline()

  static let capacity = 500
  /// The most in-flight spans the timeline keeps bookkeeping for, so spans that never end cannot
  /// grow it without bound. Past it the oldest stop being tracked, and their ends count nowhere.
  static let inFlightTrackingCapacity = 2 * capacity
  /// The most kinds of record the aggregates track apart. Records of any further kind count
  /// together under `overflowAggregateId(for:)` their record kind, and in the totals as usual.
  static let aggregateCapacity = 500
  static func overflowAggregateId(for kind: TimelineEntry.Kind) -> String {
    "other kinds " + kind.rawValue
  }
  static let defaultFlushInterval: TimeInterval = 0.2
  private static let barEnabledKey = "HackerNewsDemo.TelemetryBar.enabled"
  private static let processingQueueLabel = "HackerNewsDemo.TelemetryTimeline.processing"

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
    let droppedCount: Int
    let untrackedSpanCount: Int
    let takenAt: Date?
  }

  /// A record as a processor handed it over, before it becomes a `TimelineEntry`.
  private enum Captured {
    case span(SpanData, Change)
    case log(ReadableLogRecord)

    var entry: (entry: TimelineEntry, change: Change) {
      switch self {
      case let .span(span, change): (TimelineEntry(span: span), change)
      case let .log(log): (TimelineEntry(log: log), .emitted)
      }
    }
  }

  @Published private(set) var entries: [TimelineEntry] = []
  @Published private(set) var latest: Latest?
  @Published private(set) var droppedCount = 0
  /// In-flight spans the timeline stopped tracking at `inFlightTrackingCapacity`.
  @Published private(set) var untrackedSpanCount = 0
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

    /// The filter that shows `entry`: Events for an event, this filter if it already includes
    /// the entry, otherwise All.
    func revealing(_ entry: TimelineEntry) -> Filter {
      if entry.kind == .event { return .events }
      return includes(entry) ? self : .all
    }
  }

  /// The Telemetry tab's segment. Kept here so the floating bar can open the tab on its latest record.
  @Published var filter = Filter.all

  /// A detail the Telemetry tab pushed.
  enum Route: Hashable {
    case entry(String)
    case aggregate(String)
  }

  /// The Telemetry tab's pushed details. Kept here so Clear and the floating bar return the tab
  /// to its list instead of a detail of records that may be gone.
  @Published var route: [Route] = []

  /// Set by the scene so the floating bar can switch to the Telemetry tab.
  var showTimeline: (() -> Void)?

  /// Opens the Telemetry tab on its list, with a filter that shows the latest record.
  func openTimeline() {
    route.removeAll()
    if let latest { filter = filter.revealing(latest.entry) }
    showTimeline?()
  }

  private let flushInterval: TimeInterval
  private let processingQueue = DispatchQueue(label: TelemetryTimeline.processingQueueLabel, qos: .utility)
  private let pendingLock = NSLock()
  private var pending: [Captured] = []
  /// Set by the enqueue that schedules a flush and cleared only by that flush, so a refresh in
  /// between cannot start a second stream of flushes.
  private var isFlushScheduled = false
  /// Bumped by `clear()`, so a batch read before the clear is not applied after it.
  private var generation = 0

  private var aggregateStore: [String: TimelineAggregate] = [:]
  private var totalStore: TimelineAggregate?
  /// The aggregate of each span that started and has not ended, so its children and its own
  /// end count in the right place. Once a span ends, `aggregateIdByEntryId` keeps its children
  /// in place while the span stays in the window.
  private var aggregateIdBySpanId: [String: String] = [:]
  /// Span ids in the order they started, oldest first, to untrack the oldest. Ids of spans that
  /// already ended are skipped and compacted away.
  private var trackedSpanIds: [String] = []
  /// Spans untracked while in flight, the newest `inFlightTrackingCapacity` of them, so their
  /// ends count nowhere.
  private var untrackedSpanIds: Set<String> = []
  private var untrackedSpanOrder: [String] = []
  private var aggregateIdByEntryId: [String: String] = [:]
  /// Spans that left the window while in flight, the newest `inFlightTrackingCapacity` of them.
  /// Their ends still count in the aggregates, but do not come back into the window.
  private(set) var droppedInFlightIds: Set<String> = []
  private var droppedInFlightOrder: [String] = []

  var trackedInFlightSpanCount: Int { aggregateIdBySpanId.count }
  var untrackedSpanIdCount: Int { untrackedSpanIds.count }

  init(flushInterval: TimeInterval = TelemetryTimeline.defaultFlushInterval) {
    self.flushInterval = flushInterval
    isBarEnabled = UserDefaults.standard.bool(forKey: Self.barEnabledKey)
  }

  var isPaused: Bool { pausedSnapshot != nil }

  var hasScheduledFlush: Bool {
    pendingLock.lock()
    defer { pendingLock.unlock() }
    return isFlushScheduled
  }

  var shown: Snapshot { pausedSnapshot ?? snapshot(takenAt: nil) }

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
    pausedSnapshot = isPaused ? nil : snapshot(takenAt: Date())
  }

  /// Applies the records not yet applied, without waiting for the next flush, and moves a
  /// paused tab's snapshot up to now. A paused tab stays paused.
  @MainActor
  func refresh() async {
    await withCheckedContinuation { continuation in flushNow { continuation.resume() } }
    if isPaused { pausedSnapshot = snapshot(takenAt: Date()) }
  }

  private func flushNow(then completion: @escaping () -> Void) {
    processingQueue.async { [self] in process(ownsSchedule: false, then: completion) }
  }

  /// Hands a span to the timeline. Safe to call from any thread.
  func enqueue(span: SpanData, change: Change) {
    enqueue(.span(span, change))
  }

  /// Hands a log record to the timeline. Safe to call from any thread.
  func enqueue(log: ReadableLogRecord) {
    enqueue(.log(log))
  }

  /// Empties the timeline and its statistics. A paused tab stays paused, on the empty timeline.
  func clear() {
    pendingLock.lock()
    pending.removeAll()
    generation += 1
    pendingLock.unlock()

    route.removeAll()
    entries.removeAll()
    latest = nil
    droppedCount = 0
    aggregateStore.removeAll()
    totalStore = nil
    aggregateIdBySpanId.removeAll()
    trackedSpanIds.removeAll()
    untrackedSpanIds.removeAll()
    untrackedSpanOrder.removeAll()
    aggregateIdByEntryId.removeAll()
    droppedInFlightIds.removeAll()
    droppedInFlightOrder.removeAll()
    untrackedSpanCount = 0
    aggregates = [:]
    total = nil
    if isPaused { pausedSnapshot = snapshot(takenAt: Date()) }
  }

  private func snapshot(takenAt: Date?) -> Snapshot {
    Snapshot(
      entries: entries, aggregates: aggregates, total: total,
      aggregateIdByEntryId: aggregateIdByEntryId, droppedCount: droppedCount,
      untrackedSpanCount: untrackedSpanCount, takenAt: takenAt
    )
  }

  private func enqueue(_ record: Captured) {
    pendingLock.lock()
    pending.append(record)
    let needsFlush = !isFlushScheduled
    isFlushScheduled = true
    pendingLock.unlock()

    if needsFlush {
      processingQueue.asyncAfter(deadline: .now() + flushInterval) { [self] in process(ownsSchedule: true) }
    }
  }

  /// Builds the entries off the main queue, where masking names and sorting attributes for
  /// thousands of records would stall the UI, then applies them on the main queue.
  private func process(ownsSchedule: Bool, then completion: (() -> Void)? = nil) {
    pendingLock.lock()
    let batch = pending
    pending = []
    if ownsSchedule { isFlushScheduled = false }
    let batchGeneration = generation
    pendingLock.unlock()

    let built = batch.map(\.entry)
    DispatchQueue.main.async { [self] in
      apply(built, generation: batchGeneration)
      completion?()
    }
  }

  private func apply(_ batch: [(entry: TimelineEntry, change: Change)], generation batchGeneration: Int) {
    pendingLock.lock()
    let isCurrent = batchGeneration == generation
    pendingLock.unlock()
    guard isCurrent, let last = batch.last else { return }

    let knownIds = Set(entries.lazy.map(\.id))
    var newestById: [String: TimelineEntry] = [:]
    var arrivalOrder: [String] = []
    for (entry, change) in batch {
      aggregate(entry, change: change)
      if droppedInFlightIds.contains(entry.id) {
        if change == .ended { droppedInFlightIds.remove(entry.id) }
        continue
      }
      if newestById[entry.id] == nil, !knownIds.contains(entry.id) { arrivalOrder.append(entry.id) }
      newestById[entry.id] = entry
    }

    var next = arrivalOrder.reversed().compactMap { newestById[$0] }
    next += entries.lazy.map { newestById[$0.id] ?? $0 }
    if next.count > Self.capacity {
      let dropped = next[Self.capacity...]
      droppedCount += dropped.count
      for id in dropped.lazy.filter(\.isInFlight).map(\.id) where droppedInFlightIds.insert(id).inserted {
        droppedInFlightOrder.append(id)
      }
      next.removeLast(dropped.count)
    }
    while droppedInFlightIds.count > Self.inFlightTrackingCapacity, !droppedInFlightOrder.isEmpty {
      droppedInFlightIds.remove(droppedInFlightOrder.removeFirst())
    }
    if droppedInFlightOrder.count > 2 * Self.inFlightTrackingCapacity {
      droppedInFlightOrder.removeAll { !droppedInFlightIds.contains($0) }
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
  /// A span keeps the parent and name it started with, even if it is renamed before it ends,
  /// so its start, end and children count in one place. Raw and OTLP show the final name.
  private func aggregate(_ entry: TimelineEntry, change: Change) {
    if change == .ended, let spanId = entry.spanId, untrackedSpanIds.remove(spanId) != nil { return }
    let parentId = entry.parentSpanId.flatMap {
      aggregateIdBySpanId[$0] ?? aggregateIdByEntryId[TimelineEntry.id(spanId: $0)]
    }
    var id = entry.spanId.flatMap { aggregateIdBySpanId[$0] }
      ?? [parentId, entry.groupKey].compactMap { $0 }.joined(separator: " › ")
    if aggregateStore[id] == nil {
      let overflowIds = TimelineEntry.Kind.allCases.map(Self.overflowAggregateId(for:))
      let trackedKinds = aggregateStore.keys.filter { !overflowIds.contains($0) }.count
      if trackedKinds < Self.aggregateCapacity {
        aggregateStore[id] = TimelineAggregate(id: id, parentId: parentId, entry: entry)
      } else {
        id = Self.overflowAggregateId(for: entry.kind)
        if aggregateStore[id] == nil {
          aggregateStore[id] = TimelineAggregate(
            id: id, parentId: nil, kind: entry.kind, name: "Other \(entry.kind.rawValue)s", scope: "", at: entry.timestamp
          )
        }
      }
    }
    aggregateIdByEntryId[entry.id] = id

    switch change {
    case .started:
      aggregateStore[id]?.spanStarted()
      if let spanId = entry.spanId { track(spanId: spanId, in: id) }
    case .ended, .emitted:
      let endsCountedFlight = change == .ended
        && entry.spanId.flatMap { aggregateIdBySpanId.removeValue(forKey: $0) } != nil
      aggregateStore[id]?.add(entry, endsFlight: endsCountedFlight)
      if totalStore == nil {
        totalStore = TimelineAggregate(id: "all", parentId: nil, kind: entry.kind, name: "All records", scope: "", at: entry.timestamp)
      }
      totalStore?.add(entry, endsFlight: false)
    }
  }

  /// Tracks a started span, and stops tracking the oldest past `inFlightTrackingCapacity`.
  private func track(spanId: String, in aggregateId: String) {
    aggregateIdBySpanId[spanId] = aggregateId
    trackedSpanIds.append(spanId)
    while aggregateIdBySpanId.count > Self.inFlightTrackingCapacity, !trackedSpanIds.isEmpty {
      let oldest = trackedSpanIds.removeFirst()
      guard let oldestAggregateId = aggregateIdBySpanId.removeValue(forKey: oldest) else { continue }
      aggregateStore[oldestAggregateId]?.spanUntracked()
      untrackedSpanCount += 1
      untrackedSpanIds.insert(oldest)
      untrackedSpanOrder.append(oldest)
    }
    if trackedSpanIds.count > 2 * Self.inFlightTrackingCapacity {
      trackedSpanIds.removeAll { aggregateIdBySpanId[$0] == nil }
    }
    while untrackedSpanIds.count > Self.inFlightTrackingCapacity, !untrackedSpanOrder.isEmpty {
      untrackedSpanIds.remove(untrackedSpanOrder.removeFirst())
    }
    if untrackedSpanOrder.count > 2 * Self.inFlightTrackingCapacity {
      untrackedSpanOrder.removeAll { !untrackedSpanIds.contains($0) }
    }
  }
}

/// Copies every span into the timeline when it starts and again when it ends.
///
/// A processor rather than an exporter: it sees spans the moment they start, with no batching
/// delay, and sees what the exporters will be handed, after the processors registered before it,
/// such as `SessionSpanProcessor`, have stamped their attributes. It only takes a snapshot of the
/// span on the caller's thread; the timeline does the rest elsewhere.
struct TimelineSpanProcessor: SpanProcessor {
  let isStartRequired = true
  let isEndRequired = true

  func onStart(parentContext: SpanContext?, span: ReadableSpan) {
    TelemetryTimeline.shared.enqueue(span: span.toSpanData(), change: .started)
  }

  mutating func onEnd(span: ReadableSpan) {
    TelemetryTimeline.shared.enqueue(span: span.toSpanData(), change: .ended)
  }

  mutating func shutdown(explicitTimeout: TimeInterval?) {}

  func forceFlush(timeout: TimeInterval?) {}
}

/// Copies every log record into the timeline, then passes it on unchanged.
///
/// Chained in front of the batch processor, after the processors that stamp session, user and
/// vitals attributes, so the timeline shows the same record the exporter receives.
final class TimelineLogRecordProcessor: LogRecordProcessor {
  private let nextProcessor: LogRecordProcessor

  init(nextProcessor: LogRecordProcessor) {
    self.nextProcessor = nextProcessor
  }

  func onEmit(logRecord: ReadableLogRecord) {
    TelemetryTimeline.shared.enqueue(log: logRecord)
    nextProcessor.onEmit(logRecord: logRecord)
  }

  func forceFlush(explicitTimeout: TimeInterval?) -> ExportResult {
    nextProcessor.forceFlush(explicitTimeout: explicitTimeout)
  }

  func shutdown(explicitTimeout: TimeInterval?) -> ExportResult {
    nextProcessor.shutdown(explicitTimeout: explicitTimeout)
  }
}
