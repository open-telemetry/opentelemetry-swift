/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import InstrumentationSemanticConventions
import ScreenInstrumentation

/// One `app.navigation.complete` event, as the screen instrumentation reported it.
struct ReportedNavigation: Equatable, CustomStringConvertible {
  static let uikit = ScreenType.uikit.attributeValue
  static let swiftui = ScreenType.swiftui.attributeValue

  let destination: String?
  let type: String?
  let screenType: String?

  var description: String {
    "\(destination ?? "nil") \(type ?? "-") (\(screenType ?? "nil"))"
  }

  /// The navigation events of `launch`, in sequence order.
  static func events(in launch: Scenario.Launch) -> [ReportedNavigation] {
    let app = FederatedSemanticConventions.App.self
    return OTLPOutput.launch(launch).logs
      .filter { $0.record.eventName == FederatedSemanticConventions.EventName.appNavigationComplete.rawValue }
      .sorted { ($0.record.attributes.int(app.navigationSequence.rawValue) ?? 0) < ($1.record.attributes.int(app.navigationSequence.rawValue) ?? 0) }
      .map {
        ReportedNavigation(destination: $0.record.attributes.string(app.navigationDestinationName.rawValue),
                           type: $0.record.attributes.string(app.navigationType.rawValue),
                           screenType: $0.record.attributes.string(app.screenType.rawValue))
      }
  }
}
