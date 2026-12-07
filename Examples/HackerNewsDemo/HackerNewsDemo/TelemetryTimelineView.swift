/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Combine
import OpenTelemetryApi
import Sessions
import SwiftUI
import UIKit

enum TimelineStyle {
  static let clock: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm:ss.SSS"
    return formatter
  }()

  static func duration(_ interval: TimeInterval) -> String {
    interval < 1 ? String(format: "%.0f ms", interval * 1000) : String(format: "%.2f s", interval)
  }

  static func status(_ status: Status) -> String {
    if case let .error(description) = status { return "error: \(description)" }
    return status.name
  }

  static func rate(_ perSecond: Double) -> String {
    perSecond < 10 ? String(format: "%.1f/s", perSecond) : String(format: "%.0f/s", perSecond)
  }

  static func icon(for kind: TimelineEntry.Kind) -> String {
    switch kind {
    case .span: "chart.bar.doc.horizontal"
    case .log: "text.alignleft"
    case .event: "bolt.fill"
    }
  }

  static func color(for aggregate: TimelineAggregate) -> Color {
    aggregate.errorCount > 0 ? .red : color(for: aggregate.kind)
  }

  static func color(for kind: TimelineEntry.Kind) -> Color {
    switch kind {
    case .span: .green
    case .log: .gray
    case .event: .purple
    }
  }

  static func field(_ key: String, _ value: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Text(key)
        .foregroundColor(.secondary)
      Spacer(minLength: 0)
      Text(value)
        .multilineTextAlignment(.trailing)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }
    .font(.system(.caption, design: .monospaced))
  }

  static let badgeFont = Font.system(.caption2, design: .monospaced, weight: .medium)
  static let toggleAnimation = Animation.easeInOut(duration: 0.2)

  static func badge(_ text: String, color: Color) -> some View {
    Text(text)
      .font(badgeFont)
      .modifier(CapsuleStyle(background: color))
  }

  static func color(for entry: TimelineEntry) -> Color {
    if entry.isError { return .red }
    return entry.isInFlight ? .orange : color(for: entry.kind)
  }

  static func title(for kind: TimelineEntry.Kind, plural: Bool = false) -> String {
    switch kind {
    case .span: plural ? "Spans" : "Span"
    case .log: plural ? "Log records" : "Log record"
    case .event: plural ? "Events" : "Event"
    }
  }

  /// The record's name followed by its summary, if it has one.
  static func headline(_ entry: TimelineEntry) -> String {
    entry.summary.map { "\(entry.name) \($0)" } ?? entry.name
  }

  /// Session attributes, which every event carries, so a row shows the ones that tell it apart.
  static let sessionAttributeKeys: Set<String> = [
    SemanticConventions.Session.id.rawValue,
    SemanticConventions.Session.previousId.rawValue,
    SessionConstants.sessionSamplingDecision
  ]

  static func badge(for entry: TimelineEntry) -> String {
    switch entry.kind {
    case .span:
      if entry.isInFlight { return "in flight" }
      if case .error = entry.status { return "error" }
      return entry.duration.map(duration) ?? "ended"
    case .log:
      return entry.severity?.description.lowercased() ?? "log"
    case .event:
      return "event"
    }
  }
}

/// A capsule around a short label, such as a count or a status.
struct CapsuleStyle: ViewModifier {
  var foreground = Color.white
  let background: Color

  func body(content: Content) -> some View {
    content
      .foregroundColor(foreground)
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background(background, in: Capsule())
  }
}

/// The Telemetry tab: every span, log record and event this launch produced, either as raw
/// records nested by parent span, or aggregated into running statistics per kind of record.
struct TelemetryTimelineView: View {
  enum Mode: String, CaseIterable, Identifiable {
    case raw = "Raw"
    case aggregated = "Aggregated"

    var id: String { rawValue }
  }

  @ObservedObject var timeline = TelemetryTimeline.shared
  private static let modeKey = "HackerNewsDemo.Telemetry.mode"

  @AppStorage(Self.modeKey) private var mode = Mode.raw
  /// Rows the person expanded or collapsed against their default: records with children start
  /// expanded so the hierarchy shows, bursts start collapsed so one load test is one row.
  @State private var toggledIds: Set<String> = []
  @State private var burstIdentities = RawTimelineNode.BurstIdentities()
  @State private var now = Date()

  private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

  var body: some View {
    let snapshot = timeline.shown
    let rateTime = snapshot.takenAt ?? now
    NavigationStack(path: $timeline.route) {
      List {
        Section {
          Picker("View", selection: $mode) {
            ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
          }
          .pickerStyle(.segmented)
          Picker("Show", selection: $timeline.filter) {
            ForEach(TelemetryTimeline.Filter.allCases) { Text($0.rawValue).tag($0) }
          }
          .pickerStyle(.segmented)
          Toggle(isOn: $timeline.isBarEnabled) {
            Text("Floating telemetry bar")
              .font(.system(.caption, design: .monospaced, weight: .medium))
          }
        } footer: {
          Text(summary(snapshot, at: rateTime))
            .font(.system(.caption2, design: .monospaced))
        }

        switch mode {
        case .raw:
          rawSection(snapshot.entries.filter(timeline.filter.includes))
        case .aggregated:
          aggregatedSections(snapshot, at: rateTime)
        }
      }
      .environment(\.defaultMinListRowHeight, 0)
      .refreshable { await timeline.refresh() }
      .navigationTitle("Telemetry")
      .navigationDestination(for: TelemetryTimeline.Route.self) { route in
        switch route {
        case let .entry(id): TimelineEntryDetailView(entryId: id)
        case let .aggregate(id): AggregateDetailView(aggregateId: id)
        }
      }
      .toolbar {
        ToolbarItem(placement: .navigationBarLeading) {
          Button {
            timeline.togglePause()
          } label: {
            Label(timeline.isPaused ? "Resume" : "Pause", systemImage: timeline.isPaused ? "play.fill" : "pause.fill")
          }
        }
        ToolbarItem(placement: .navigationBarTrailing) {
          Button(role: .destructive) {
            timeline.clear()
            toggledIds.removeAll()
          } label: {
            Label("Clear", systemImage: "trash")
          }
        }
      }
      .onReceive(clock) { now = $0 }
    }
  }

  @ViewBuilder
  private func rawSection(_ entries: [TimelineEntry]) -> some View {
    Section {
      if entries.isEmpty {
        Text(timeline.filter == .events
          ? "No events yet. A new session emits session.start."
          : "Nothing yet. Load stories or use Settings → Custom Span / Log or Load Test.")
          .font(.system(.caption, design: .monospaced))
          .foregroundColor(.secondary)
      }
      let rows = TreeRow<RawTimelineNode>.flatten(
        RawTimelineNode.forest(entries, burstIdentities: burstIdentities),
        children: \.children,
        isExpanded: { node in
          if case .burst = node.content { return toggledIds.contains(node.id) }
          return !toggledIds.contains(node.id)
        }
      )
      ForEach(rows) { row in
        rawRow(row)
          .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
          .listRowSeparator(row.endsTree ? .automatic : .hidden)
      }
    }
  }

  @ViewBuilder
  private func rawRow(_ row: TreeRow<RawTimelineNode>) -> some View {
    switch row.node.content {
    case let .entry(entry):
      NavigationLink(value: TelemetryTimeline.Route.entry(entry.id)) {
        TreeRowLayout(row: row) {
          TimelineRow(entry: entry, disclosure: disclosure(row))
        }
      }
    case let .burst(entries):
      Button {
        toggle(row.id)
      } label: {
        TreeRowLayout(row: row) {
          BurstRow(entries: entries, isExpanded: row.isExpanded)
        }
      }
      .buttonStyle(.plain)
    }
  }

  @ViewBuilder
  private func aggregatedSections(_ snapshot: TelemetryTimeline.Snapshot, at time: Date) -> some View {
    Section("Throughput") {
      if let total = snapshot.total {
        ThroughputRow(total: total, now: time)
      } else {
        Text("Nothing yet. Settings → Load Test sends logs and spans in bulk.")
          .font(.system(.caption, design: .monospaced))
          .foregroundColor(.secondary)
      }
    }

    Section {
      let rows = TreeRow<AggregateNode>.flatten(
        AggregateNode.forest(snapshot.aggregates.values.filter { timeline.filter.includes($0.kind) }),
        children: \.children,
        isExpanded: { !toggledIds.contains($0.id) }
      )
      ForEach(rows) { row in
        NavigationLink(value: TelemetryTimeline.Route.aggregate(row.id)) {
          TreeRowLayout(row: row) {
            AggregateRow(aggregate: row.node.aggregate, now: time, disclosure: disclosure(row))
          }
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowSeparator(row.endsTree ? .automatic : .hidden)
      }
    } header: {
      Text("By kind, nested under parent span")
    } footer: {
      Text("Counts every record since the last clear, including those dropped from the \(TelemetryTimeline.capacity)-record window. p50 and p95 cover each kind's latest \(TimelineAggregate.durationSampleSize) durations. Numbers and ids in names are masked, so similar records count together. Spans count under the name they started with; Raw shows later renames. Past \(TelemetryTimeline.inFlightTrackingCapacity) spans in flight, the oldest stop being tracked and their ends count nowhere.")
        .font(.system(.caption2, design: .monospaced))
    }
  }

  private func disclosure<Node>(_ row: TreeRow<Node>) -> Disclosure? {
    guard row.childCount > 0 else { return nil }
    return Disclosure(count: row.childCount, isExpanded: row.isExpanded) { toggle(row.id) }
  }

  private func toggle(_ id: String) {
    if toggledIds.remove(id) == nil { toggledIds.insert(id) }
  }

  private func summary(_ snapshot: TelemetryTimeline.Snapshot, at time: Date) -> String {
    let entries = snapshot.entries
    var parts = [
      "\(entries.filter { $0.kind == .span }.count) spans",
      "\(entries.filter { $0.kind == .log }.count) logs",
      "\(entries.filter { $0.kind == .event }.count) events",
      "\(timeline.inFlightCount) in flight"
    ]
    if let rate = snapshot.total?.rate(now: time), rate > 0 {
      parts.append("\(TimelineStyle.rate(rate)) now")
    }
    if snapshot.droppedCount > 0 {
      parts.append("\(snapshot.droppedCount.formatted()) oldest dropped")
    }
    if snapshot.untrackedSpanCount > 0 {
      parts.append("\(snapshot.untrackedSpanCount.formatted()) in flight untracked")
    }
    var text = parts.joined(separator: " · ")
    if let takenAt = snapshot.takenAt {
      text = "Paused at \(TimelineStyle.clock.string(from: takenAt)), \(timeline.countSincePause.formatted()) new since. " + text
    }
    return text + ". Shows what the SDK handed to its exporters, not what reached a collector."
  }
}

/// The child count beside a row with children; tap it to show or hide them.
private struct Disclosure: View {
  let count: Int
  let isExpanded: Bool
  let toggle: () -> Void

  var body: some View {
    Button(action: toggle) {
      HStack(spacing: 2) {
        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
        Text("\(count)")
      }
      .font(TimelineStyle.badgeFont)
      .modifier(CapsuleStyle(foreground: .accentColor, background: Color.accentColor.opacity(0.12)))
    }
    .buttonStyle(.borderless)
  }
}

/// Top-level records of one kind that arrived together, newest first.
private struct BurstRow: View {
  let entries: [TimelineEntry]
  let isExpanded: Bool

  var body: some View {
    let newest = entries[0]
    let oldest = entries[entries.count - 1]
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: "square.stack.3d.up.fill")
        .foregroundColor(TimelineStyle.color(for: newest.kind))
        .frame(width: 18)
      VStack(alignment: .leading, spacing: 2) {
        Text(newest.groupName)
          .font(.system(.caption, design: .monospaced, weight: .semibold))
          .lineLimit(2)
        Text("\(TimelineStyle.clock.string(from: oldest.timestamp))–\(TimelineStyle.clock.string(from: newest.timestamp)) · \(newest.scope)")
          .font(.system(.caption2, design: .monospaced))
          .foregroundColor(.secondary)
          .lineLimit(1)
        if !details.isEmpty {
          Text(details)
            .font(.system(.caption2, design: .monospaced))
            .foregroundColor(.secondary)
            .lineLimit(1)
        }
      }
      Spacer(minLength: 4)
      HStack(spacing: 2) {
        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
        Text("×\(entries.count)")
      }
      .font(TimelineStyle.badgeFont)
      .modifier(CapsuleStyle(background: entries.contains(where: \.isError) ? Color.red : TimelineStyle.color(for: newest.kind)))
    }
    .contentShape(Rectangle())
  }

  private var details: String {
    let errors = entries.filter(\.isError).count
    let inFlight = entries.filter(\.isInFlight).count
    let durations = entries.compactMap(\.duration)
    return [
      errors > 0 ? "\(errors) errors" : nil,
      inFlight > 0 ? "\(inFlight) in flight" : nil,
      durations.max().map { "avg \(TimelineStyle.duration(durations.reduce(0, +) / Double(durations.count))) · max \(TimelineStyle.duration($0))" }
    ].compactMap { $0 }.joined(separator: " · ")
  }
}

/// Totals and records per second over the last minute, across every kind.
private struct ThroughputRow: View {
  let total: TimelineAggregate
  let now: Date

  var body: some View {
    let counts = total.countsPerSecond(last: TimelineAggregate.windowSeconds, now: now)
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .top) {
        stat("records", total.count.formatted())
        stat("now", TimelineStyle.rate(total.rate(now: now)))
        stat("peak", "\((counts.max() ?? 0).formatted())/s")
        stat("errors", total.errorCount.formatted())
      }
      Sparkline(values: counts)
        .fill(Color.accentColor.opacity(0.7))
        .frame(height: 32)
      Text("Records per second, last \(TimelineAggregate.windowSeconds) s")
        .font(.system(.caption2, design: .monospaced))
        .foregroundColor(.secondary)
    }
    .padding(.vertical, 4)
  }

  private func stat(_ label: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 1) {
      Text(value)
        .font(.system(.callout, design: .monospaced, weight: .semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.7)
      Text(label)
        .font(.system(.caption2, design: .monospaced))
        .foregroundColor(.secondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// One kind of record: its count, rate, errors and durations, and a recent rate sparkline.
private struct AggregateRow: View {
  let aggregate: TimelineAggregate
  let now: Date
  var disclosure: Disclosure?

  private static let sparklineSeconds = 30

  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: TimelineStyle.icon(for: aggregate.kind))
        .foregroundColor(TimelineStyle.color(for: aggregate))
        .frame(width: 18)
      VStack(alignment: .leading, spacing: 3) {
        Text(aggregate.name)
          .font(.system(.caption, design: .monospaced, weight: .semibold))
          .lineLimit(2)
        Text(stats)
          .font(.system(.caption2, design: .monospaced))
          .foregroundColor(.secondary)
          .lineLimit(2)
        let recent = aggregate.countsPerSecond(last: Self.sparklineSeconds, now: now)
        if recent.contains(where: { $0 > 0 }) {
          Sparkline(values: recent)
            .fill(TimelineStyle.color(for: aggregate).opacity(0.6))
            .frame(height: 12)
        }
      }
      Spacer(minLength: 4)
      if let disclosure { disclosure }
      TimelineStyle.badge(aggregate.count.formatted(), color: TimelineStyle.color(for: aggregate))
    }
  }

  private var stats: String {
    var parts = [aggregate.scope, TimelineStyle.rate(aggregate.rate(now: now))]
    if aggregate.inFlightCount > 0 { parts.append("\(aggregate.inFlightCount) in flight") }
    if aggregate.errorCount > 0 { parts.append("\(aggregate.errorCount) errors") }
    if let p50 = aggregate.p50Duration, let p95 = aggregate.p95Duration {
      parts.append("p50 \(TimelineStyle.duration(p50)) · p95 \(TimelineStyle.duration(p95))")
    }
    return parts.joined(separator: " · ")
  }
}

/// One kind of record in full, with the records of that kind still in the timeline.
private struct AggregateDetailView: View {
  let aggregateId: String
  @ObservedObject var timeline = TelemetryTimeline.shared

  var body: some View {
    let snapshot = timeline.shown
    if let aggregate = snapshot.aggregates[aggregateId] {
      let members = snapshot.entries.filter { snapshot.aggregateIdByEntryId[$0.id] == aggregateId }
      List {
        Section("Summary") {
          TimelineStyle.field("name", aggregate.name)
          TimelineStyle.field("kind", aggregate.kind.rawValue)
          TimelineStyle.field("scope", aggregate.scope)
          if let parent = aggregate.parentId.flatMap({ snapshot.aggregates[$0] }) {
            TimelineStyle.field("inside", parent.name)
          }
          TimelineStyle.field("count", aggregate.count.formatted())
          TimelineStyle.field("errors", aggregate.errorCount.formatted())
          if aggregate.kind == .span {
            TimelineStyle.field("in flight", aggregate.inFlightCount.formatted())
          }
          TimelineStyle.field("first", TimelineStyle.clock.string(from: aggregate.firstSeen))
          TimelineStyle.field("last", TimelineStyle.clock.string(from: aggregate.lastSeen))
          if let average = aggregate.averageDuration {
            TimelineStyle.field("avg", TimelineStyle.duration(average))
          }
          if let p50 = aggregate.p50Duration {
            TimelineStyle.field("p50", TimelineStyle.duration(p50))
          }
          if let p95 = aggregate.p95Duration {
            TimelineStyle.field("p95", TimelineStyle.duration(p95))
          }
          if let max = aggregate.maxDuration {
            TimelineStyle.field("max", TimelineStyle.duration(max))
          }
        }

        Section("In the timeline (\(members.count))") {
          if members.isEmpty {
            Text("These records have all left the \(TelemetryTimeline.capacity)-record window.")
              .font(.system(.caption, design: .monospaced))
              .foregroundColor(.secondary)
          }
          ForEach(members) { entry in
            NavigationLink(value: TelemetryTimeline.Route.entry(entry.id)) {
              TimelineRow(entry: entry)
            }
          }
        }
      }
      .environment(\.defaultMinListRowHeight, 0)
      .navigationTitle(TimelineStyle.title(for: aggregate.kind, plural: true))
      .navigationBarTitleDisplayMode(.inline)
    } else {
      Text("This kind of record was cleared.")
        .font(.system(.caption, design: .monospaced))
        .foregroundColor(.secondary)
    }
  }
}

private struct TimelineRow: View {
  let entry: TimelineEntry
  var disclosure: Disclosure?

  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: TimelineStyle.icon(for: entry.kind))
        .foregroundColor(TimelineStyle.color(for: entry))
        .frame(width: 18)
      VStack(alignment: .leading, spacing: 2) {
        Text(entry.name)
          .font(.system(.caption, design: .monospaced, weight: .semibold))
          .lineLimit(2)
        Text("\(TimelineStyle.clock.string(from: entry.timestamp)) · \(entry.scope)")
          .font(.system(.caption2, design: .monospaced))
          .foregroundColor(.secondary)
          .lineLimit(1)
        if let summary = entry.summary {
          Text(summary)
            .font(.system(.caption2, design: .monospaced))
            .foregroundColor(.secondary)
            .lineLimit(1)
        }
        if entry.kind == .event {
          ForEach(entry.attributes.filter { !TimelineStyle.sessionAttributeKeys.contains($0.key) }.prefix(3), id: \.self) { attribute in
            Text("\(attribute.key) = \(attribute.value)")
              .font(.system(.caption2, design: .monospaced))
              .foregroundColor(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
          }
        }
      }
      Spacer(minLength: 4)
      if let disclosure { disclosure }
      TimelineStyle.badge(TimelineStyle.badge(for: entry), color: TimelineStyle.color(for: entry))
    }
    .padding(.vertical, 2)
  }
}

private struct TimelineEntryDetailView: View {
  let entryId: String
  @ObservedObject var timeline = TelemetryTimeline.shared
  private static let rawJSONKey = "HackerNewsDemo.TelemetryDetail.rawJSON"

  @AppStorage(Self.rawJSONKey) private var showsRawJSON = false

  var body: some View {
    if let entry = timeline.shown.entries.first(where: { $0.id == entryId }) {
      List {
        Section {
          Toggle("Raw JSON", isOn: $showsRawJSON)
            .font(.system(.caption, design: .monospaced))
        }

        if showsRawJSON {
          Section("OTLP JSON") {
            Text(entry.rawJSON)
              .font(.system(.caption2, design: .monospaced))
              .textSelection(.enabled)
          }
        } else {
          Section("Summary") {
            TimelineStyle.field("name", entry.name)
            TimelineStyle.field("scope", entry.scope)
            TimelineStyle.field(entry.kind == .span ? "start" : "time", TimelineStyle.clock.string(from: entry.timestamp))
            if entry.kind == .span {
              TimelineStyle.field("duration", entry.duration.map(TimelineStyle.duration) ?? "in flight")
              TimelineStyle.field("kind", entry.spanKind?.rawValue ?? "-")
              TimelineStyle.field("status", entry.status.map(TimelineStyle.status) ?? "-")
            } else {
              TimelineStyle.field("severity", entry.severity?.description ?? "-")
              if let body = entry.body { TimelineStyle.field("body", body) }
            }
          }

          Section("Attributes (\(entry.attributes.count))") {
            if entry.attributes.isEmpty {
              Text("none").font(.system(.caption, design: .monospaced)).foregroundColor(.secondary)
            }
            ForEach(entry.attributes, id: \.self) { TimelineStyle.field($0.key, $0.value) }
          }

          if !entry.events.isEmpty {
            Section("Span events (\(entry.events.count))") {
              ForEach(entry.events) { event in
                VStack(alignment: .leading, spacing: 2) {
                  Text("\(TimelineStyle.clock.string(from: event.timestamp)) \(event.name)")
                    .font(.system(.caption, design: .monospaced, weight: .semibold))
                  ForEach(event.attributes, id: \.self) { attribute in
                    Text("\(attribute.key) = \(attribute.value)")
                      .font(.system(.caption2, design: .monospaced))
                      .foregroundColor(.secondary)
                  }
                }
              }
            }
          }

          if let traceId = entry.traceId {
            Section("Trace") {
              TraceWaterfall(
                entries: timeline.entries(inTrace: traceId),
                now: timeline.shown.takenAt ?? Date(),
                selectedId: entry.id
              ) { id in
                if id != entry.id { timeline.route.append(.entry(id)) }
              }
            }
          }

          Section("Context") {
            TimelineStyle.field("trace id", entry.traceId ?? "-")
            if let spanId = entry.spanId { TimelineStyle.field("span id", spanId) }
            TimelineStyle.field(entry.kind == .span ? "parent" : "span", entry.parentSpanId ?? "-")
          }
        }
      }
      .navigationTitle(TimelineStyle.title(for: entry.kind))
      .navigationBarTitleDisplayMode(.inline)
    } else {
      Text("This entry was cleared or dropped from the timeline.")
        .font(.system(.caption, design: .monospaced))
        .foregroundColor(.secondary)
    }
  }
}

/// The spans and logs of one trace on a shared time axis, indented by parent.
struct TraceWaterfall: View {
  let entries: [TimelineEntry]
  /// Where an in-flight span ends on the axis: the pause time on a paused tab, so the frozen
  /// trace does not grow.
  let now: Date
  let selectedId: String
  let onSelect: (String) -> Void

  static func end(of entry: TimelineEntry, now: Date) -> Date {
    entry.endTime ?? (entry.isInFlight ? now : entry.timestamp)
  }

  var body: some View {
    let start = entries.map(\.timestamp).min() ?? now
    let end = entries.map { Self.end(of: $0, now: now) }.max() ?? start
    let total = max(end.timeIntervalSince(start), 0.001)
    let depths = depthsBySpanId()

    VStack(alignment: .leading, spacing: 6) {
      Text("\(entries.count) items over \(TimelineStyle.duration(total))")
        .font(.system(.caption2, design: .monospaced))
        .foregroundColor(.secondary)
      ForEach(entries) { entry in
        let depth = entry.kind == .span
          ? depths[entry.spanId ?? ""] ?? 0
          : (depths[entry.parentSpanId ?? ""] ?? -1) + 1
        VStack(alignment: .leading, spacing: 1) {
          Text(entry.name)
            .font(.system(.caption2, design: .monospaced, weight: entry.id == selectedId ? .bold : .regular))
            .lineLimit(1)
            .padding(.leading, CGFloat(min(depth, TreeRow<RawTimelineNode>.maximumIndent)) * 8)
          GeometryReader { proxy in
            let offset = CGFloat(entry.timestamp.timeIntervalSince(start) / total) * proxy.size.width
            if entry.kind == .span {
              let length = Self.end(of: entry, now: now).timeIntervalSince(entry.timestamp)
              RoundedRectangle(cornerRadius: 2)
                .fill(TimelineStyle.color(for: entry).opacity(entry.id == selectedId ? 1 : 0.6))
                .frame(width: max(3, CGFloat(length / total) * proxy.size.width), height: 8)
                .offset(x: min(offset, proxy.size.width - 3))
            } else {
              Circle()
                .fill(TimelineStyle.color(for: entry))
                .frame(width: 8, height: 8)
                .offset(x: min(offset, proxy.size.width - 8))
            }
          }
          .frame(height: 8)
        }
        .contentShape(Rectangle())
        .onTapGesture { onSelect(entry.id) }
      }
    }
    .padding(.vertical, 4)
  }

  private func depthsBySpanId() -> [String: Int] {
    var spanIds: Set<String> = []
    var parents: [String: String] = [:]
    for entry in entries where entry.kind == .span {
      guard let spanId = entry.spanId else { continue }
      spanIds.insert(spanId)
      parents[spanId] = entry.parentSpanId
    }
    var depths: [String: Int] = [:]
    for spanId in spanIds {
      var depth = 0
      var current = parents[spanId]
      while let parent = current, spanIds.contains(parent), depth < spanIds.count {
        depth += 1
        current = parents[parent]
      }
      depths[spanId] = depth
    }
    return depths
  }
}
