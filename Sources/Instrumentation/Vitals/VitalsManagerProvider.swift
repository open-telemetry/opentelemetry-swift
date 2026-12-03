/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation

/// Thread-safe access to the one `VitalsManager` the process shares.
///
/// ```swift
/// VitalsManagerProvider.register(vitalsManager: VitalsManager(configuration: VitalsConfig(battery: false)))
/// ```
public enum VitalsManagerProvider {
  nonisolated(unsafe) private static var _instance: VitalsManager?
  private static let lock = NSLock()

  /// Registers `vitalsManager` as the shared manager, replacing any earlier one.
  public static func register(vitalsManager: VitalsManager) {
    lock.withLock { _instance = vitalsManager }
  }

  /// Returns the shared manager, creating a default one on first use.
  public static func getInstance() -> VitalsManager {
    lock.withLock {
      if let instance = _instance { return instance }
      let instance = VitalsManager()
      _instance = instance
      return instance
    }
  }
}
