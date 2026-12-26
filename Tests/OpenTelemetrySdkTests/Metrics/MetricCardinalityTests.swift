//
// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
//

import OpenTelemetryApi
import OpenTelemetrySdk
import XCTest

final class MetricCardinalityTests: XCTestCase {
  private let overflow: [String: AttributeValue] = ["otel.metric.overflow": .bool(true)]

  func testViewLimitPreservesCumulativeSeriesAndCountsFilteredMeasurementsOnce() {
    let exporter = CardinalityExporter(temporality: .cumulative)
    let view = View.builder()
      .withAggregationCardinalityLimit(2)
      .addAttributeFilter { $0 == "id" }
      .build()
    let provider = makeProvider(exporter: exporter, view: view, readerLimit: 1)
    let counter = provider.meterBuilder(name: "test").build().counterBuilder(name: "counter").build()

    counter.add(value: 1, attributes: ["id": .int(1), "ignored": .int(1)])
    counter.add(value: 2, attributes: ["id": .int(1), "ignored": .int(2)])
    counter.add(value: 4, attributes: ["id": .int(2)])

    XCTAssertEqual(collect(provider, exporter), [["id": .int(1)]: 3, ["id": .int(2)]: 4])

    counter.add(value: 8, attributes: ["id": .int(3)])
    counter.add(value: 16, attributes: ["id": .int(3), "ignored": .int(3)])
    counter.add(value: 32, attributes: ["id": .int(4)])
    counter.add(value: 64, attributes: ["id": .int(2)])

    let expected: [[String: AttributeValue]: Int] = [["id": .int(1)]: 3, ["id": .int(2)]: 68, overflow: 56]
    XCTAssertEqual(collect(provider, exporter), expected)
    XCTAssertEqual(collect(provider, exporter), expected)
  }

  func testUnmatchedViewUsesReaderLimitAndDeltaResetsCapacity() {
    let exporter = CardinalityExporter(temporality: .delta)
    let provider = makeProvider(exporter: exporter, view: View.builder().withAggregationCardinalityLimit(9).build(),
                                viewName: "^other$", readerLimit: 2)
    let counter = provider.meterBuilder(name: "test").build().counterBuilder(name: "counter").build()

    counter.add(value: 3, attributes: ["id": .int(1)])
    counter.add(value: 5, attributes: ["id": .int(2)])
    XCTAssertEqual(collect(provider, exporter), [["id": .int(1)]: 3, ["id": .int(2)]: 5])

    counter.add(value: 7, attributes: ["id": .int(1)])
    counter.add(value: 11, attributes: ["id": .int(2)])
    counter.add(value: 13, attributes: ["id": .int(3)])
    counter.add(value: 17, attributes: ["id": .int(2)])
    XCTAssertEqual(collect(provider, exporter), [["id": .int(1)]: 7, overflow: 41])

    counter.add(value: 19, attributes: ["id": .int(3)])
    XCTAssertEqual(collect(provider, exporter), [["id": .int(3)]: 19])
  }

  func testUnsetLimitsUseSDKDefault() {
    let exporter = CardinalityExporter(temporality: .cumulative)
    let provider = makeProvider(exporter: exporter)
    let counter = provider.meterBuilder(name: "test").build().counterBuilder(name: "counter").build()

    for id in 0 ..< 2_000 {
      counter.add(value: 1, attributes: ["id": .int(id)])
    }
    var points = collect(provider, exporter)
    XCTAssertEqual(points.count, 2_000)
    XCTAssertNil(points[overflow])

    counter.add(value: 2, attributes: ["id": .int(2_000)])
    points = collect(provider, exporter)
    XCTAssertEqual(points.count, 2_001)
    XCTAssertEqual(points[overflow], 2)
    XCTAssertEqual(points.values.reduce(0, +), 2_002)
  }

  func testObservableCounterPrefersFirstAttributesAndAggregatesOverflowEachCallback() {
    let exporter = CardinalityExporter(temporality: .cumulative)
    let view = View.builder().withAggregationCardinalityLimit(2).addAttributeFilter { $0 == "id" }.build()
    let provider = makeProvider(exporter: exporter, view: view)
    let meter = provider.meterBuilder(name: "test").build()
    var useSecondCallback = false
    let instrument = meter.counterBuilder(name: "counter").buildWithCallback { measurement in
      if useSecondCallback {
        measurement.record(value: 9, attributes: ["id": .int(3)])
      } else {
        measurement.record(value: 2, attributes: ["id": .int(1), "ignored": .int(1)])
        measurement.record(value: 3, attributes: ["id": .int(1), "ignored": .int(2)])
        measurement.record(value: 7, attributes: ["id": .int(2)])
        measurement.record(value: 8, attributes: ["id": .int(3)])
      }
    }
    withExtendedLifetime(instrument) {
      XCTAssertEqual(collect(provider, exporter), [["id": .int(1)]: 5, overflow: 15])
      useSecondCallback = true
      XCTAssertEqual(collect(provider, exporter), [["id": .int(3)]: 9])
    }
  }

  func testObservableDeltaUsesPreviousOverflowAggregate() {
    let exporter = CardinalityExporter(temporality: .delta)
    let provider = makeProvider(exporter: exporter, view: View.builder().withAggregationCardinalityLimit(2).build())
    let meter = provider.meterBuilder(name: "test").build()
    var increment = 0
    let instrument = meter.counterBuilder(name: "counter").buildWithCallback { measurement in
      measurement.record(value: 10 + increment, attributes: ["id": .int(1)])
      measurement.record(value: 20 + increment, attributes: ["id": .int(2)])
      measurement.record(value: 30 + increment, attributes: ["id": .int(3)])
    }
    withExtendedLifetime(instrument) {
      XCTAssertEqual(collect(provider, exporter), [["id": .int(1)]: 10, overflow: 50])
      increment = 2
      XCTAssertEqual(collect(provider, exporter), [["id": .int(1)]: 2, overflow: 4])
    }
  }

  private func makeProvider(exporter: CardinalityExporter, view: View? = nil,
                            viewName: String = ".*", readerLimit: Int? = nil) -> MeterProviderSdk {
    let reader = PeriodicMetricReaderBuilder(exporter: exporter)
      .setInterval(timeInterval: 3_600)
      .setDefaultAggregationCardinalityLimit(readerLimit, for: .counter)
      .build()
    let builder = MeterProviderSdk.builder().registerMetricReader(reader: reader).setExemplarFilter(exemplarFilter: AlwaysOffFilter())
    if let view {
      builder.registerView(selector: InstrumentSelector.builder().setInstrument(name: viewName).build(), view: view)
    }
    return builder.build()
  }

  private func collect(_ provider: MeterProviderSdk, _ exporter: CardinalityExporter,
                       file: StaticString = #filePath, line: UInt = #line) -> [[String: AttributeValue]: Int] {
    XCTAssertEqual(provider.forceFlush(), .success, file: file, line: line)
    let metrics = exporter.metrics.filter { $0.name == "counter" }
    XCTAssertEqual(metrics.count, 1, file: file, line: line)
    var values: [[String: AttributeValue]: Int] = [:]
    for point in metrics.flatMap({ $0.data.points }) {
      guard let point = point as? LongPointData else {
        XCTFail("Expected a long point", file: file, line: line)
        continue
      }
      XCTAssertNil(values.updateValue(point.value, forKey: point.attributes), file: file, line: line)
    }
    return values
  }
}

private final class CardinalityExporter: MetricExporter, @unchecked Sendable {
  private let temporality: AggregationTemporality
  private(set) var metrics: [MetricData] = []

  init(temporality: AggregationTemporality) {
    self.temporality = temporality
  }

  func export(metrics: [MetricData]) -> ExportResult {
    self.metrics = metrics
    return .success
  }

  func flush() -> ExportResult { .success }

  func shutdown() -> ExportResult { .success }

  func getAggregationTemporality(for instrument: InstrumentType) -> AggregationTemporality {
    temporality
  }
}
