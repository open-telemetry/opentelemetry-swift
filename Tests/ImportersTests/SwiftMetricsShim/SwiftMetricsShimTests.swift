/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

#if SwiftObservabilityAPIBridges

@testable import OpenTelemetryApi
@testable import OpenTelemetrySdk
@testable import CoreMetrics
@testable import SwiftMetricsShim
import XCTest

final class MetricExporterMock: MetricExporter, @unchecked Sendable {
  func flush() -> OpenTelemetrySdk.ExportResult {
    .success
  }

  func shutdown() -> OpenTelemetrySdk.ExportResult {
    .success
  }

  func getAggregationTemporality(for instrument: OpenTelemetrySdk.InstrumentType) -> OpenTelemetrySdk.AggregationTemporality {
    return AggregationTemporality.cumulative
  }

  let onExport: ([MetricData]) -> ExportResult
  init(onExport: @escaping ([MetricData]) -> ExportResult) {
    self.onExport = onExport
  }

  func export(metrics: [MetricData]) -> ExportResult {
    return onExport(metrics)
  }
}

class SwiftMetricsShimTests: XCTestCase {
  var mockExporter: MetricExporterMock! = nil
  let provider: MeterSdk! = nil
  var stableMetrics = [MetricData]()
  var metrics: OpenTelemetrySwiftMetrics! = nil
  var metricsExportExpectation: XCTestExpectation! = nil
  override func setUp() {
    super.setUp()
    metricsExportExpectation = expectation(description: "metrics exported")

    var reader: PeriodicMetricReaderSdk! = nil
    stableMetrics = [MetricData]()
    mockExporter = MetricExporterMock { metrics in
      self.stableMetrics = metrics
      self.metricsExportExpectation.fulfill()
      _ = reader.shutdown()
      return .success
    }

    reader = PeriodicMetricReaderSdk(
      exporter: mockExporter,
      exportInterval: 0.5
    )

    let provider = MeterProviderSdk.builder()
      .registerView(
        selector: InstrumentSelector.builder().setInstrument(name: ".*").build(),
        view: View.builder().build()
      )
      .registerMetricReader(
        reader: reader
      )
      .build()

    metrics = .init(meter: provider.meterBuilder(name: "meter").build())
    MetricsSystem.bootstrapInternal(metrics)
  }

  // MARK: - Test Lifecycle

  func testDestroy() {
    let handler = metrics.makeCounter(label: "my_label", dimensions: [])
    XCTAssertEqual(metrics.metrics.count, 1)
    handler.increment(by: 1)
    wait(for: [metricsExportExpectation], timeout: 10)
    metrics.destroyCounter(handler)
    XCTAssertEqual(metrics.metrics.count, 0)
  }

  // MARK: - Test Metric: Counter

  func testCounter() throws {
    let counter = Counter(label: "my_counter")
    counter.increment()

    wait(for: [metricsExportExpectation], timeout: 10)

    let metric = stableMetrics[0]
    let data = try XCTUnwrap(metric.data.points.last as? LongPointData)
    XCTAssertEqual(metric.name, "my_counter")
    XCTAssertEqual(metric.type, .LongSum)
    XCTAssertEqual(data.value, 1)
    XCTAssertNil(data.attributes["label_one"])
  }

  func testCounter_withLabels() throws {
    let counter = Counter(label: "my_counter", dimensions: [("label_one", "value")])
    counter.increment(by: 5)

    wait(for: [metricsExportExpectation], timeout: 10)

    let metric = stableMetrics[0]
    let data = try XCTUnwrap(metric.data.points.last as? LongPointData)
    XCTAssertEqual(metric.name, "my_counter")
    XCTAssertEqual(metric.type, .LongSum)
    XCTAssertEqual(data.value, 5)
    XCTAssertEqual(data.attributes["label_one"]?.description, "value")
  }

  func testCounter_sameLabelDifferentDimensions() throws {
    let counterA = metrics.makeCounter(label: "requests", dimensions: [("env", "a")])
    let counterB = metrics.makeCounter(label: "requests", dimensions: [("env", "b")])
    counterA.increment(by: 1)
    counterB.increment(by: 1)

    XCTAssertEqual(metrics.metrics.count, 2)

    wait(for: [metricsExportExpectation], timeout: 10)

    let dataPoints = stableMetrics.first { $0.name == "requests" }?.data.points.compactMap { $0 as? LongPointData }
    let valueForEnv: (_ env: String) -> Int? = { env in
      dataPoints?.first { $0.attributes["env"]?.description == env }?.value
    }
    XCTAssertEqual(valueForEnv("a"), 1)
    XCTAssertEqual(valueForEnv("b"), 1)
  }

  // MARK: - Test Metric: Gauge

  func testGauge() throws {
    let gauge = Gauge(label: "my_gauge")
    gauge.record(100)

    wait(for: [metricsExportExpectation], timeout: 10)

    let metric = stableMetrics[0]
    let data = try XCTUnwrap(metric.data.points.last as? DoublePointData)
    XCTAssertEqual(metric.name, "my_gauge")
    XCTAssertEqual(metric.type, .DoubleGauge)
    XCTAssertEqual(data.value, 100)
    XCTAssertNil(data.attributes["label_one"])
  }

  // MARK: - Test Metric: Histogram

  func testHistogram() throws {
    let histogram = Gauge(label: "my_histogram", dimensions: [], aggregate: true)
    histogram.record(100)

    wait(for: [metricsExportExpectation], timeout: 10)

    let metric = stableMetrics[0]
    let data = try XCTUnwrap(metric.data.points.last as? HistogramPointData)
    XCTAssertEqual(metric.name, "my_histogram")
    XCTAssertEqual(metric.type, .Histogram)
//    XCTAssertEqual(/*data*/., 100)
    XCTAssertNil(data.attributes["label_one"])
  }

  // MARK: - Test Metric: Summary

  func testSummary() throws {
    let timer = CoreMetrics.Timer(label: "my_timer")
    timer.recordSeconds(1)

    wait(for: [metricsExportExpectation], timeout: 10)

    let metric = stableMetrics[0]
    let data = try XCTUnwrap(metric.data.points.last as? DoublePointData)
    XCTAssertEqual(metric.name, "my_timer")
    XCTAssertEqual(metric.type, .DoubleSum)
    XCTAssertEqual(metric.unit, "ns")
    XCTAssertEqual(data.value, 1000000000)
    XCTAssertNil(data.attributes["label_one"])
  }

  // MARK: - Test Concurrency

  func testConcurrency() throws {
    DispatchQueue.concurrentPerform(iterations: 5) { _ in
      let counter = Counter(label: "my_counter")
      counter.increment()
    }

    wait(for: [metricsExportExpectation], timeout: 10)

    let metric = stableMetrics[0]
    let data = try XCTUnwrap(metric.data.points.last as? LongPointData)
    XCTAssertEqual(metric.name, "my_counter")
    XCTAssertEqual(metric.type, .LongSum)
    XCTAssertEqual(data.value, 5)
    XCTAssertNil(data.attributes["label_one"])
  }
}

#endif
