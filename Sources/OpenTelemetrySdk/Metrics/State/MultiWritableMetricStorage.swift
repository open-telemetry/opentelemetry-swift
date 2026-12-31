//
// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
//

import Foundation
import OpenTelemetryApi

class MultiWritableMetricStorage: ReferenceMetricStorage {
  let storages: [ReferenceMetricStorage]

  init(storages: [ReferenceMetricStorage]) {
    self.storages = storages
  }

  func recordLong(value: Int, attributes: [String: OpenTelemetryApi.AttributeValue]) {
    for storage in storages {
      storage.recordLong(value: value, attributes: attributes)
    }
  }

  func recordDouble(value: Double, attributes: [String: OpenTelemetryApi.AttributeValue]) {
    for storage in storages {
      storage.recordDouble(value: value, attributes: attributes)
    }
  }
}
