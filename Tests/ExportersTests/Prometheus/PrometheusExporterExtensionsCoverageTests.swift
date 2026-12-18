/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

#if Prometheus

import OpenTelemetryApi
@testable import OpenTelemetrySdk
@testable import PrometheusExporter
import XCTest

/// Exercises `PrometheusExporterExtensions.writeMetricsCollection` across all
/// `MetricDataType` branches by feeding the exporter an accumulated batch and
/// then reading the serialized output. Drives both the type-matched path (which
/// emits text) and the `guard ... else { break }` mismatches (silent skip).
final class PrometheusExporterExtensionsCoverageTests: XCTestCase {
  private let resource = Resource(attributes: ["service": .string("svc")])
  private let scope = InstrumentationScopeInfo(name: "scope")

  private func exporterWith(_ batches: [[MetricData]]) -> PrometheusExporter {
    let options = PrometheusExporterOptions(url: "http://localhost/metrics/")
    let exporter = PrometheusExporter(options: options)
    batches.forEach { _ = exporter.export(metrics: $0) }
    return exporter
  }

  private func makeLongSumMetric() -> MetricData {
    let p = LongPointData(startEpochNanos: 0, endEpochNanos: 1,
                          attributes: ["k": .string("v")],
                          exemplars: [], value: 5)
    return MetricData.createLongSum(resource: resource,
                                    instrumentationScopeInfo: scope,
                                    name: "long_sum",
                                    description: "sum",
                                    unit: "1",
                                    isMonotonic: true,
                                    data: SumData(aggregationTemporality: .cumulative, points: [p]))
  }

  private func makeDoubleSumMetric() -> MetricData {
    let p = DoublePointData(startEpochNanos: 0, endEpochNanos: 1,
                            attributes: ["k": .string("v")],
                            exemplars: [], value: 1.5)
    return MetricData.createDoubleSum(resource: resource,
                                      instrumentationScopeInfo: scope,
                                      name: "double_sum",
                                      description: "",
                                      unit: "",
                                      isMonotonic: true,
                                      data: SumData(aggregationTemporality: .cumulative, points: [p]))
  }

  private func makeLongGaugeMetric() -> MetricData {
    let p = LongPointData(startEpochNanos: 0, endEpochNanos: 1,
                          attributes: ["k": .string("v")],
                          exemplars: [], value: 10)
    return MetricData.createLongGauge(resource: resource,
                                      instrumentationScopeInfo: scope,
                                      name: "long_gauge",
                                      description: "",
                                      unit: "",
                                      data: GaugeData(aggregationTemporality: .cumulative, points: [p]))
  }

  private func makeDoubleGaugeMetric() -> MetricData {
    let p = DoublePointData(startEpochNanos: 0, endEpochNanos: 1,
                            attributes: ["k": .string("v")],
                            exemplars: [], value: 2.25)
    return MetricData.createDoubleGauge(resource: resource,
                                        instrumentationScopeInfo: scope,
                                        name: "double_gauge",
                                        description: "",
                                        unit: "",
                                        data: GaugeData(aggregationTemporality: .cumulative, points: [p]))
  }

  private func makeHistogramMetric(attributes: [String: AttributeValue] = ["k": .string("v")]) -> MetricData {
    let hp = HistogramPointData(startEpochNanos: 0, endEpochNanos: 1,
                                attributes: attributes,
                                exemplars: [],
                                sum: 6, count: 3,
                                min: 1, max: 5,
                                boundaries: [2, 4],
                                counts: [1, 1, 1],
                                hasMin: true, hasMax: true, hasSum: true)
    return MetricData.createHistogram(resource: resource,
                                      instrumentationScopeInfo: scope,
                                      name: "hist",
                                      description: "",
                                      unit: "",
                                      data: HistogramData(aggregationTemporality: .cumulative,
                                                          points: [hp]))
  }

  private func makeSummaryMetric(attributes: [String: AttributeValue] = ["k": .string("v")]) -> MetricData {
    let sp = SummaryPointData(startEpochNanos: 0, endEpochNanos: 1,
                              attributes: attributes,
                              count: 3, sum: 9,
                              percentileValues: [
                                ValueAtQuantile(quantile: 0.5, value: 2),
                                ValueAtQuantile(quantile: 0.95, value: 5)
                              ])
    let data = SummaryData(aggregationTemporality: .cumulative, points: [sp])
    return MetricData(resource: resource,
                      instrumentationScopeInfo: scope,
                      name: "summary",
                      description: "",
                      unit: "",
                      type: .Summary,
                      isMonotonic: false,
                      data: data)
  }

  func testWriteLongSumProducesCounterLines() {
    let exporter = exporterWith([[makeLongSumMetric()]])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    XCTAssertTrue(out.contains("# HELP long_sum sum\n"))
    XCTAssertTrue(out.contains("# TYPE long_sum counter"))
    XCTAssertTrue(out.contains("long_sum{k=\"v\"}"))
  }

  func testWriteDoubleSumProducesCounter() {
    let exporter = exporterWith([[makeDoubleSumMetric()]])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    XCTAssertFalse(out.contains("# HELP "))
    XCTAssertTrue(out.contains("# TYPE double_sum counter"))
    XCTAssertTrue(out.contains("double_sum{k=\"v\"}"))
  }

  func testWriteLongGaugeProducesGauge() {
    let exporter = exporterWith([[makeLongGaugeMetric()]])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    XCTAssertTrue(out.contains("# TYPE long_gauge gauge"))
  }

  func testWriteDoubleGaugeProducesGauge() {
    let exporter = exporterWith([[makeDoubleGaugeMetric()]])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    XCTAssertTrue(out.contains("# TYPE double_gauge gauge"))
  }

  func testWriteHistogramProducesHistogramLines() {
    let exporter = exporterWith([[makeHistogramMetric()]])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    XCTAssertTrue(out.contains("# TYPE hist histogram"))
    XCTAssertTrue(out.contains("hist_sum"))
    XCTAssertTrue(out.contains("hist_count"))
    XCTAssertTrue(out.contains("le=\"+Inf\""))
  }

  func testWriteHistogramWithoutAttributesEmitsSamples() {
    let exporter = exporterWith([[makeHistogramMetric(attributes: [:])]])
    let output = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    let samples = output.split(separator: "\n")
      .filter { !$0.hasPrefix("#") }
      .map { $0.split(separator: " ").dropLast().joined(separator: " ") }
    XCTAssertEqual(samples, [
      "hist_sum 6.0",
      "hist_count 3.0",
      #"hist_bucket{le="2.0"} 1.0"#,
      #"hist_bucket{le="4.0"} 2.0"#,
      #"hist_bucket{le="+Inf"} 3.0"#
    ])
  }

  func testWriteHistogramKeepsAllAttributesOnEverySample() {
    let metric = makeHistogramMetric(attributes: ["method": .string("GET"), "route": .string("/home")])
    let exporter = exporterWith([[metric]])
    let output = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    let samples = output.split(separator: "\n").filter { !$0.hasPrefix("#") }

    XCTAssertEqual(samples.count, 5)
    XCTAssertTrue(samples.allSatisfy { $0.contains(#"method="GET""#) && $0.contains(#"route="/home""#) })
  }

  func testWriteHistogramCombinesAttributesWithTheSameLabelName() {
    let metric = makeHistogramMetric(attributes: ["http.route": .string("first"), "http_route": .string("second")])
    let exporter = exporterWith([[metric]])
    let output = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    let samples = output.split(separator: "\n").filter { !$0.hasPrefix("#") }

    XCTAssertEqual(samples.count, 5)
    XCTAssertTrue(samples.allSatisfy {
      $0.contains(#"http_route="first;second""#) && String($0).components(separatedBy: "http_route=").count == 2
    })
  }

  func testWriteHistogramReservesLeForBucketBounds() {
    let metric = makeHistogramMetric(attributes: ["le": .string("attribute"), "route": .string("/home")])
    let exporter = exporterWith([[metric]])
    let output = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    let samples = output.split(separator: "\n").filter { !$0.hasPrefix("#") }

    XCTAssertEqual(samples.count, 5)
    XCTAssertTrue(samples.allSatisfy { $0.contains(#"route="/home""#) })
    XCTAssertEqual(samples.filter { $0.contains(#"le=""#) }.count, 3)
    XCTAssertFalse(samples.contains { $0.contains(#"le="attribute""#) })
  }

  func testWriteHistogramWritesCumulativeBucketCounts() {
    let metric = makeHistogramMetric()
    let point = metric.data.points.first as! HistogramPointData
    point.boundaries = [5]
    point.counts = [2, 1]
    point.count = 3
    let exporter = exporterWith([[metric]])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    let bucketLines = out.split(separator: "\n").filter { $0.contains("le=\"") }
    XCTAssertEqual(bucketLines.count, 2)
    XCTAssertTrue(bucketLines.contains { $0.contains("le=\"5.0\"") && $0.contains(" 2.0") })
    XCTAssertTrue(bucketLines.contains { $0.contains("le=\"+Inf\"") && $0.contains(" 3.0") })
  }

  func testWriteHistogramNamesBucketRowsWithBucketSuffix() {
    let exporter = exporterWith([[makeHistogramMetric()]])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    let bucketLines = out.split(separator: "\n").filter { $0.contains("le=\"") }
    XCTAssertEqual(bucketLines.count, 3)
    XCTAssertTrue(bucketLines.allSatisfy { $0.hasPrefix("hist_bucket{") })
  }

  func testWriteHistogramKeepsSmallBoundariesDistinct() {
    let metric = makeHistogramMetric()
    let point = metric.data.points.first as! HistogramPointData
    point.boundaries = [1e-7, 2e-7]
    let exporter = exporterWith([[metric]])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    let bucketLines = out.split(separator: "\n").filter { $0.contains("le=\"") }
    XCTAssertEqual(bucketLines.count, 3)
    XCTAssertTrue(bucketLines.contains { $0.contains("le=\"1e-07\"") })
    XCTAssertTrue(bucketLines.contains { $0.contains("le=\"2e-07\"") })
  }

  func testWriteHistogramSkipsPointWhenBucketCountsDoNotMatchBoundaries() {
    let metric = makeHistogramMetric()
    let point = metric.data.points.first as! HistogramPointData
    point.counts = [1, 1]
    let exporter = exporterWith([[metric]])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    XCTAssertFalse(out.contains("hist_bucket"))
  }

  func testWriteHistogramWithoutBucketsWritesCountAsInfBucket() throws {
    let metric = makeHistogramMetric()
    let point = metric.data.points.first as! HistogramPointData
    point.boundaries = []
    point.counts = []
    let exporter = exporterWith([[metric]])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    XCTAssertTrue(out.contains("hist_sum"))
    XCTAssertTrue(out.contains("hist_count"))
    let bucketLines = out.split(separator: "\n").filter { $0.contains("le=\"") }
    XCTAssertEqual(bucketLines.count, 1)
    let infBucketLine = try XCTUnwrap(bucketLines.first)
    XCTAssertTrue(infBucketLine.contains("le=\"+Inf\""))
    XCTAssertTrue(infBucketLine.contains(" 3.0"))
  }

  func testWriteHistogramSkipsPointWithBoundariesButNoBucketCounts() {
    let metric = makeHistogramMetric()
    let point = metric.data.points.first as! HistogramPointData
    point.counts = []
    let exporter = exporterWith([[metric]])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    XCTAssertFalse(out.contains("le=\""))
  }

  func testWriteHistogramLeavesOutSumWhenHasSumIsFalse() {
    let metric = makeHistogramMetric()
    let point = metric.data.points.first as! HistogramPointData
    point.hasSum = false
    let exporter = exporterWith([[metric]])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    XCTAssertFalse(out.contains("hist_sum"))
    XCTAssertTrue(out.contains("hist_count"))
  }

  func testWriteHistogramSkipsPointWhenCountDoesNotMatchBucketTotal() {
    let metric = makeHistogramMetric()
    let point = metric.data.points.first as! HistogramPointData
    point.count = 5
    let exporter = exporterWith([[metric]])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    XCTAssertFalse(out.contains("hist_bucket"))
    XCTAssertFalse(out.contains("hist_count"))
  }

  func testWriteHistogramSkipsPointWhenBoundariesAreNotIncreasing() {
    let metric = makeHistogramMetric()
    let point = metric.data.points.first as! HistogramPointData
    point.boundaries = [4, 2]
    let exporter = exporterWith([[metric]])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    XCTAssertFalse(out.contains("hist_count"))
  }

  func testWriteHistogramSkipsPointWhenBucketTotalOverflows() {
    let metric = makeHistogramMetric()
    let point = metric.data.points.first as! HistogramPointData
    point.boundaries = [1, 2]
    point.counts = [Int.max, Int.max, 2]
    point.count = 0
    let exporter = exporterWith([[metric]])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    XCTAssertFalse(out.contains("hist_count"))
  }

  func testWriteHistogramWithoutBucketsKeepsCountAboveIntMax() {
    let metric = makeHistogramMetric()
    let point = metric.data.points.first as! HistogramPointData
    point.boundaries = []
    point.counts = []
    point.count = UInt64.max
    let exporter = exporterWith([[metric]])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    XCTAssertTrue(out.contains("hist_count"))
    XCTAssertTrue(out.contains("le=\"+Inf\""))
  }

  func testWriteSummaryProducesSummaryLines() {
    let exporter = exporterWith([[makeSummaryMetric()]])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    XCTAssertTrue(out.contains("# TYPE summary summary"))
    XCTAssertTrue(out.contains("summary_sum"))
    XCTAssertTrue(out.contains("summary_count"))
  }

  func testWriteSummaryWithoutAttributesKeepsReportedQuantilesInOrder() throws {
    let metric = makeSummaryMetric(attributes: [:])
    let point = try XCTUnwrap(metric.data.points.first as? SummaryPointData)
    point.values.reverse()
    let output = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporterWith([[metric]]))
    let samples = output.split(separator: "\n")
      .filter { !$0.hasPrefix("#") }
      .map { $0.split(separator: " ").dropLast().joined(separator: " ") }

    XCTAssertEqual(samples, [
      "summary_sum 9.0",
      "summary_count 3.0",
      #"summary{quantile="0.5"} 2.0"#,
      #"summary{quantile="0.95"} 5.0"#
    ])
  }

  func testWriteSummaryKeepsAllAttributesOnEverySample() {
    let metric = makeSummaryMetric(attributes: ["method": .string("GET"), "http.route": .string("/home")])
    let output = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporterWith([[metric]]))
    let samples = output.split(separator: "\n").filter { !$0.hasPrefix("#") }

    XCTAssertEqual(samples.count, 4)
    XCTAssertTrue(samples.allSatisfy { $0.contains(#"method="GET""#) && $0.contains(#"http_route="/home""#) })
  }

  func testWriteSummaryWithoutQuantilesEmitsOnlySumAndCount() throws {
    let metric = makeSummaryMetric()
    let point = try XCTUnwrap(metric.data.points.first as? SummaryPointData)
    point.values = []
    let output = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporterWith([[metric]]))
    let samples = output.split(separator: "\n").filter { !$0.hasPrefix("#") }

    XCTAssertEqual(samples.count, 2)
    XCTAssertTrue(output.contains(#"summary_sum{k="v"} 9.0 "#))
    XCTAssertTrue(output.contains(#"summary_count{k="v"} 3.0 "#))
  }

  func testWriteSummaryReservesQuantileForDistinctValidRanks() throws {
    let metric = makeSummaryMetric(attributes: ["quantile": .string("attribute")])
    let point = try XCTUnwrap(metric.data.points.first as? SummaryPointData)
    point.values = [
      ValueAtQuantile(quantile: 0, value: 1),
      ValueAtQuantile(quantile: 0, value: 2),
      ValueAtQuantile(quantile: .nan, value: 3),
      ValueAtQuantile(quantile: 1, value: 5),
      ValueAtQuantile(quantile: 2, value: 6)
    ]
    let output = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporterWith([[metric]]))
    let samples = output.split(separator: "\n").filter { !$0.hasPrefix("#") }

    XCTAssertEqual(samples.count, 4)
    XCTAssertTrue(output.contains(#"summary{quantile="0.0"} 1.0 "#))
    XCTAssertTrue(output.contains(#"summary{quantile="1.0"} 5.0 "#))
    XCTAssertFalse(output.contains("attribute"))
  }

  func testWriteSummaryKeepsCountAboveIntMax() throws {
    let metric = makeSummaryMetric(attributes: [:])
    let point = try XCTUnwrap(metric.data.points.first as? SummaryPointData)
    point.count = UInt64.max
    let output = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporterWith([[metric]]))
    XCTAssertTrue(output.contains("summary_count \(Double(point.count)) "))
  }

  func testWriteMetricsCollectionHandlesMixedBatch() {
    let exporter = exporterWith([[
      makeLongSumMetric(),
      makeDoubleGaugeMetric(),
      makeHistogramMetric()
    ]])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    XCTAssertTrue(out.contains("# TYPE long_sum counter"))
    XCTAssertTrue(out.contains("# TYPE double_gauge gauge"))
    XCTAssertTrue(out.contains("# TYPE hist histogram"))
  }

  func testWriteMetricsCollectionReturnsEmptyStringWhenNoExports() {
    let exporter = exporterWith([])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    XCTAssertEqual(out, "")
  }

  func testWriteExponentialHistogramProducesHistogramLines() {
    // The `.ExponentialHistogram` branch in writeMetricsCollection casts the
    // point as `HistogramPointData` — so a MetricData typed as
    // .ExponentialHistogram carrying a HistogramPointData is the straightforward
    // way to exercise it from this test target.
    let hp = HistogramPointData(startEpochNanos: 0, endEpochNanos: 1,
                                attributes: ["k": .string("v")],
                                exemplars: [],
                                sum: 6, count: 3,
                                min: 1, max: 5,
                                boundaries: [2, 4],
                                counts: [1, 1, 1],
                                hasMin: true, hasMax: true, hasSum: true)
    let metric = MetricData(resource: resource,
                            instrumentationScopeInfo: scope,
                            name: "exp_hist",
                            description: "",
                            unit: "",
                            type: .ExponentialHistogram,
                            isMonotonic: false,
                            data: HistogramData(aggregationTemporality: .cumulative,
                                                points: [hp]))
    let exporter = exporterWith([[metric]])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    XCTAssertTrue(out.contains("# TYPE exp_hist histogram"))
    XCTAssertTrue(out.contains("exp_hist_sum"))
  }

  func testWriteLongSumFallsThroughWhenPointIsDouble() {
    // LongSum with a DoublePointData hits the `break` in the guard-let.
    let wrongPoint = DoublePointData(startEpochNanos: 0, endEpochNanos: 1,
                                     attributes: [:], exemplars: [], value: 1.0)
    let metric = MetricData(resource: resource,
                            instrumentationScopeInfo: scope,
                            name: "mismatched",
                            description: "",
                            unit: "",
                            type: .LongSum,
                            isMonotonic: true,
                            data: SumData(aggregationTemporality: .cumulative, points: [wrongPoint]))
    let exporter = exporterWith([[metric]])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    // The mismatched point is skipped (empty values).
    XCTAssertFalse(out.contains("mismatched{"))
  }

  func testWriteLongGaugeFallsThroughWhenPointIsDouble() {
    let wrongPoint = DoublePointData(startEpochNanos: 0, endEpochNanos: 1,
                                     attributes: [:], exemplars: [], value: 1.0)
    let metric = MetricData(resource: resource,
                            instrumentationScopeInfo: scope,
                            name: "mismatched-gauge",
                            description: "",
                            unit: "",
                            type: .LongGauge,
                            isMonotonic: false,
                            data: GaugeData(aggregationTemporality: .cumulative, points: [wrongPoint]))
    let exporter = exporterWith([[metric]])
    let out = PrometheusExporterExtensions.writeMetricsCollection(exporter: exporter)
    XCTAssertFalse(out.contains("mismatched-gauge{"))
  }
}

#endif
