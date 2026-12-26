/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation

@available(*, deprecated, renamed: "ViewRegistry")
public typealias StableViewRegistry = ViewRegistry

public class ViewRegistry {
  private var instrumentDefaultRegisteredView = [InstrumentType: RegisteredView]()
  private var registeredViews = [RegisteredView]()

  init(aggregationSelector: DefaultAggregationSelector, registeredViews: [RegisteredView]) {
    for type in InstrumentType.allCases {
      instrumentDefaultRegisteredView[type] = RegisteredView(
        selector: InstrumentSelector
          .builder()
          .setInstrument(name: ".*")
          .build(),
        view: View
          .builder()
          .withAggregation(
            aggregation: aggregationSelector.getDefaultAggregation(for: type)
          )
          .build(),
        attributeProcessor: NoopAttributeProcessor.noop
      )
    }
    self.registeredViews = registeredViews
  }

  public func findViews(descriptor: InstrumentDescriptor, meterScope: InstrumentationScopeInfo) -> [RegisteredView] {
    let matches = registeredViews.filter { view in
      if let instrumentType = view.selector.instrumentType, descriptor.type != instrumentType {
        return false
      }

      if let instrumentName = view.selector.instrumentName, descriptor.name.range(of: instrumentName, options: .regularExpression) == nil {
        return false
      }
      if let meterName = view.selector.meterName, meterName != meterScope.name {
        return false
      }

      if let meterVersion = view.selector.meterVersion, meterVersion != meterScope.version {
        return false
      }

      if let meterSchema = view.selector.meterSchemaUrl, meterSchema != meterScope.schemaUrl {
        return false
      }

      return true
    }
    if matches.isEmpty, let defaultView = instrumentDefaultRegisteredView[descriptor.type] {
      return [defaultView]
    }
    return matches
  }
}
