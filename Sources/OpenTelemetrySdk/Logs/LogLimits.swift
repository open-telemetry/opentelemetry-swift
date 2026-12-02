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
    switch value {
    case let .string(string):
      self[key] = .string(String(string.prefix(logLimits.maxAttributeLength)))
    case let .array(array):
      self[key] = .array(AttributeArray(values: array.values.map {
        guard case let .string(string) = $0 else { return $0 }
        return .string(String(string.prefix(logLimits.maxAttributeLength)))
      }))
    default:
      self[key] = value
    }
  }
}
