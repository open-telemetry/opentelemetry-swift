//
// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
//

import Foundation
import OpenTelemetryApi

public struct LogLimits: Sendable {
  public static let defaultMaxAttributeCount = 128
  public static let defaultMaxAttributeLength = Int.max
  public let maxAttributeCount: Int
  public let maxAttributeLength: Int

  public init(maxAttributeCount: Int = Self.defaultMaxAttributeCount, maxAttributeLength: Int = Self.defaultMaxAttributeLength) {
    self.maxAttributeCount = maxAttributeCount
    self.maxAttributeLength = maxAttributeLength
  }
}

extension [String: AttributeValue] {
  mutating func setAttribute(key: String, value: AttributeValue?, logLimits: LogLimits) {
    guard let value else {
      removeValue(forKey: key)
      return
    }
    if self[key] == nil, count >= logLimits.maxAttributeCount {
      return
    }
    self[key] = value.truncated(toLength: logLimits.maxAttributeLength)
  }
}
