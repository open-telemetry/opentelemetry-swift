/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import URLSessionInstrumentation

@MainActor
enum URLSessionInstrumentationHangTest {
  static let launchArgument = "--urlSessionInstrumentationHangTest"

  static var isEnabled: Bool {
    ProcessInfo.processInfo.arguments.contains(launchArgument)
  }

  private static var instrumentation: URLSessionInstrumentation?

  static func run() {
    DispatchQueue.main.async {
      instrumentation = URLSessionInstrumentation(
        configuration: URLSessionInstrumentationConfiguration()
      )
    }
  }
}
