/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import SwiftUI

/// A record in the raw view: one span or log record with its children, or a burst of records of
/// the same kind that arrived together, such as a load test's 500 generated spans.
struct RawTimelineNode: Identifiable {
  enum Content {
    case entry(TimelineEntry)
    case burst([TimelineEntry])
  }

  let id: String
  let content: Content
  let children: [RawTimelineNode]

  /// Records whose successive timestamps are at most this far apart form one burst, however
  /// long the burst runs, so a load test spread over several seconds stays one row.
  private static let burstGap: TimeInterval = 1
  private static let burstMinimum = 3

  /// Burst ids carried from one forest to the next, so a burst keeps its row and its expansion
  /// while records join it and older ones leave the window.
  final class BurstIdentities {
    fileprivate var idByEntryId: [String: String] = [:]
  }

  /// Nests each record under the span it belongs to: a span under its parent span, a log record
  /// under the span that was active when it was emitted. Top-level records of one kind that
  /// arrive together collapse into a burst. Roots are newest first by timestamp, whatever order
  /// the records arrived in; children are in the order they started.
  static func forest(_ entries: [TimelineEntry], burstIdentities: BurstIdentities = BurstIdentities()) -> [RawTimelineNode] {
    let spanIds = Set(entries.compactMap(\.spanId))
    var childrenBySpanId: [String: [TimelineEntry]] = [:]
    var roots: [TimelineEntry] = []
    for entry in entries {
      if let parent = entry.parentSpanId, parent != entry.spanId, spanIds.contains(parent) {
        childrenBySpanId[parent, default: []].append(entry)
      } else {
        roots.append(entry)
      }
    }
    // Arrival order is not time order: a custom span can be backdated by its duration.
    roots.sort { $0.timestamp > $1.timestamp }

    // No chain of distinct spans is longer than the window, so this bound only stops a cycle.
    let maximumDepth = entries.count
    func node(_ entry: TimelineEntry, depth: Int) -> RawTimelineNode {
      let children = depth < maximumDepth ? entry.spanId.flatMap { childrenBySpanId[$0] } ?? [] : []
      return RawTimelineNode(
        id: entry.id,
        content: .entry(entry),
        children: children.sorted { $0.timestamp < $1.timestamp }.map { node($0, depth: depth + 1) }
      )
    }

    var burstByRootId: [String: Int] = [:]
    var bursts: [[TimelineEntry]] = []
    for root in roots {
      if let previous = bursts.last?.last,
         previous.groupKey == root.groupKey,
         previous.timestamp.timeIntervalSince(root.timestamp) <= burstGap {
        bursts[bursts.count - 1].append(root)
      } else {
        bursts.append([root])
      }
      burstByRootId[root.id] = bursts.count - 1
    }

    var forest: [RawTimelineNode] = []
    var emittedBursts: Set<Int> = []
    var claimedBurstIds: Set<String> = []
    var burstIdByEntryId: [String: String] = [:]
    for root in roots {
      guard let index = burstByRootId[root.id], bursts[index].count >= burstMinimum else {
        forest.append(node(root, depth: 0))
        continue
      }
      guard emittedBursts.insert(index).inserted else { continue }
      let members = bursts[index]
      let carried = members.lazy.compactMap { burstIdentities.idByEntryId[$0.id] }.first { !claimedBurstIds.contains($0) }
      let fresh = "burst \(members[members.count - 1].id)"
      let id = carried ?? (claimedBurstIds.contains(fresh) ? "\(fresh) \(index)" : fresh)
      claimedBurstIds.insert(id)
      for member in members { burstIdByEntryId[member.id] = id }
      forest.append(RawTimelineNode(
        id: id,
        content: .burst(members),
        children: members.map { node($0, depth: 0) }
      ))
    }
    burstIdentities.idByEntryId = burstIdByEntryId
    return forest
  }
}

/// A kind of record in the aggregated view, with the kinds that occurred inside it.
struct AggregateNode: Identifiable {
  let aggregate: TimelineAggregate
  let children: [AggregateNode]

  var id: String { aggregate.id }

  /// Nests each aggregate under its parent's; the busiest come first at every level.
  static func forest(_ aggregates: [TimelineAggregate]) -> [AggregateNode] {
    let ids = Set(aggregates.map(\.id))
    var childrenByParent: [String: [TimelineAggregate]] = [:]
    var roots: [TimelineAggregate] = []
    for aggregate in aggregates {
      if let parent = aggregate.parentId, ids.contains(parent) {
        childrenByParent[parent, default: []].append(aggregate)
      } else {
        roots.append(aggregate)
      }
    }

    func busiestFirst(_ lhs: TimelineAggregate, _ rhs: TimelineAggregate) -> Bool {
      lhs.count != rhs.count ? lhs.count > rhs.count : lhs.name < rhs.name
    }

    func node(_ aggregate: TimelineAggregate) -> AggregateNode {
      AggregateNode(aggregate: aggregate, children: (childrenByParent[aggregate.id] ?? []).sorted(by: busiestFirst).map(node))
    }

    return roots.sorted(by: busiestFirst).map(node)
  }
}

/// One visible row of a tree, with what it needs to draw its guide lines.
struct TreeRow<Node: Identifiable>: Identifiable where Node.ID == String {
  let node: Node
  let depth: Int
  /// For each ancestor column, whether a later sibling of that ancestor still follows below.
  let continuing: [Bool]
  let isLast: Bool
  let childCount: Int
  let isExpanded: Bool
  /// Whether the next row starts another top-level tree, so this row keeps its separator.
  var endsTree = true

  var id: String { node.id }

  /// The deepest a row is indented, so a long chain still fits a phone's width. Deeper rows sit
  /// at this indent, under the ancestor one column left, and show their real depth.
  static var maximumIndent: Int { 8 }

  var indent: Int { min(depth, Self.maximumIndent) }

  /// The ancestor columns drawn at this row's indent.
  var guideColumns: [Bool] { Array(continuing.prefix(max(indent - 1, 0))) }

  /// Whether the line into this row runs on to the rows below. At the maximum indent it also
  /// carries this row's children and any deeper ancestors' later siblings.
  var guideContinues: Bool {
    if depth < Self.maximumIndent { return !isLast }
    return !isLast || isExpanded || continuing.dropFirst(Self.maximumIndent - 1).contains(true)
  }

  /// Whether a stem drops to this row's children, which sit one column right.
  var hasChildStem: Bool { isExpanded && depth < Self.maximumIndent }

  static func flatten(
    _ roots: [Node], children: (Node) -> [Node], isExpanded: (Node) -> Bool
  ) -> [TreeRow] {
    var rows: [TreeRow] = []

    func visit(_ node: Node, depth: Int, continuing: [Bool], isLast: Bool) {
      let nodeChildren = children(node)
      let expanded = !nodeChildren.isEmpty && isExpanded(node)
      rows.append(TreeRow(
        node: node, depth: depth, continuing: continuing, isLast: isLast,
        childCount: nodeChildren.count, isExpanded: expanded
      ))
      guard expanded else { return }
      let childContinuing = depth == 0 ? [] : continuing + [!isLast]
      for (index, child) in nodeChildren.enumerated() {
        visit(child, depth: depth + 1, continuing: childContinuing, isLast: index == nodeChildren.count - 1)
      }
    }

    for root in roots {
      visit(root, depth: 0, continuing: [], isLast: true)
    }
    for index in rows.indices.dropLast() {
      rows[index].endsTree = rows[index + 1].depth == 0
    }
    return rows
  }
}

/// Lays out a tree row's content at its depth and draws the guide lines that join it to its
/// parent, its siblings and its children.
struct TreeRowLayout<Node: Identifiable, Content: View>: View where Node.ID == String {
  let row: TreeRow<Node>
  @ViewBuilder let content: () -> Content

  var body: some View {
    HStack(spacing: 4) {
      if row.depth > row.indent {
        Text("\(row.depth)")
          .font(.system(.caption2, design: .monospaced))
          .foregroundColor(.secondary)
      }
      content()
    }
    .padding(.vertical, 6)
    .padding(.leading, CGFloat(row.indent) * TreeGuides.indent)
    .background(alignment: .leading) {
      TreeGuides(depth: row.indent, continuing: row.guideColumns, isLast: !row.guideContinues, hasVisibleChildren: row.hasChildStem)
        .stroke(Color.secondary.opacity(0.45), lineWidth: 1)
    }
  }
}

/// The tree lines: a vertical rule for each ancestor with more siblings below, an elbow into
/// this row, and a stem down to this row's children.
struct TreeGuides: Shape {
  /// Matches the width of a row's leading icon, so each stem drops from the icon's center.
  static let indent: CGFloat = 18
  static let elbowY: CGFloat = 14
  /// The stem to the children starts below the row's icon, which is centered on `elbowY`.
  private static let iconHalfHeight: CGFloat = 9

  let depth: Int
  let continuing: [Bool]
  let isLast: Bool
  let hasVisibleChildren: Bool

  func path(in rect: CGRect) -> Path {
    var path = Path()
    func x(_ column: Int) -> CGFloat { rect.minX + (CGFloat(column) + 0.5) * Self.indent }
    func line(_ from: CGPoint, _ to: CGPoint) {
      path.move(to: from)
      path.addLine(to: to)
    }

    for (column, continues) in continuing.enumerated() where continues {
      line(CGPoint(x: x(column), y: rect.minY), CGPoint(x: x(column), y: rect.maxY))
    }
    if depth > 0 {
      let column = depth - 1
      line(CGPoint(x: x(column), y: rect.minY), CGPoint(x: x(column), y: isLast ? Self.elbowY : rect.maxY))
      line(CGPoint(x: x(column), y: Self.elbowY), CGPoint(x: x(column) + Self.indent / 2, y: Self.elbowY))
    }
    if hasVisibleChildren {
      line(CGPoint(x: x(depth), y: Self.elbowY + Self.iconHalfHeight), CGPoint(x: x(depth), y: rect.maxY))
    }
    return path
  }
}

/// Bars for counts per second, scaled to the largest.
struct Sparkline: Shape {
  let values: [Int]

  func path(in rect: CGRect) -> Path {
    var path = Path()
    guard let peak = values.max(), peak > 0 else { return path }
    let slot = rect.width / CGFloat(values.count)
    for (index, value) in values.enumerated() where value > 0 {
      let height = max(1, rect.height * CGFloat(value) / CGFloat(peak))
      path.addRect(CGRect(
        x: rect.minX + CGFloat(index) * slot, y: rect.maxY - height,
        width: max(1, slot - 1), height: height
      ))
    }
    return path
  }
}
