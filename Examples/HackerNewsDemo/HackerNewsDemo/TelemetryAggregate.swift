/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation

/// Running statistics for one kind of record at one place in the hierarchy, since the last clear.
///
/// Unlike the timeline's 500-record window, these count every record, so a load test's totals,
/// rates and durations stay right after its records scroll out of the window.
struct TimelineAggregate: Identifiable {
  /// The group keys from the root kind down to this one.
  let id: String
  /// The aggregate of the span these records were children of, if any.
  let parentId: String?
  let kind: TimelineEntry.Kind
  let name: String
  let scope: String

  private(set) var count = 0
  private(set) var errorCount = 0
  /// Spans that started and have not ended.
  private(set) var inFlightCount = 0
  private(set) var firstSeen: Date
  private(set) var lastSeen: Date
  private(set) var maxDuration: TimeInterval?

  private var durationTotal: TimeInterval = 0
  private var durationCount = 0
  /// The latest durations, enough for stable percentiles at any record rate.
  private var recentDurations: [TimeInterval] = []
  private var nextDurationSlot = 0
  private var countsBySecond = [Int](repeating: 0, count: TimelineAggregate.windowSeconds)
  private var newestSecond: Int

  static let windowSeconds = 60
  /// How many of the latest durations the percentiles cover.
  static let durationSampleSize = 256
  /// The whole seconds that `rate(now:)` averages over.
  private static let rateSeconds = 5

  init(id: String, parentId: String?, kind: TimelineEntry.Kind, name: String, scope: String, at time: Date) {
    self.id = id
    self.parentId = parentId
    self.kind = kind
    self.name = name
    self.scope = scope
    firstSeen = time
    lastSeen = time
    newestSecond = Self.second(time)
  }

  init(id: String, parentId: String?, entry: TimelineEntry) {
    self.init(id: id, parentId: parentId, kind: entry.kind, name: entry.groupName, scope: entry.scope, at: entry.timestamp)
  }

  var averageDuration: TimeInterval? { durationCount == 0 ? nil : durationTotal / Double(durationCount) }

  mutating func spanStarted() {
    inFlightCount += 1
  }

  /// A span that started here and is no longer tracked, so its end will not count.
  mutating func spanUntracked() {
    inFlightCount = max(0, inFlightCount - 1)
  }

  mutating func add(_ entry: TimelineEntry, endsFlight: Bool) {
    let time = entry.endTime ?? entry.timestamp
    count += 1
    if entry.isError { errorCount += 1 }
    if endsFlight { inFlightCount = max(0, inFlightCount - 1) }
    firstSeen = min(firstSeen, entry.timestamp)
    lastSeen = max(lastSeen, time)

    if let duration = entry.duration {
      durationTotal += duration
      durationCount += 1
      maxDuration = max(maxDuration ?? 0, duration)
      if recentDurations.count < Self.durationSampleSize {
        recentDurations.append(duration)
      } else {
        recentDurations[nextDurationSlot] = duration
        nextDurationSlot = (nextDurationSlot + 1) % Self.durationSampleSize
      }
    }

    let second = Self.second(time)
    if second > newestSecond {
      for cleared in (newestSecond + 1) ... min(second, newestSecond + Self.windowSeconds) {
        countsBySecond[cleared % Self.windowSeconds] = 0
      }
      newestSecond = second
    }
    if newestSecond - second < Self.windowSeconds {
      countsBySecond[second % Self.windowSeconds] += 1
    }
  }

  var p50Duration: TimeInterval? { durationPercentile(0.5) }
  var p95Duration: TimeInterval? { durationPercentile(0.95) }

  /// The duration below which `fraction` of the latest durations fall.
  private func durationPercentile(_ fraction: Double) -> TimeInterval? {
    guard !recentDurations.isEmpty else { return nil }
    let sorted = recentDurations.sorted()
    return sorted[Int((Double(sorted.count - 1) * fraction).rounded())]
  }

  /// Records in each of the `seconds` whole seconds up to and including the one holding `now`,
  /// oldest first.
  func countsPerSecond(last seconds: Int, now: Date) -> [Int] {
    let current = Self.second(now)
    return ((current - seconds + 1) ... current).map { second in
      guard second <= newestSecond, newestSecond - second < Self.windowSeconds else { return 0 }
      return countsBySecond[second % Self.windowSeconds]
    }
  }

  /// Records per second over the whole seconds before the one holding `now`, which is still
  /// filling.
  func rate(now: Date) -> Double {
    let counts = countsPerSecond(last: Self.rateSeconds + 1, now: now).dropLast()
    return Double(counts.reduce(0, +)) / Double(Self.rateSeconds)
  }

  private static func second(_ date: Date) -> Int {
    Int(date.timeIntervalSince1970.rounded(.down))
  }
}
