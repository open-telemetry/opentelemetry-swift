//
// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
//

import Foundation
import OpenTelemetryApi

public class ReservoirCell {
  private struct Sample {
    var attributes: [String: AttributeValue] = [:]
    var spanContext: SpanContext?
    var recordTime: UInt64 = 0
    var doubleValue: Double = 0
    var longValue: Int = 0
  }

  let clock: Clock
  private let sample = Locked(initialValue: Sample())

  var attributes: [String: AttributeValue] { sample.protectedValue.attributes }
  var spanContext: SpanContext? { sample.protectedValue.spanContext }
  var recordTime: UInt64 { sample.protectedValue.recordTime }
  var doubleValue: Double { sample.protectedValue.doubleValue }
  var longValue: Int { sample.protectedValue.longValue }

  init(clock: Clock) {
    self.clock = clock
  }

  func recordLongValue(value: Int, attributes: [String: AttributeValue]) {
    sample.locking {
      $0.longValue = value
      offerMeasurement(attributes: attributes, sample: &$0)
    }
  }

  func recordDoubleValue(value: Double, attributes: [String: AttributeValue]) {
    sample.locking {
      $0.doubleValue = value
      offerMeasurement(attributes: attributes, sample: &$0)
    }
  }

  private func offerMeasurement(attributes: [String: AttributeValue], sample: inout Sample) {
    sample.attributes = attributes
    sample.recordTime = clock.nanoTime
    let context = OpenTelemetry.instance.contextProvider.activeSpan?.context
    sample.spanContext = context?.isValid == true ? context : nil
  }

  func getAndResetLong(pointAttributes: [String: AttributeValue]) -> LongExemplarData? {
    sample.locking {
      let current = $0
      $0 = Sample()
      guard !current.attributes.isEmpty else { return nil }
      return LongExemplarData(value: current.longValue, epochNanos: current.recordTime, filteredAttributes: filtered(current.attributes, pointAttributes), spanContext: current.spanContext)
    }
  }

  func getAndResetDouble(pointAttributes: [String: AttributeValue]) -> DoubleExemplarData? {
    sample.locking {
      let current = $0
      $0 = Sample()
      guard !current.attributes.isEmpty else { return nil }
      return DoubleExemplarData(value: current.doubleValue, epochNanos: current.recordTime, filteredAttributes: filtered(current.attributes, pointAttributes), spanContext: current.spanContext)
    }
  }

  func reset() {
    sample.protectedValue = Sample()
  }

  func filtered(_ original: [String: AttributeValue], _ metricPoint: [String: AttributeValue]) -> [String: AttributeValue] {
    if metricPoint.isEmpty {
      return original
    }
    return original.filter { key, _ in
      if metricPoint[key] != nil {
        return false
      }
      return true
    }
  }
}
