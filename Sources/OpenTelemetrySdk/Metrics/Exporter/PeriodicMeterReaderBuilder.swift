/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation

@available(*, deprecated, renamed: "PeriodicMetricReaderBuilder")
public typealias StablePeriodicMetricReaderBuilder = PeriodicMetricReaderBuilder

public class PeriodicMetricReaderBuilder {
  public private(set) var exporter: MetricExporter
  public private(set) var exporterInterval: TimeInterval = 1.0
  public private(set) var exportTimeout: TimeInterval = 30.0
  private var cardinalityLimits: [InstrumentType: Int] = [:]

  public init(exporter: MetricExporter) {
    self.exporter = exporter
  }

  public func setInterval(timeInterval: TimeInterval) -> Self {
    exporterInterval = timeInterval
    return self
  }

  public func setExportTimeout(timeInterval: TimeInterval) -> Self {
    exportTimeout = timeInterval
    return self
  }

  /// Sets the default limit for an instrument type. Pass nil or a nonpositive value to clear it.
  public func setDefaultAggregationCardinalityLimit(_ limit: Int?, for instrument: InstrumentType) -> Self {
    cardinalityLimits[instrument] = limit.flatMap { $0 > 0 ? $0 : nil }
    return self
  }

  public func build() -> PeriodicMetricReaderSdk {
    return PeriodicMetricReaderSdk(exporter: exporter,
                                         exportInterval: exporterInterval,
                                         exportTimeout: exportTimeout,
                                         cardinalityLimits: cardinalityLimits)
  }
}
