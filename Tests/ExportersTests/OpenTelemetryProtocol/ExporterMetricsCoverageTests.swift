/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
import OpenTelemetryApi
@testable import OpenTelemetryProtocolExporterCommon
import OpenTelemetryProtocolExporterHttp
@testable import OpenTelemetrySdk
import SharedTestUtils
import XCTest

final class ExporterMetricsCoverageTests: XCTestCase {
  private final class CapturingMetricExporter: MetricExporter {
    private let capturedMetrics = Locked(initialValue: [MetricData]())

    var captured: [MetricData] {
      capturedMetrics.locking { $0 }
    }

    func export(metrics: [MetricData]) -> ExportResult {
      capturedMetrics.locking { $0.append(contentsOf: metrics) }
      return .success
    }
    func flush() -> ExportResult { .success }
    func shutdown() -> ExportResult { .success }
    func getAggregationTemporality(for instrument: InstrumentType) -> AggregationTemporality {
      .cumulative
    }
  }

  private func makeProvider(_ exporter: CapturingMetricExporter) -> MeterProviderSdk {
    MeterProviderSdk.builder()
      .registerMetricReader(
        reader: PeriodicMetricReaderBuilder(exporter: exporter)
          .setInterval(timeInterval: 0.1)
          .build()
      )
      .registerView(
        selector: InstrumentSelector.builder().setInstrument(name: ".*").build(),
        view: View.builder().build()
      )
      .build()
  }

  func testTransporterTypeRawValues() {
    XCTAssertEqual(ExporterMetrics.TransporterType.grpc.rawValue, "grpc")
    XCTAssertEqual(ExporterMetrics.TransporterType.protoBuf.rawValue, "http")
    XCTAssertEqual(ExporterMetrics.TransporterType.httpJson.rawValue, "http-json")
  }

  func testAttributeKeysAreConstants() {
    XCTAssertEqual(ExporterMetrics.ATTRIBUTE_KEY_TYPE, "type")
    XCTAssertEqual(ExporterMetrics.ATTRIBUTE_KEY_SUCCESS, "success")
  }

  func testInitializerSetsUpCounters() {
    let exporter = CapturingMetricExporter()
    let provider = makeProvider(exporter)
    let metrics = ExporterMetrics(type: "span",
                                  meterProvider: provider,
                                  exporterName: "otlp",
                                  transportName: .grpc)
    XCTAssertNotNil(metrics)
  }

  func testAddSeenSuccessFailedEmitCounters() throws {
    let exporter = CapturingMetricExporter()
    let provider = makeProvider(exporter)
    let metrics = ExporterMetrics(type: "span",
                                  meterProvider: provider,
                                  exporterName: "otlp",
                                  transportName: .protoBuf)

    metrics.addSeen(value: 2)
    metrics.addSeen(value: 3)
    metrics.addSuccess(value: 4)
    metrics.addFailed(value: 1)

    // Force a flush so the reader produces MetricData.
    XCTAssertEqual(provider.forceFlush(), .success)

    let seenMetrics = exporter.captured.filter { $0.name == "otlp.exporter.seen" }
    let exportedMetrics = exporter.captured.filter { $0.name == "otlp.exporter.exported" }
    XCTAssertFalse(seenMetrics.isEmpty)
    XCTAssertFalse(exportedMetrics.isEmpty)

    // Seen counter should total 5 across attribute set(s).
    let seenSum = seenMetrics.flatMap { $0.data.points }
      .compactMap { ($0 as? LongPointData)?.value }
      .reduce(0, +)
    XCTAssertEqual(seenSum, 5)
  }

  func testMakeExporterMetricFactoryProducesInstance() {
    let exporter = CapturingMetricExporter()
    let provider = makeProvider(exporter)
    let m = ExporterMetrics.makeExporterMetric(type: "log",
                                               meterProvider: provider,
                                               exporterName: "otlp",
                                               transportName: .httpJson)
    XCTAssertNotNil(m)
    m.addSeen(value: 7)
    m.addSuccess(value: 7)
  }

  func testLateHTTPCompletionsDoNotRecordAnotherOutcome() throws {
    let collector = CapturingMetricExporter()
    let provider = makeProvider(collector)
    defer { _ = provider.shutdown() }
    let client = DeferredHTTPClient()
    let config = OtlpConfiguration(timeout: 0)
    let endpoint = URL(string: "http://localhost")!
    let traces = OtlpHttpTraceExporter(endpoint: endpoint, config: config, meterProvider: provider, httpClient: client)
    let logs = OtlpHttpLogExporter(endpoint: endpoint, config: config, meterProvider: provider, httpClient: client)
    let metrics = OtlpHttpMetricExporter(endpoint: endpoint, config: config, meterProvider: provider, httpClient: client)
    let attempts: [(export: () -> Bool, flush: () -> Bool)] = [
      ({ traces.export(spans: [TelemetryFixtures.spanData()]) == .success }, { traces.flush() == .success }),
      ({ logs.export(logRecords: [TelemetryFixtures.logRecord()]) == .success }, { logs.flush() == .success }),
      ({ metrics.export(metrics: [TelemetryFixtures.metricData()]) == .success }, { metrics.flush() == .success }),
    ]
    let response = HTTPURLResponse(url: endpoint, statusCode: 200, httpVersion: nil, headerFields: nil)!
    for attempt in attempts {
      XCTAssertFalse(attempt.export())
      try client.complete(.failure(URLError(.timedOut))) // Requeues the item.
      XCTAssertFalse(attempt.flush())
      try client.complete(.success(response)) // Removes the item from the pending queue.
      XCTAssertTrue(attempt.flush())
    }

    XCTAssertEqual(provider.forceFlush(), .success)
    let exported = try XCTUnwrap(collector.captured.last { $0.name == "otlp.exporter.exported" })
    let points = exported.data.points.compactMap { $0 as? LongPointData }
    let failed = points.filter { $0.attributes["success"] == .bool(false) }
    let succeeded = points.filter { $0.attributes["success"] == .bool(true) }
    XCTAssertEqual(failed.reduce(0) { $0 + $1.value }, 6)
    XCTAssertEqual(succeeded.reduce(0) { $0 + $1.value }, 0)
  }

  func testFlushAttemptsAreCountedAsSeen() throws {
    let collector = CapturingMetricExporter()
    let provider = makeProvider(collector)
    defer { _ = provider.shutdown() }
    let client = DeferredHTTPClient()
    let endpoint = URL(string: "http://localhost")!
    let exporter = OtlpHttpTraceExporter(endpoint: endpoint, config: OtlpConfiguration(timeout: 0), meterProvider: provider, httpClient: client)

    XCTAssertEqual(exporter.export(spans: [TelemetryFixtures.spanData()]), .failure)
    try client.complete(.failure(URLError(.timedOut)))
    XCTAssertEqual(exporter.flush(), .failure)

    XCTAssertEqual(provider.forceFlush(), .success)
    func total(_ name: String) -> Int {
      (collector.captured.last { $0.name == name }?.data.points ?? [])
        .compactMap { ($0 as? LongPointData)?.value }.reduce(0, +)
    }
    XCTAssertEqual(total("otlp.exporter.seen"), 2)
    XCTAssertEqual(total("otlp.exporter.exported"), 2)
  }

  func testTimelySuccessRecordsOneSuccessfulOutcome() throws {
    let collector = CapturingMetricExporter()
    let provider = makeProvider(collector)
    defer { _ = provider.shutdown() }
    let endpoint = try XCTUnwrap(URL(string: "http://localhost"))
    let exporter = OtlpHttpTraceExporter(endpoint: endpoint, config: OtlpConfiguration(), meterProvider: provider, httpClient: ImmediateHTTPClient())

    XCTAssertEqual(exporter.export(spans: [TelemetryFixtures.spanData()]), .success)

    XCTAssertEqual(provider.forceFlush(), .success)
    let seen = try XCTUnwrap(collector.captured.last { $0.name == "otlp.exporter.seen" })
    XCTAssertEqual(seen.data.points.compactMap { ($0 as? LongPointData)?.value }.reduce(0, +), 1)
    let exported = try XCTUnwrap(collector.captured.last { $0.name == "otlp.exporter.exported" })
    let points = exported.data.points.compactMap { $0 as? LongPointData }
    let failed = points.filter { $0.attributes["success"] == .bool(false) }
    let succeeded = points.filter { $0.attributes["success"] == .bool(true) }
    XCTAssertEqual(succeeded.reduce(0) { $0 + $1.value }, 1)
    XCTAssertEqual(failed.reduce(0) { $0 + $1.value }, 0)
  }

  private final class DeferredHTTPClient: HTTPClient {
    private var completion: ((Result<HTTPURLResponse, Error>) -> Void)?

    func send(request: URLRequest, completion: @escaping (Result<HTTPURLResponse, Error>) -> Void) {
      self.completion = completion
    }

    func complete(_ result: Result<HTTPURLResponse, Error>) throws {
      let callback = try XCTUnwrap(completion)
      completion = nil
      callback(result)
    }

    func send(request: URLRequest) async throws -> HTTPURLResponse {
      throw URLError(.unsupportedURL)
    }
  }

  private final class ImmediateHTTPClient: HTTPClient {
    func send(request: URLRequest, completion: @escaping (Result<HTTPURLResponse, Error>) -> Void) {
      completion(.success(HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!))
    }

    func send(request: URLRequest) async throws -> HTTPURLResponse {
      throw URLError(.unsupportedURL)
    }
  }
}
