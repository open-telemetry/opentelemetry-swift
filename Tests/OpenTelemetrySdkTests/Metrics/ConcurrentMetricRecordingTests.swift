//
// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
//

import Foundation
import OpenTelemetryApi
@testable import OpenTelemetrySdk
import XCTest

final class ConcurrentMetricRecordingTests: XCTestCase {
  private final class Reader: MetricReader, Sendable {
    private let producer = Locked<MetricProducer?>(initialValue: nil)
    private let temporality: AggregationTemporality

    init(temporality: AggregationTemporality) {
      self.temporality = temporality
    }

    func register(registration: CollectionRegistration) {
      producer.protectedValue = registration as? MetricProducer
    }

    func collect() -> [MetricData] {
      producer.protectedValue?.collectAllMetrics() ?? []
    }

    func getAggregationTemporality(for instrument: InstrumentType) -> AggregationTemporality {
      temporality
    }

    func getDefaultAggregation(for instrument: InstrumentType) -> Aggregation {
      Aggregations.defaultAggregation()
    }

    func forceFlush() -> ExportResult { .success }
    func shutdown() -> ExportResult { .success }
  }

  // The test deliberately shares the same SDK instruments across callers.
  private final class Instruments: @unchecked Sendable {
    let counter: LongCounterSdk
    let upDown: LongUpDownCounterSdk
    let histogram: DoubleHistogramMeterSdk

    init(meter: MeterSdk) {
      counter = meter.counterBuilder(name: "counter").build()
      upDown = meter.upDownCounterBuilder(name: "updown").build()
      histogram = meter.histogramBuilder(name: "histogram").build()
    }
  }

  func testConcurrentRecordingAndDeltaCollection() {
    let reader = Reader(temporality: .delta)
    let provider = MeterProviderSdk.builder()
      .registerMetricReader(reader: reader)
      .registerView(selector: InstrumentSelectorBuilder().build(), view: View.builder().build())
      .build()
    let instruments = Instruments(meter: provider.meterBuilder(name: "concurrency").build())
    let workers = 8
    let iterations = 500

    // Only one collector calls the reader, as a periodic reader would.
    let batches = Locked<[[MetricData]]>(initialValue: [])
    DispatchQueue.concurrentPerform(iterations: workers + 1) { worker in
      if worker == workers {
        for _ in 0 ..< iterations {
          let batch = reader.collect()
          batches.locking { $0.append(batch) }
        }
      } else {
        let attributes: [String: AttributeValue] = ["worker": .int(worker)]
        for _ in 0 ..< iterations {
          instruments.counter.add(value: 1, attributes: attributes)
          instruments.upDown.add(value: worker + 1, attributes: attributes)
          instruments.histogram.record(value: Double(worker + 1), attributes: attributes)
        }
      }
    }
    let finalBatch = reader.collect()
    batches.locking { $0.append(finalBatch) }

    var counters = [Int: Int]()
    var upDowns = [Int: Int]()
    var histogramCounts = [Int: UInt64]()
    var histogramSums = [Int: Double]()
    for metric in batches.protectedValue.joined() {
      for point in metric.data.points {
        guard case let .int(worker)? = point.attributes["worker"] else {
          XCTFail("Missing worker attribute")
          continue
        }
        switch metric.name {
        case "counter":
          counters[worker, default: 0] += (point as! LongPointData).value
        case "updown":
          upDowns[worker, default: 0] += (point as! LongPointData).value
        case "histogram":
          let histogram = point as! HistogramPointData
          histogramCounts[worker, default: 0] += histogram.count
          histogramSums[worker, default: 0] += histogram.sum
          for exemplar in point.exemplars {
            XCTAssertEqual((exemplar as? DoubleExemplarData)?.value, Double(worker + 1))
          }
        default:
          XCTFail("Unexpected metric: \(metric.name)")
        }
      }
    }
    for worker in 0 ..< workers {
      XCTAssertEqual(counters[worker], iterations)
      XCTAssertEqual(upDowns[worker], iterations * (worker + 1))
      XCTAssertEqual(histogramCounts[worker], UInt64(iterations))
      XCTAssertEqual(histogramSums[worker], Double(iterations * (worker + 1)))
    }
  }

  func testOverwrittenExemplarDoesNotKeepOldTraceContext() {
    let clock = TestClock()
    let cell = ReservoirCell(clock: clock)
    let provider = TracerProviderSdk()
    let tracer = provider.get(instrumentationName: "exemplars", instrumentationVersion: nil)
    let span = tracer.spanBuilder(spanName: "sample").startSpan()
    defer { span.end() }

    OpenTelemetry.instance.contextProvider.withActiveSpan(span) {
      cell.recordLongValue(value: 1, attributes: ["measurement": .int(1)])
    }
    XCTAssertEqual(cell.spanContext, span.context)

    clock.advanceNanos(100)
    cell.recordLongValue(value: 2, attributes: ["measurement": .int(2)])
    let result = cell.getAndResetLong(pointAttributes: [:])
    XCTAssertEqual(result?.value, 2)
    XCTAssertEqual(result?.filteredAttributes, ["measurement": .int(2)])
    XCTAssertEqual(result?.epochNanos, clock.nanoTime)
    XCTAssertNil(result?.spanContext)
  }

  func testReservoirConcurrentOfferAndCollectionKeepsSampleCoherent() {
    let reservoir = Locked(initialValue: FixedSizedExemplarReservoir(
      clock: MillisClock(), size: 1,
      reservoirCellSelector: ReservoirCellSelectorMock(),
      mapAndResetCell: { cell, attributes in cell.getAndResetLong(pointAttributes: attributes) }
    ))
    // Only the immutable reservoir reference is read through the wrapper. The
    // test intentionally calls the underlying methods without a surrounding lock.
    let results = Locked<[LongExemplarData]>(initialValue: [])
    DispatchQueue.concurrentPerform(iterations: 9) { worker in
      let shared = reservoir.protectedValue
      if worker == 8 {
        for _ in 0 ..< 1000 {
          let samples = shared.collectAndReset(attribute: [:]).compactMap { $0 as? LongExemplarData }
          results.locking { $0.append(contentsOf: samples) }
        }
      } else {
        for index in 0 ..< 1000 {
          let value = worker * 1000 + index + 1
          shared.offerLongMeasurement(value: value, attributes: ["measurement": .int(value)])
        }
      }
    }
    let lastSamples = reservoir.protectedValue.collectAndReset(attribute: [:]).compactMap { $0 as? LongExemplarData }
    results.locking { $0.append(contentsOf: lastSamples) }
    XCTAssertFalse(results.protectedValue.isEmpty)
    for sample in results.protectedValue {
      XCTAssertEqual(sample.filteredAttributes["measurement"], .int(sample.value))
      XCTAssertGreaterThan(sample.epochNanos, 0)
    }
    XCTAssertTrue(reservoir.protectedValue.collectAndReset(attribute: [:]).isEmpty)
  }
}
