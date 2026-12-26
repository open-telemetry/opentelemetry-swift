//
// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
//

import Foundation
import OpenTelemetryApi

public class AsynchronousMetricStorage: MetricStorage {
  public private(set) var registeredReader: RegisteredReader
  public private(set) var metricDescriptor: MetricDescriptor
  private var aggregationTemporality: AggregationTemporality
  private var aggregator: Aggregator
  private var attributeProcessor: AttributeProcessor
  private var handles: MetricStorageHandles
  private var lastPoints = [[String: AttributeValue]: PointData]()

  static func create(registeredReader: RegisteredReader, registeredView: RegisteredView, instrumentDescriptor: InstrumentDescriptor) -> AsynchronousMetricStorage {
    let view = registeredView.view
    let metricDescriptor = MetricDescriptor(view: view, instrument: instrumentDescriptor)

    let aggregator = view.aggregation.createAggregator(descriptor: instrumentDescriptor, exemplarFilter: AlwaysOffFilter())

    return AsynchronousMetricStorage(registeredReader: registeredReader, metricDescriptor: metricDescriptor, aggregator: aggregator, attributeProcessor: registeredView.attributeProcessor)
  }

  init(registeredReader: RegisteredReader,
       metricDescriptor: MetricDescriptor,
       aggregator: Aggregator,
       attributeProcessor: AttributeProcessor) {
    self.registeredReader = registeredReader
    self.metricDescriptor = metricDescriptor
    aggregationTemporality = registeredReader.reader.getAggregationTemporality(for: metricDescriptor.instrument.type)
    self.aggregator = aggregator
    self.attributeProcessor = attributeProcessor
    handles = MetricStorageHandles(
      limit: MetricStorageConstants.cardinalityLimit(for: metricDescriptor, reader: registeredReader.reader),
      includesOverflowInLimit: true,
      overflow: aggregator.createHandle()
    )
  }

  func record(measurement: Measurement) {
    let attributes = attributeProcessor.process(incoming: measurement.attributes)
    switch metricDescriptor.instrument.valueType {
    case .long:
      if let value = measurement.hasLongValue ? measurement.longValue : Int(exactly: measurement.doubleValue) {
        handles.handle(for: attributes, createHandle: aggregator.createHandle).recordLong(value: value)
      }
    case .double:
      let value = measurement.hasDoubleValue ? measurement.doubleValue : Double(measurement.longValue)
      handles.handle(for: attributes, createHandle: aggregator.createHandle).recordDouble(value: value)
    }
  }

  public func collect(resource: Resource, scope: InstrumentationScopeInfo, startEpochNanos: UInt64, epochNanos: UInt64) -> MetricData {
    let start = aggregationTemporality == .delta ? registeredReader.lastCollectedEpochNanos : startEpochNanos
    var points = [[String: AttributeValue]: PointData]()
    points.reserveCapacity(handles.ordinary.count)
    for (attributes, handle) in handles.ordinary {
      points[attributes] = handle.aggregateThenMaybeReset(
        startEpochNano: start, endEpochNano: epochNanos, attributes: attributes, reset: true
      )
    }
    if handles.hasOverflow {
      let attributes = MetricStorageConstants.overflowAttributes
      points[attributes] = handles.overflow.aggregateThenMaybeReset(
        startEpochNano: start, endEpochNano: epochNanos, attributes: attributes, reset: true
      )
    }
    handles.reset()

    let result: [PointData]
    if aggregationTemporality == .delta {
      result = points.map { attributes, point in
        guard let previous = lastPoints[attributes] else {
          return point
        }
        return (try? aggregator.diff(previousCumulative: previous, currentCumulative: point)) ?? point
      }
      lastPoints = points
    } else {
      result = Array(points.values)
    }
    if result.isEmpty {
      return .empty
    }
    return aggregator.toMetricData(resource: resource, scope: scope, descriptor: metricDescriptor, points: result, temporality: aggregationTemporality)
  }

  public func isEmpty() -> Bool {
    type(of: aggregator) == DropAggregator.self
  }
}
