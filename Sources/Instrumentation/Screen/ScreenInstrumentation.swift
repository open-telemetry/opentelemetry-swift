/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation

#if canImport(UIKit) && !os(watchOS)
  import UIKit
#endif

/// Reports the screens a user sees, from UIKit, SwiftUI and the app itself.
///
/// Call `install(configuration:)` once, after registering the tracer and logger providers and
/// before the first screen appears, and add `ScreenSpanProcessor` and `ScreenLogRecordProcessor`
/// to those providers so spans and log records carry `app.screen.name`.
///
/// ```swift
/// import ScreenInstrumentation
///
/// ScreenInstrumentation.install()
/// ```
///
/// UIKit screens are found by swizzling `UIViewController`, which `install` does only when
/// `ScreenInstrumentationConfiguration.uiKit` is set. SwiftUI screens report themselves through
/// the `.otelScreen` modifier, so an app that never calls `install` still reports them, with the
/// default configuration.
public enum ScreenInstrumentation {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var isInstalled = false

  /// Creates the shared `ScreenTracker` and installs UIKit tracking, or returns if already
  /// installed. Swizzling is process-wide and permanent, so only the first call takes effect.
  @MainActor
  public static func install(configuration: ScreenInstrumentationConfiguration = .init()) {
    let shouldInstall: Bool = lock.withLock {
      guard !isInstalled else { return false }
      isInstalled = true
      return true
    }
    guard shouldInstall else { return }

    let tracker = ScreenTracker(configuration: configuration)
    ScreenTrackerProvider.register(screenTracker: tracker)

    #if canImport(UIKit) && !os(watchOS)
      if let options = configuration.uiKit {
        UIViewController.installScreenTracking(handler: ViewControllerScreenHandler(options: options, screenTracker: tracker))
      }
    #endif
  }
}
