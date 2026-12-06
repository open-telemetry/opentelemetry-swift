/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

@testable import HackerNewsDemo
import OpenTelemetryApi
import OpenTelemetrySdk
import XCTest

private let origin = Date(timeIntervalSince1970: 1_800_000_000)
private let tracer = TracerProviderSdk().get(instrumentationName: "test")

private func span(_ name: String, parent: Span? = nil, start: TimeInterval, end: TimeInterval? = nil) -> Span {
  let builder = tracer.spanBuilder(spanName: name).setStartTime(time: origin.addingTimeInterval(start))
  if let parent { builder.setParent(parent) } else { builder.setNoParent() }
  let span = builder.startSpan()
  if let end { span.end(time: origin.addingTimeInterval(end)) }
  return span
}

private func data(_ span: Span) -> SpanData {
  (span as! ReadableSpan).toSpanData()
}

private func entry(_ span: Span) -> TimelineEntry {
  TimelineEntry(span: data(span))
}

private func eventRecord(_ name: String, at time: TimeInterval) -> ReadableLogRecord {
  ReadableLogRecord(
    resource: Resource(),
    instrumentationScopeInfo: InstrumentationScopeInfo(name: "test"),
    timestamp: origin.addingTimeInterval(time),
    attributes: [:],
    eventName: name
  )
}

private func event(_ name: String, at time: TimeInterval) -> TimelineEntry {
  TimelineEntry(log: eventRecord(name, at: time))
}

private func nodeCount(_ nodes: [RawTimelineNode]) -> Int {
  nodes.reduce(0) { $0 + 1 + nodeCount($1.children) }
}

final class TimelineFilterTests: XCTestCase {
  func testRevealingKeepsAFilterThatShowsTheEntry() {
    XCTAssertEqual(TelemetryTimeline.Filter.spans.revealing(entry(span("a", start: 0, end: 1))), .spans)
  }

  func testRevealingSwitchesToAllWhenTheFilterHidesTheEntry() {
    XCTAssertEqual(TelemetryTimeline.Filter.logs.revealing(entry(span("a", start: 0, end: 1))), .all)
  }

  func testRevealingOpensEventsOnAnEvent() {
    XCTAssertEqual(TelemetryTimeline.Filter.all.revealing(event("e", at: 0)), .events)
  }
}

final class RawTimelineForestTests: XCTestCase {
  func testEveryRecordOfADeepChainIsInTheTree() {
    var chain = [span("s0", start: 0, end: 100)]
    for depth in 1 ..< 34 {
      chain.append(span("s\(depth)", parent: chain[depth - 1], start: Double(depth), end: 100))
    }

    let forest = RawTimelineNode.forest(chain.map(entry))

    XCTAssertEqual(forest.count, 1)
    XCTAssertEqual(nodeCount(forest), 34)
  }

  func testDeepRowsStayWithinTheMaximumIndent() {
    var chain = [span("s0", start: 0, end: 100)]
    for depth in 1 ..< 34 {
      chain.append(span("s\(depth)", parent: chain[depth - 1], start: Double(depth), end: 100))
    }

    let rows = TreeRow.flatten(RawTimelineNode.forest(chain.map(entry)), children: \.children) { _ in true }

    XCTAssertEqual(rows.count, 34)
    XCTAssertEqual(rows.map(\.indent).max(), TreeRow<RawTimelineNode>.maximumIndent)
    XCTAssertEqual(rows.last?.depth, 33)
    XCTAssertEqual(rows.last?.guideColumns.count, TreeRow<RawTimelineNode>.maximumIndent - 1)
  }

  func testABurstTakesOnlyConsecutiveRecordsOfOneKind() {
    let newestA = entry(span("A", start: 1.0, end: 1.0))
    let b = entry(span("B", start: 0.9, end: 0.9))
    let olderA = entry(span("A", start: 0.8, end: 0.8))
    let oldestA = entry(span("A", start: 0.7, end: 0.7))

    let forest = RawTimelineNode.forest([oldestA, olderA, b, newestA])

    XCTAssertEqual(forest.map(\.id), [newestA.id, b.id, olderA.id, oldestA.id])
  }

  func testConsecutiveRecordsOfOneKindCollapseIntoOneBurst() {
    let a = (0 ..< 3).map { entry(span("A", start: 1 + Double($0) * 0.1, end: 1 + Double($0) * 0.1)) }
    let b = entry(span("B", start: 0.5, end: 0.5))

    let forest = RawTimelineNode.forest(a + [b])

    XCTAssertEqual(forest.count, 2)
    guard case let .burst(records) = forest[0].content else { return XCTFail("expected a burst first") }
    XCTAssertEqual(records.count, 3)
    XCTAssertEqual(forest[1].id, b.id)
  }

  func testABurstKeepsItsIdAsRecordsJoinAndLeaveTheWindow() {
    let identities = RawTimelineNode.BurstIdentities()
    let records = (0 ..< 6).map { entry(span("A", start: Double($0) * 0.1, end: Double($0) * 0.1)) }

    let started = RawTimelineNode.forest(Array(records[0 ..< 3]), burstIdentities: identities)
    let grown = RawTimelineNode.forest(Array(records[0 ..< 6]), burstIdentities: identities)
    let rolled = RawTimelineNode.forest(Array(records[3 ..< 6]), burstIdentities: identities)

    XCTAssertEqual(started.count, 1)
    XCTAssertEqual(grown.map(\.id), started.map(\.id))
    XCTAssertEqual(rolled.map(\.id), started.map(\.id))
  }
}

final class TraceWaterfallTests: XCTestCase {
  func testAnInFlightSpanEndsAtTheGivenTime() {
    let pausedAt = origin.addingTimeInterval(5)

    XCTAssertEqual(TraceWaterfall.end(of: entry(span("open", start: 0)), now: pausedAt), pausedAt)
  }
}

@MainActor
final class TelemetryTimelineTests: XCTestCase {
  func testRefreshLeavesTheScheduledFlushInCharge() async {
    let timeline = TelemetryTimeline(flushInterval: 3600)
    let a = span("a", start: 0)
    timeline.enqueue(span: data(a), change: .started)
    a.end(time: origin.addingTimeInterval(1))
    timeline.enqueue(span: data(a), change: .ended)

    await timeline.refresh()

    XCTAssertEqual(timeline.entries.count, 1)
    XCTAssertTrue(timeline.hasScheduledFlush)
  }

  func testAggregatesTrackAtMostTheirCapacityOfKinds() async {
    let timeline = TelemetryTimeline(flushInterval: 3600)
    let letters = Array("abcdefghijklmnopqrstuvwxyz")
    let kinds = TelemetryTimeline.aggregateCapacity + 100
    for index in 0 ..< kinds {
      let name = "kind " + String([letters[index / 676 % 26], letters[index / 26 % 26], letters[index % 26]])
      if index.isMultiple(of: 2) {
        let kind = span(name, start: Double(index))
        timeline.enqueue(span: data(kind), change: .started)
        kind.end(time: origin.addingTimeInterval(Double(index)))
        timeline.enqueue(span: data(kind), change: .ended)
      } else {
        timeline.enqueue(log: eventRecord(name, at: Double(index)))
      }
    }

    await timeline.refresh()

    let spanOverflow = timeline.aggregates[TelemetryTimeline.overflowAggregateId(for: .span)]
    let eventOverflow = timeline.aggregates[TelemetryTimeline.overflowAggregateId(for: .event)]
    XCTAssertEqual(timeline.aggregates.count, TelemetryTimeline.aggregateCapacity + 2)
    XCTAssertEqual(spanOverflow?.kind, .span)
    XCTAssertEqual(spanOverflow?.count, 50)
    XCTAssertEqual(eventOverflow?.kind, .event)
    XCTAssertEqual(eventOverflow?.count, 50)
    XCTAssertEqual(timeline.total?.count, kinds)
  }

  func testASpanStartedBeforeAClearEndsNoFlightCountedAfterIt() async {
    let timeline = TelemetryTimeline(flushInterval: 3600)
    let before = span("work", start: 0)
    timeline.enqueue(span: data(before), change: .started)
    await timeline.refresh()
    timeline.clear()
    let after = span("work", start: 1)
    timeline.enqueue(span: data(after), change: .started)
    before.end(time: origin.addingTimeInterval(2))
    timeline.enqueue(span: data(before), change: .ended)

    await timeline.refresh()

    let work = timeline.aggregates.values.first { $0.name == "work" }
    XCTAssertEqual(work?.inFlightCount, 1)
    XCTAssertEqual(work?.count, 0)
  }

  func testSpansThatNeverEndKeepTheBookkeepingBounded() async {
    let timeline = TelemetryTimeline(flushInterval: 3600)
    let started = 2 * TelemetryTimeline.inFlightTrackingCapacity + 100
    let spans = (0 ..< started).map { span("open", start: Double($0) * 0.001) }
    for open in spans { timeline.enqueue(span: data(open), change: .started) }
    await timeline.refresh()

    let open = timeline.aggregates.values.first { $0.name == "open" }
    XCTAssertEqual(open?.inFlightCount, TelemetryTimeline.inFlightTrackingCapacity)
    XCTAssertEqual(timeline.trackedInFlightSpanCount, TelemetryTimeline.inFlightTrackingCapacity)
    XCTAssertEqual(timeline.untrackedSpanCount, started - TelemetryTimeline.inFlightTrackingCapacity)
  }

  func testTheEndOfAnUntrackedSpanCountsNowhere() async {
    let timeline = TelemetryTimeline(flushInterval: 3600)
    let started = 2 * TelemetryTimeline.inFlightTrackingCapacity + 101
    let spans = (0 ..< started).map { span("open", start: Double($0) * 0.001) }
    for open in spans { timeline.enqueue(span: data(open), change: .started) }
    spans[0].end(time: origin.addingTimeInterval(10))
    timeline.enqueue(span: data(spans[0]), change: .ended)

    await timeline.refresh()

    let open = timeline.aggregates.values.first { $0.name == "open" }
    XCTAssertEqual(open?.count, 0)
    XCTAssertEqual(open?.inFlightCount, TelemetryTimeline.inFlightTrackingCapacity)
    XCTAssertNil(timeline.total)
    XCTAssertFalse(timeline.entries.contains { $0.id == entry(spans[0]).id })
  }

  func testATrackedSpanThatLeftTheWindowEndsOutsideIt() async {
    let timeline = TelemetryTimeline(flushInterval: 3600)
    let started = TelemetryTimeline.inFlightTrackingCapacity + TelemetryTimeline.capacity + 1
    let spans = (0 ..< started).map { span("open", start: Double($0) * 0.001) }
    for open in spans { timeline.enqueue(span: data(open), change: .started) }
    await timeline.refresh()
    let newest = timeline.entries.first?.id

    let leftWindow = spans[TelemetryTimeline.inFlightTrackingCapacity]
    leftWindow.end(time: origin.addingTimeInterval(10))
    timeline.enqueue(span: data(leftWindow), change: .ended)
    await timeline.refresh()

    XCTAssertFalse(timeline.entries.contains { $0.id == entry(leftWindow).id })
    XCTAssertEqual(timeline.entries.count, TelemetryTimeline.capacity)
    XCTAssertEqual(timeline.entries.first?.id, newest)
    XCTAssertEqual(timeline.aggregates.values.first { $0.name == "open" }?.count, 1)
  }

  func testIdenticalSpanEventsKeepDistinctIds() {
    let retried = span("fetch", start: 0)
    retried.addEvent(name: "retry", timestamp: origin.addingTimeInterval(0.5))
    retried.addEvent(name: "retry", timestamp: origin.addingTimeInterval(0.5))
    retried.end(time: origin.addingTimeInterval(1))

    let events = entry(retried).events

    XCTAssertEqual(events.count, 2)
    XCTAssertEqual(Set(events.map(\.id)).count, 2)
  }

  func testOpeningTheTimelineReturnsToTheListOnTheLatestRecord() async {
    let timeline = TelemetryTimeline(flushInterval: 3600)
    timeline.enqueue(log: eventRecord("session.start", at: 0))
    await timeline.refresh()
    timeline.filter = .spans
    timeline.route = [.aggregate("span  work"), .entry("span-gone")]

    timeline.openTimeline()

    XCTAssertEqual(timeline.route, [])
    XCTAssertEqual(timeline.filter, .events)
  }

  func testClearReturnsToTheList() {
    let timeline = TelemetryTimeline(flushInterval: 3600)
    timeline.route = [.entry("span-gone")]

    timeline.clear()

    XCTAssertEqual(timeline.route, [])
  }

  func testASpanRenamedInFlightCountsUnderTheNameItStartedWith() async {
    let timeline = TelemetryTimeline(flushInterval: 3600)
    let renamed = span("draft", start: 0)
    timeline.enqueue(span: data(renamed), change: .started)
    renamed.name = "final"
    renamed.end(time: origin.addingTimeInterval(2))
    timeline.enqueue(span: data(renamed), change: .ended)

    await timeline.refresh()

    let draft = timeline.aggregates.values.first { $0.name == "draft" }
    XCTAssertEqual(draft?.count, 1)
    XCTAssertEqual(draft?.inFlightCount, 0)
    XCTAssertEqual(draft?.averageDuration, 2)
    XCTAssertNil(timeline.aggregates.values.first { $0.name == "final" })
    XCTAssertEqual(timeline.entries.map(\.name), ["final"])
  }

  func testAChildAfterItsParentEndedCountsUnderTheParent() async {
    let timeline = TelemetryTimeline(flushInterval: 3600)
    let parent = span("parent", start: 0)
    timeline.enqueue(span: data(parent), change: .started)
    parent.end(time: origin.addingTimeInterval(1))
    timeline.enqueue(span: data(parent), change: .ended)
    let child = span("child", parent: parent, start: 2)
    timeline.enqueue(span: data(child), change: .started)
    child.end(time: origin.addingTimeInterval(3))
    timeline.enqueue(span: data(child), change: .ended)

    await timeline.refresh()

    let parentAggregate = timeline.aggregates.values.first { $0.name == "parent" }
    let childAggregate = timeline.aggregates.values.first { $0.name == "child" }
    XCTAssertNotNil(parentAggregate)
    XCTAssertEqual(childAggregate?.parentId, parentAggregate?.id)
  }
}
