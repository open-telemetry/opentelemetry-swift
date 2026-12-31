//
// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
//

import Foundation
import OpenTelemetryApi

public class LongGaugeSdk: LongGauge, Instrument {
  public var instrumentDescriptor: InstrumentDescriptor
  private let storage: ReferenceMetricStorage

  init(descriptor: InstrumentDescriptor, storage: ReferenceMetricStorage) {
    self.storage = storage
    instrumentDescriptor = descriptor
  }

  public func record(value: Int) {
    record(value: value, attributes: [String: AttributeValue]())
  }

  public func record(value: Int, attributes: [String: OpenTelemetryApi.AttributeValue]) {
    storage.recordLong(value: value, attributes: attributes)
  }
}
