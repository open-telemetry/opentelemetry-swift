//
// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
//

import Foundation
import OpenTelemetryApi

public enum MetricStorageConstants {
  static let defaultCardinalityLimit = 2_000
  // The Metrics SDK specification defines the synthetic overflow series.
  static let overflowAttributes: [String: AttributeValue] = ["otel.metric.overflow": .bool(true)]

  static func cardinalityLimit(for descriptor: MetricDescriptor, reader: MetricReader) -> Int {
    if let limit = descriptor.view.aggregationCardinalityLimit {
      return limit
    }
    if let limit = reader.getDefaultAggregationCardinalityLimit(for: descriptor.instrument.type), limit > 0 {
      return limit
    }
    return defaultCardinalityLimit
  }
}

struct MetricStorageHandles {
  private let limit: Int
  private let includesOverflowInLimit: Bool
  let overflow: AggregatorHandle
  private(set) var ordinary: [[String: AttributeValue]: AggregatorHandle] = [:]
  private(set) var hasOverflow = false
  private var overflowCandidate: [String: AttributeValue]?

  init(limit: Int, includesOverflowInLimit: Bool, overflow: AggregatorHandle) {
    self.limit = limit
    self.includesOverflowInLimit = includesOverflowInLimit
    self.overflow = overflow
  }

  mutating func handle(for attributes: [String: AttributeValue], createHandle: () -> AggregatorHandle) -> AggregatorHandle {
    if let handle = ordinary[attributes] {
      return handle
    }
    let ordinaryLimit = includesOverflowInLimit && hasOverflow ? limit - 1 : limit
    if ordinary.count >= ordinaryLimit || attributes == MetricStorageConstants.overflowAttributes {
      if let overflowCandidate {
        ordinary.removeValue(forKey: overflowCandidate)
        self.overflowCandidate = nil
      }
      hasOverflow = true
      return overflow
    }

    let handle: AggregatorHandle
    if includesOverflowInLimit, !hasOverflow, ordinary.count == limit - 1 {
      // Use the final slot for an ordinary series until overflow actually occurs.
      overflowCandidate = attributes
      handle = overflow
    } else {
      handle = createHandle()
    }
    ordinary[attributes] = handle
    return handle
  }

  mutating func reset() {
    ordinary.removeAll(keepingCapacity: true)
    overflowCandidate = nil
    hasOverflow = false
  }
}

public protocol MetricStorage {
  var metricDescriptor: MetricDescriptor { get }
  mutating func collect(resource: Resource, scope: InstrumentationScopeInfo, startEpochNanos: UInt64, epochNanos: UInt64) -> MetricData
  func isEmpty() -> Bool
}

public protocol WritableMetricStorage {
  mutating func recordLong(value: Int, attributes: [String: AttributeValue])
  mutating func recordDouble(value: Double, attributes: [String: AttributeValue])
}
