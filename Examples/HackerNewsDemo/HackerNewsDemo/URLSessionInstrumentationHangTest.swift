/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import URLSessionInstrumentation

@MainActor
enum URLSessionInstrumentationHangTest {
  static let launchArgument = "--urlSessionInstrumentationHangTest"
  private static let completionMarkerName = "url-session-instrumentation-setup-complete"

  static var isEnabled: Bool {
    ProcessInfo.processInfo.arguments.contains(launchArgument)
  }

  private static var instrumentation: URLSessionInstrumentation?

  static func run() {
    DispatchQueue.main.async {
      instrumentation = URLSessionInstrumentation(
        configuration: URLSessionInstrumentationConfiguration()
      )
      writeCompletionMarker()
    }
  }

  private static func writeCompletionMarker() {
    guard let documentsDirectory = FileManager.default.urls(
      for: .documentDirectory,
      in: .userDomainMask
    ).first else {
      return
    }

    let markerURL = documentsDirectory.appendingPathComponent(completionMarkerName)
    try? Data().write(to: markerURL, options: .atomic)
  }
}
