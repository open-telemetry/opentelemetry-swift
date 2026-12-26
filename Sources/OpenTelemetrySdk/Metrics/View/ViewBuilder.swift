//
// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
//

import Foundation
import OpenTelemetryApi

public class ViewBuilder {
  private var name: String?

  private var description: String?

  private var aggregation: Aggregation = Aggregations.defaultAggregation()

  private var processor: AttributeProcessor = NoopAttributeProcessor.noop
  private var aggregationCardinalityLimit: Int?

  public func withName(name: String) -> Self {
    self.name = name
    return self
  }

  public func withDescription(description: String) -> Self {
    self.description = description
    return self
  }

  public func withAggregation(aggregation: Aggregation) -> Self {
    self.aggregation = aggregation
    return self
  }

  public func withAttributeProcessor(processor: AttributeProcessor) -> Self {
    self.processor = processor
    return self
  }

  public func addAttributeFilter(keyFilter: @escaping (String) -> Bool) -> Self {
    addAttributeProcessor(processor: SimpleAttributeProcessor.filterByKeyName(nameFilter: keyFilter))
  }

  public func addAttributeProcessor(processor: AttributeProcessor) -> Self {
    self.processor = self.processor.then(other: processor)
    return self
  }

  /// Sets the stream cardinality limit. Synchronous cumulative overflow can add one point.
  /// Pass nil or a nonpositive value to use the reader default.
  public func withAggregationCardinalityLimit(_ limit: Int?) -> Self {
    aggregationCardinalityLimit = limit.flatMap { $0 > 0 ? $0 : nil }
    return self
  }

  public func build() -> View {
    return View(
      name: name,
      description: description,
      aggregation: aggregation,
      attributeProcessor: processor,
      aggregationCardinalityLimit: aggregationCardinalityLimit
    )
  }
}
