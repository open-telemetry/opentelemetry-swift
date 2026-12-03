//
// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
//

import OpenTelemetryApi
import OpenTelemetrySdk
import XCTest

/// Imports OpenTelemetrySdk without @testable so this file only compiles
/// while the initializers a custom MetricProducer needs stay public.
final class MetricDataPublicInitTests: XCTestCase {
  private struct PrecomputedMetricProducer: MetricProducer {
    let metrics: [MetricData]

    func collectAllMetrics() -> [MetricData] {
      metrics
    }
  }

  private let resource = Resource(attributes: ["service.name": AttributeValue("test")])
  private let scope = InstrumentationScopeInfo(name: "precomputed")
  private let attributes: [String: AttributeValue] = ["key": AttributeValue("value")]
  private let startEpochNanos: UInt64 = 1_000_000_000
  private let endEpochNanos: UInt64 = 2_000_000_000

  func testProducerReturnsSumWithGivenTimeRange() throws {
    let point = DoublePointData(
      startEpochNanos: startEpochNanos,
      endEpochNanos: endEpochNanos,
      attributes: attributes,
      exemplars: [],
      value: 3.5
    )
    let metric = MetricData.createDoubleSum(
      resource: resource,
      instrumentationScopeInfo: scope,
      name: "sum",
      description: "description",
      unit: "1",
      isMonotonic: true,
      aggregationTemporality: .delta,
      points: [point]
    )

    let collected = PrecomputedMetricProducer(metrics: [metric]).collectAllMetrics()

    XCTAssertEqual(collected.count, 1)
    XCTAssertEqual(collected[0].type, .DoubleSum)
    XCTAssertTrue(collected[0].isMonotonic)
    XCTAssertEqual(collected[0].data.aggregationTemporality, .delta)
    let collectedPoint = try XCTUnwrap(collected[0].data.points.first as? DoublePointData)
    XCTAssertEqual(collectedPoint.startEpochNanos, startEpochNanos)
    XCTAssertEqual(collectedPoint.endEpochNanos, endEpochNanos)
    XCTAssertEqual(collectedPoint.attributes, attributes)
    XCTAssertEqual(collectedPoint.value, 3.5)
  }

  func testLongSumAndGaugesCanBeCreated() {
    let longPoint = LongPointData(
      startEpochNanos: startEpochNanos,
      endEpochNanos: endEpochNanos,
      attributes: attributes,
      exemplars: [],
      value: 7
    )
    let doublePoint = DoublePointData(
      startEpochNanos: startEpochNanos,
      endEpochNanos: endEpochNanos,
      attributes: attributes,
      exemplars: [],
      value: 1.5
    )

    let longSum = MetricData.createLongSum(
      resource: resource,
      instrumentationScopeInfo: scope,
      name: "long_sum",
      description: "description",
      unit: "1",
      isMonotonic: false,
      aggregationTemporality: .cumulative,
      points: [longPoint]
    )
    let longGauge = MetricData.createLongGauge(
      resource: resource,
      instrumentationScopeInfo: scope,
      name: "long_gauge",
      description: "description",
      unit: "1",
      points: [longPoint]
    )
    let doubleGauge = MetricData.createDoubleGauge(
      resource: resource,
      instrumentationScopeInfo: scope,
      name: "double_gauge",
      description: "description",
      unit: "1",
      points: [doublePoint]
    )

    XCTAssertEqual(longSum.type, .LongSum)
    XCTAssertFalse(longSum.isMonotonic)
    XCTAssertEqual(longGauge.type, .LongGauge)
    XCTAssertEqual(doubleGauge.type, .DoubleGauge)
    XCTAssertEqual((longGauge.data.points.first as? LongPointData)?.value, 7)
    XCTAssertEqual((doubleGauge.data.points.first as? DoublePointData)?.value, 1.5)
  }

  func testHistogramCanBeCreated() throws {
    let point = HistogramPointData(
      startEpochNanos: startEpochNanos,
      endEpochNanos: endEpochNanos,
      attributes: attributes,
      exemplars: [],
      sum: 15.0,
      count: 3,
      min: 1.0,
      max: 10.0,
      boundaries: [5.0],
      counts: [2, 1],
      hasMin: true,
      hasMax: true,
      hasSum: true
    )

    let metric = MetricData.createHistogram(
      resource: resource,
      instrumentationScopeInfo: scope,
      name: "histogram",
      description: "description",
      unit: "ms",
      aggregationTemporality: .delta,
      points: [point]
    )

    XCTAssertEqual(metric.type, .Histogram)
    let collectedPoint = try XCTUnwrap(metric.data.points.first as? HistogramPointData)
    XCTAssertEqual(collectedPoint.startEpochNanos, startEpochNanos)
    XCTAssertEqual(collectedPoint.endEpochNanos, endEpochNanos)
    XCTAssertEqual(collectedPoint.counts, [2, 1])
    XCTAssertEqual(collectedPoint.sum, 15.0)
  }

  func testPointsDefaultToNoExemplars() {
    let doublePoint = DoublePointData(startEpochNanos: startEpochNanos, endEpochNanos: endEpochNanos, attributes: attributes, value: 1.5)
    let longPoint = LongPointData(startEpochNanos: startEpochNanos, endEpochNanos: endEpochNanos, attributes: attributes, value: 7)
    let histogramPoint = HistogramPointData(startEpochNanos: startEpochNanos, endEpochNanos: endEpochNanos, attributes: attributes, sum: 15.0, count: 3, min: 1.0, max: 10.0, boundaries: [5.0], counts: [2, 1], hasMin: true, hasMax: true, hasSum: true)

    XCTAssertTrue(doublePoint.exemplars.isEmpty)
    XCTAssertTrue(longPoint.exemplars.isEmpty)
    XCTAssertTrue(histogramPoint.exemplars.isEmpty)
  }

  func testProducerExportsThroughItsOwnReader() {
    let point = DoublePointData(startEpochNanos: startEpochNanos, endEpochNanos: endEpochNanos, attributes: attributes, value: 3.5)
    let metric = MetricData.createDoubleSum(
      resource: resource,
      instrumentationScopeInfo: scope,
      name: "sum",
      description: "description",
      unit: "1",
      isMonotonic: true,
      aggregationTemporality: .delta,
      points: [point]
    )
    let exporter = CapturingMetricExporter()
    let reader = PeriodicMetricReaderBuilder(exporter: exporter).build()
    defer { _ = reader.shutdown() }

    reader.register(registration: PrecomputedMetricProducer(metrics: [metric]))

    XCTAssertEqual(reader.forceFlush(), .success)
    XCTAssertEqual(exporter.exported, [metric])
  }
}

private final class CapturingMetricExporter: MetricExporter, @unchecked Sendable {
  private let lock = NSLock()
  private var _exported: [MetricData] = []

  var exported: [MetricData] {
    lock.lock()
    defer { lock.unlock() }
    return _exported
  }

  func export(metrics: [MetricData]) -> ExportResult {
    lock.lock()
    _exported.append(contentsOf: metrics)
    lock.unlock()
    return .success
  }

  func flush() -> ExportResult {
    .success
  }

  func shutdown() -> ExportResult {
    .success
  }

  func getAggregationTemporality(for instrument: InstrumentType) -> AggregationTemporality {
    .cumulative
  }
}
