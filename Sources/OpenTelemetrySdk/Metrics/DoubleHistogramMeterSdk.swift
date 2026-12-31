//
// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
//

import Foundation
import OpenTelemetryApi

public class DoubleHistogramMeterSdk: DoubleHistogram, Instrument {
  public var instrumentDescriptor: InstrumentDescriptor
  private let storageBox: Locked<WritableMetricStorage>

  public var storage: WritableMetricStorage {
    get { storageBox.protectedValue }
    _modify { yield &storageBox.protectedValue }
  }

  init(instrumentDescriptor: InstrumentDescriptor, storage: ReferenceMetricStorage) {
    self.instrumentDescriptor = instrumentDescriptor
    storageBox = Locked(initialValue: storage)
  }

  public func record(value: Double) {
    record(value: value, attributes: [String: AttributeValue]())
  }

  public func record(value: Double, attributes: [String: OpenTelemetryApi.AttributeValue]) {
    if value < 0 {
      print("Histograms can only record non-negative values. Instrument \(instrumentDescriptor.name) has recorded a negative value.")
      return
    }
    storageBox.locking { $0.recordDouble(value: value, attributes: attributes) }
  }
}
