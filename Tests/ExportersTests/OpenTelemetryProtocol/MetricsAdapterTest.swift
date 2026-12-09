//
// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
//

import XCTest
import OpenTelemetryApi
#if OTLPGRPC
@testable import OpenTelemetryProtocolExporterGrpc
#endif
@testable import OpenTelemetryProtocolExporterCommon
@testable import OpenTelemetrySdk

final class MetricsAdapterTest: XCTestCase {
  let resource = Resource(attributes: ["foo": AttributeValue("bar")])
  let instrumentationScopeInfo = InstrumentationScopeInfo(name: "test")
  let unit = "unit"

  var testCaseDescription: String {
    String(describing: self)
  }

  func testToProtoResourceMetricsWithLongGuage() throws {
    let pointValue = Int.random(in: 1 ... 999)
    let point: PointData = LongPointData(startEpochNanos: 0, endEpochNanos: 1, attributes: [:], exemplars: [], value: pointValue)
    let guageData = GaugeData(
      aggregationTemporality: .cumulative,
      points: [point]
    )
    let metricData = MetricData.createLongGauge(
      resource: resource,
      instrumentationScopeInfo: instrumentationScopeInfo,
      name: name,
      description: testCaseDescription,
      unit: unit,
      data: guageData
    )

    let result = MetricsAdapter.toProtoMetric(metricData: metricData)
    guard let value = result?.gauge.dataPoints as? [Opentelemetry_Proto_Metrics_V1_NumberDataPoint] else {
      let actualType = type(of: result?.gauge.dataPoints)
      let errorMessage = "Got wrong type: \(actualType)"
      XCTFail(errorMessage)
      throw errorMessage
    }

    XCTAssertEqual(value.first?.asInt, Int64(pointValue))
  }

  func testToProtoResourceMetricsWithLongSum() throws {
    let pointValue = Int.random(in: 1 ... 999)
    let point: PointData = LongPointData(startEpochNanos: 0, endEpochNanos: 1, attributes: [:], exemplars: [], value: pointValue)
    let sumData = SumData(aggregationTemporality: .cumulative, points: [point])
    let metricData = MetricData.createLongSum(
      resource: resource,
      instrumentationScopeInfo: instrumentationScopeInfo,
      name: name,
      description: testCaseDescription,
      unit: unit,
      isMonotonic: true,
      data: sumData
    )

    let result = MetricsAdapter.toProtoMetric(metricData: metricData)
    guard let value = result?.sum.dataPoints as? [Opentelemetry_Proto_Metrics_V1_NumberDataPoint] else {
      let actualType = type(of: result?.gauge.dataPoints)
      let errorMessage = "Got wrong type: \(actualType)"
      XCTFail(errorMessage)
      throw errorMessage
    }

    XCTAssertEqual(value.first?.asInt, Int64(pointValue))
    XCTAssertEqual(result?.sum.isMonotonic, true)
  }

  func testToProtoResourceMetricsWithDoubleGuage() throws {
    let pointValue = Double.random(in: 1 ... 999)
    let point: PointData = DoublePointData(startEpochNanos: 0, endEpochNanos: 1, attributes: [:], exemplars: [], value: pointValue)
    let guageData = GaugeData(
      aggregationTemporality: .cumulative,
      points: [point]
    )
    let metricData = MetricData.createDoubleGauge(
      resource: resource,
      instrumentationScopeInfo: instrumentationScopeInfo,
      name: name,
      description: testCaseDescription,
      unit: unit,
      data: guageData
    )

    let result = MetricsAdapter.toProtoMetric(metricData: metricData)
    guard let value = result?.gauge.dataPoints as? [Opentelemetry_Proto_Metrics_V1_NumberDataPoint] else {
      let actualType = type(of: result?.gauge.dataPoints)
      let errorMessage = "Got wrong type: \(actualType)"
      XCTFail(errorMessage)
      throw errorMessage
    }

    XCTAssertEqual(value.first?.asDouble, pointValue)
  }

  func testToProtoResourceMetricsWithDoubleSum() throws {
    let pointValue = Double.random(in: 1 ... 999)
    let point: PointData = DoublePointData(startEpochNanos: 0, endEpochNanos: 1, attributes: [:], exemplars: [], value: pointValue)
    let sumData = SumData(aggregationTemporality: .cumulative, points: [point])
    let metricData = MetricData.createDoubleSum(
      resource: resource,
      instrumentationScopeInfo: instrumentationScopeInfo,
      name: name,
      description: testCaseDescription,
      unit: unit,
      isMonotonic: false,
      data: sumData
    )

    let result = MetricsAdapter.toProtoMetric(metricData: metricData)
    guard let value = result?.sum.dataPoints as? [Opentelemetry_Proto_Metrics_V1_NumberDataPoint] else {
      let actualType = type(of: result?.gauge.dataPoints)
      let errorMessage = "Got wrong type: \(actualType)"
      XCTFail(errorMessage)
      throw errorMessage
    }

    XCTAssertEqual(value.first?.asDouble, pointValue)
    XCTAssertEqual(result?.sum.isMonotonic, false)
  }

  func testToProtoResourceMetricsWithHistogram() throws {
    let boundaries = [Double]()
    let sum = Double.random(in: 1 ... 999)
    let min = Double.greatestFiniteMagnitude
    let max: Double = -1
    let count = Int.random(in: 1 ... 100)
    let counts = [count]
    let histogramPointData = HistogramPointData(startEpochNanos: 0, endEpochNanos: 1, attributes: [:], exemplars: [ExemplarData](), sum: sum, count: UInt64(count), min: min, max: max, boundaries: boundaries, counts: counts, hasMin: count > 0, hasMax: count > 0, hasSum: true)
    let points = [histogramPointData]
    let histogramData = HistogramData(
      aggregationTemporality: .cumulative,
      points: points
    )
    let metricData = MetricData.createHistogram(
      resource: resource,
      instrumentationScopeInfo: instrumentationScopeInfo,
      name: name,
      description: testCaseDescription,
      unit: unit,
      data: histogramData
    )

    let result = MetricsAdapter.toProtoMetric(metricData: metricData)
    guard let value = result?.histogram.dataPoints as? [Opentelemetry_Proto_Metrics_V1_HistogramDataPoint]? else {
      let actualType = type(of: result?.gauge.dataPoints)
      let errorMessage = "Got wrong type: \(actualType)"
      XCTFail(errorMessage)
      throw errorMessage
    }

    XCTAssertEqual(value?.first?.sum, sum)
    XCTAssertEqual(value?.first?.count, UInt64(count))
  }

  func testToProtoMetricLeavesHistogramMinAndMaxUnsetWhenFlagsAreFalse() throws {
    let point = HistogramPointData(startEpochNanos: 0, endEpochNanos: 1, attributes: [:], exemplars: [], sum: 15, count: 3, min: 0, max: 0, boundaries: [5], counts: [2, 1], hasMin: false, hasMax: false, hasSum: true)
    let metricData = MetricData.createHistogram(resource: resource, instrumentationScopeInfo: instrumentationScopeInfo, name: name, description: testCaseDescription, unit: unit, data: HistogramData(aggregationTemporality: .delta, points: [point]))

    let protoPoint = try XCTUnwrap(MetricsAdapter.toProtoMetric(metricData: metricData)?.histogram.dataPoints.first)

    XCTAssertFalse(protoPoint.hasMin)
    XCTAssertFalse(protoPoint.hasMax)
  }

  func testToProtoMetricSetsHistogramMinAndMaxWhenFlagsAreTrue() throws {
    let point = HistogramPointData(startEpochNanos: 0, endEpochNanos: 1, attributes: [:], exemplars: [], sum: 15, count: 3, min: 1, max: 10, boundaries: [5], counts: [2, 1], hasMin: true, hasMax: true, hasSum: true)
    let metricData = MetricData.createHistogram(resource: resource, instrumentationScopeInfo: instrumentationScopeInfo, name: name, description: testCaseDescription, unit: unit, data: HistogramData(aggregationTemporality: .delta, points: [point]))

    let protoPoint = try XCTUnwrap(MetricsAdapter.toProtoMetric(metricData: metricData)?.histogram.dataPoints.first)

    XCTAssertEqual(protoPoint.min, 1)
    XCTAssertEqual(protoPoint.max, 10)
  }

  func testToProtoMetricLeavesHistogramSumUnsetWhenHasSumIsFalse() throws {
    let point = HistogramPointData(startEpochNanos: 0, endEpochNanos: 1, attributes: [:], exemplars: [], sum: 0, count: 3, min: 0, max: 0, boundaries: [5], counts: [2, 1], hasMin: false, hasMax: false, hasSum: false)
    let metricData = MetricData.createHistogram(resource: resource, instrumentationScopeInfo: instrumentationScopeInfo, name: name, description: testCaseDescription, unit: unit, data: HistogramData(aggregationTemporality: .delta, points: [point]))

    let protoPoint = try XCTUnwrap(MetricsAdapter.toProtoMetric(metricData: metricData)?.histogram.dataPoints.first)

    XCTAssertFalse(protoPoint.hasSum)
  }

  func testToProtoMetricSetsHistogramSumWhenHasSumIsTrue() throws {
    let point = HistogramPointData(startEpochNanos: 0, endEpochNanos: 1, attributes: [:], exemplars: [], sum: 15, count: 3, min: 1, max: 10, boundaries: [5], counts: [2, 1], hasMin: true, hasMax: true, hasSum: true)
    let metricData = MetricData.createHistogram(resource: resource, instrumentationScopeInfo: instrumentationScopeInfo, name: name, description: testCaseDescription, unit: unit, data: HistogramData(aggregationTemporality: .delta, points: [point]))

    let protoPoint = try XCTUnwrap(MetricsAdapter.toProtoMetric(metricData: metricData)?.histogram.dataPoints.first)

    XCTAssertEqual(protoPoint.sum, 15)
  }

  func testToProtoMetricSkipsHistogramPointWhenBucketCountsDoNotMatchBoundaries() {
    let point = HistogramPointData(startEpochNanos: 0, endEpochNanos: 1, attributes: [:], exemplars: [], sum: 15, count: 3, min: 1, max: 10, boundaries: [5, 10], counts: [2, 1], hasMin: true, hasMax: true, hasSum: true)
    let metricData = MetricData.createHistogram(resource: resource, instrumentationScopeInfo: instrumentationScopeInfo, name: name, description: testCaseDescription, unit: unit, data: HistogramData(aggregationTemporality: .delta, points: [point]))

    XCTAssertNil(MetricsAdapter.toProtoMetric(metricData: metricData))
  }

  func testToProtoMetricSkipsHistogramPointWhenCountDoesNotMatchBucketTotal() {
    let point = HistogramPointData(startEpochNanos: 0, endEpochNanos: 1, attributes: [:], exemplars: [], sum: 15, count: 5, min: 1, max: 10, boundaries: [5], counts: [2, 1], hasMin: true, hasMax: true, hasSum: true)
    let metricData = MetricData.createHistogram(resource: resource, instrumentationScopeInfo: instrumentationScopeInfo, name: name, description: testCaseDescription, unit: unit, data: HistogramData(aggregationTemporality: .delta, points: [point]))

    XCTAssertNil(MetricsAdapter.toProtoMetric(metricData: metricData))
  }

  func testToProtoMetricSkipsHistogramPointWhenBoundariesAreNotIncreasing() {
    let point = HistogramPointData(startEpochNanos: 0, endEpochNanos: 1, attributes: [:], exemplars: [], sum: 15, count: 3, min: 1, max: 10, boundaries: [10, 5], counts: [1, 1, 1], hasMin: true, hasMax: true, hasSum: true)
    let metricData = MetricData.createHistogram(resource: resource, instrumentationScopeInfo: instrumentationScopeInfo, name: name, description: testCaseDescription, unit: unit, data: HistogramData(aggregationTemporality: .delta, points: [point]))

    XCTAssertNil(MetricsAdapter.toProtoMetric(metricData: metricData))
  }

  func testToProtoMetricSkipsHistogramPointWhenBucketTotalOverflows() {
    let point = HistogramPointData(startEpochNanos: 0, endEpochNanos: 1, attributes: [:], exemplars: [], sum: 15, count: 0, min: 1, max: 10, boundaries: [1, 2], counts: [Int.max, Int.max, 2], hasMin: true, hasMax: true, hasSum: true)
    let metricData = MetricData.createHistogram(resource: resource, instrumentationScopeInfo: instrumentationScopeInfo, name: name, description: testCaseDescription, unit: unit, data: HistogramData(aggregationTemporality: .delta, points: [point]))

    XCTAssertNil(MetricsAdapter.toProtoMetric(metricData: metricData))
  }

  func testToProtoMetricKeepsValidHistogramPointsWhenOthersAreSkipped() throws {
    let valid = HistogramPointData(startEpochNanos: 0, endEpochNanos: 1, attributes: [:], exemplars: [], sum: 15, count: 3, min: 1, max: 10, boundaries: [5], counts: [2, 1], hasMin: true, hasMax: true, hasSum: true)
    let invalid = HistogramPointData(startEpochNanos: 0, endEpochNanos: 1, attributes: [:], exemplars: [], sum: 15, count: 5, min: 1, max: 10, boundaries: [5], counts: [2, 1], hasMin: true, hasMax: true, hasSum: true)
    let metricData = MetricData.createHistogram(resource: resource, instrumentationScopeInfo: instrumentationScopeInfo, name: name, description: testCaseDescription, unit: unit, data: HistogramData(aggregationTemporality: .delta, points: [valid, invalid]))

    let protoMetric = try XCTUnwrap(MetricsAdapter.toProtoMetric(metricData: metricData))

    XCTAssertEqual(protoMetric.histogram.dataPoints.count, 1)
    XCTAssertEqual(protoMetric.histogram.dataPoints.first?.count, 3)
  }

  func testToProtoMetricReportsSkippedHistogramPointToFeedbackHandler() {
    let point = HistogramPointData(startEpochNanos: 0, endEpochNanos: 1, attributes: [:], exemplars: [], sum: 15, count: 5, min: 1, max: 10, boundaries: [5], counts: [2, 1], hasMin: true, hasMax: true, hasSum: true)
    let metricData = MetricData.createHistogram(resource: resource, instrumentationScopeInfo: instrumentationScopeInfo, name: name, description: testCaseDescription, unit: unit, data: HistogramData(aggregationTemporality: .delta, points: [point]))
    let previousHandler = OpenTelemetry.instance.feedbackHandler
    defer { OpenTelemetry.registerFeedbackHandler(previousHandler ?? { _ in }) }
    var messages: [String] = []
    OpenTelemetry.registerFeedbackHandler { messages.append($0) }

    _ = MetricsAdapter.toProtoMetric(metricData: metricData)

    XCTAssertEqual(messages.count, 1)
    XCTAssertTrue(messages.first?.contains(name) ?? false)
  }

  func testToProtoMetricKeepsHistogramPointWithoutBuckets() throws {
    let point = HistogramPointData(startEpochNanos: 0, endEpochNanos: 1, attributes: [:], exemplars: [], sum: 15, count: 3, min: 1, max: 10, boundaries: [], counts: [], hasMin: true, hasMax: true, hasSum: true)
    let metricData = MetricData.createHistogram(resource: resource, instrumentationScopeInfo: instrumentationScopeInfo, name: name, description: testCaseDescription, unit: unit, data: HistogramData(aggregationTemporality: .delta, points: [point]))

    let protoMetric = try XCTUnwrap(MetricsAdapter.toProtoMetric(metricData: metricData))

    let protoPoint = try XCTUnwrap(protoMetric.histogram.dataPoints.first)
    XCTAssertEqual(protoMetric.histogram.dataPoints.count, 1)
    XCTAssertEqual(protoPoint.count, 3)
    XCTAssertEqual(protoPoint.sum, 15)
    XCTAssertTrue(protoPoint.bucketCounts.isEmpty)
    XCTAssertTrue(protoPoint.explicitBounds.isEmpty)
  }

  func testToProtoMetricSkipsHistogramPointWithBoundariesButNoBucketCounts() {
    let point = HistogramPointData(startEpochNanos: 0, endEpochNanos: 1, attributes: [:], exemplars: [], sum: 15, count: 3, min: 1, max: 10, boundaries: [5, 10], counts: [], hasMin: true, hasMax: true, hasSum: true)
    let metricData = MetricData.createHistogram(resource: resource, instrumentationScopeInfo: instrumentationScopeInfo, name: name, description: testCaseDescription, unit: unit, data: HistogramData(aggregationTemporality: .delta, points: [point]))

    XCTAssertNil(MetricsAdapter.toProtoMetric(metricData: metricData))
  }

  func testToProtoMetricSkipsHistogramPointWithNegativeBucketCount() {
    let point = HistogramPointData(startEpochNanos: 0, endEpochNanos: 1, attributes: [:], exemplars: [], sum: 15, count: 3, min: 1, max: 10, boundaries: [5], counts: [2, 1], hasMin: true, hasMax: true, hasSum: true)
    point.counts = [2, -1]
    let metricData = MetricData.createHistogram(resource: resource, instrumentationScopeInfo: instrumentationScopeInfo, name: name, description: testCaseDescription, unit: unit, data: HistogramData(aggregationTemporality: .delta, points: [point]))

    XCTAssertNil(MetricsAdapter.toProtoMetric(metricData: metricData))
  }

  func testToProtoResourceMetricsWithExponentialHistogram() throws {
    let positivieBuckets = DoubleBase2ExponentialHistogramBuckets(scale: 20, maxBuckets: 160)
    positivieBuckets.downscale(by: 20)
    positivieBuckets.record(value: 10.0)
    positivieBuckets.record(value: 40.0)
    positivieBuckets.record(value: 90.0)
    positivieBuckets.record(value: 100.0)
    let negativeBuckets = DoubleBase2ExponentialHistogramBuckets(scale: 20, maxBuckets: 160)

    let expHistogramPointData = ExponentialHistogramPointData(scale: 20, sum: 240.0, zeroCount: 0, hasMin: true, hasMax: true, min: 10.0, max: 100.0, positiveBuckets: positivieBuckets, negativeBuckets: negativeBuckets, startEpochNanos: 0, epochNanos: 1, attributes: [:], exemplars: [])

    let points = [expHistogramPointData]
    let histogramData = ExponentialHistogramData(
      aggregationTemporality: .delta,
      points: points
    )
    let metricData = MetricData.createExponentialHistogram(
      resource: resource,
      instrumentationScopeInfo: instrumentationScopeInfo,
      name: name,
      description: testCaseDescription,
      unit: unit,
      data: histogramData
    )

    let result = MetricsAdapter.toProtoMetric(metricData: metricData)
    guard let value = result?.exponentialHistogram.dataPoints as? [Opentelemetry_Proto_Metrics_V1_ExponentialHistogramDataPoint]? else {
      let actualType = type(of: result?.gauge.dataPoints)
      let errorMessage = "Got wrong type: \(actualType)"
      XCTFail(errorMessage)
      throw errorMessage
    }

    XCTAssertEqual(value?.first?.scale, 20)
    XCTAssertEqual(value?.first?.sum, 240)
    XCTAssertEqual(value?.first?.count, 4)
    XCTAssertEqual(value?.first?.min, 10)
    XCTAssertEqual(value?.first?.max, 100)
    XCTAssertEqual(value?.first?.zeroCount, 0)
  }
}
