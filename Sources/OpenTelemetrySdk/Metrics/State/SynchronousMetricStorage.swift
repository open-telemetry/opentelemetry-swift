//
// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
//

import Foundation
import OpenTelemetryApi

typealias SynchronousMetricStorageProtocol = MetricStorage & WritableMetricStorage

public class SynchronousMetricStorage: SynchronousMetricStorageProtocol {
  let registeredReader: RegisteredReader
  public private(set) var metricDescriptor: MetricDescriptor
  let aggregatorTemporality: AggregationTemporality
  let aggregator: Aggregator
  let attributeProcessor: AttributeProcessor
  private var handles: MetricStorageHandles
  var aggregatorHandlePool = [AggregatorHandle]()
  private let aggregatorHandlesQueue = DispatchQueue(label: "org.opentelemetry.SynchronousMetricStorage.aggregatorHandlesQueue")

  static func empty() -> SynchronousMetricStorageProtocol {
    return EmptyMetricStorage.instance
  }

  static func create(registeredReader: RegisteredReader,
                     registeredView: RegisteredView,
                     descriptor: InstrumentDescriptor,
                     exemplarFilter: ExemplarFilter) -> SynchronousMetricStorageProtocol {
    let metricDescriptor = MetricDescriptor(view: registeredView.view, instrument: descriptor)
    let aggregator = registeredView.view.aggregation.createAggregator(descriptor: descriptor, exemplarFilter: exemplarFilter)
    if type(of: aggregator) == DropAggregator.self {
      return empty()
    }

    return SynchronousMetricStorage(registeredReader: registeredReader, metricDescriptor: metricDescriptor, aggregator: aggregator, attributeProcessor: registeredView.attributeProcessor)
  }

  init(
    registeredReader: RegisteredReader,
    metricDescriptor: MetricDescriptor,
    aggregator: Aggregator,
    attributeProcessor: AttributeProcessor
  ) {
    self.registeredReader = registeredReader
    self.metricDescriptor = metricDescriptor
    aggregatorTemporality = registeredReader.reader.getAggregationTemporality(for: metricDescriptor.instrument.type)
    self.aggregator = aggregator
    self.attributeProcessor = attributeProcessor
    handles = MetricStorageHandles(
      limit: MetricStorageConstants.cardinalityLimit(for: metricDescriptor, reader: registeredReader.reader),
      includesOverflowInLimit: aggregatorTemporality == .delta,
      overflow: aggregator.createHandle()
    )
  }

  public func collect(resource: Resource, scope: InstrumentationScopeInfo, startEpochNanos: UInt64, epochNanos: UInt64) -> MetricData {
    let reset = aggregatorTemporality == .delta
    let start = reset ? registeredReader.lastCollectedEpochNanos : startEpochNanos

    var points = [PointData]()

    aggregatorHandlesQueue.sync {
      handles.ordinary.forEach { key, value in
        let point = value.aggregateThenMaybeReset(startEpochNano: start, endEpochNano: epochNanos, attributes: key, reset: reset)
        points.append(point)
      }
      if handles.hasOverflow {
        points.append(handles.overflow.aggregateThenMaybeReset(
          startEpochNano: start, endEpochNano: epochNanos,
          attributes: MetricStorageConstants.overflowAttributes, reset: reset
        ))
      }
      if reset {
        aggregatorHandlePool.append(contentsOf: handles.ordinary.values.filter { $0 !== handles.overflow })
        handles.reset()
      }
    }

    if points.isEmpty {
      return MetricData.empty
    }
    return aggregator.toMetricData(resource: resource, scope: scope, descriptor: metricDescriptor, points: points, temporality: aggregatorTemporality)
  }

  public func isEmpty() -> Bool {
    false
  }

  public func recordLong(value: Int, attributes: [String: OpenTelemetryApi.AttributeValue]) {
    aggregatorHandlesQueue.sync {
      let processedAttributes = attributeProcessor.process(incoming: attributes)
      let handle = handles.handle(for: processedAttributes) {
        aggregatorHandlePool.popLast() ?? aggregator.createHandle()
      }
      handle.recordLong(value: value, attributes: attributes)
    }
  }

  public func recordDouble(value: Double, attributes: [String: OpenTelemetryApi.AttributeValue]) {
    aggregatorHandlesQueue.sync {
      let processedAttributes = attributeProcessor.process(incoming: attributes)
      let handle = handles.handle(for: processedAttributes) {
        aggregatorHandlePool.popLast() ?? aggregator.createHandle()
      }
      handle.recordDouble(value: value, attributes: attributes)
    }
  }
}
