/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation

/// Thread-safe access to the one `UserManager` the process shares.
///
/// ```swift
/// UserManagerProvider.getInstance().setUserHashRaw([accountId, email])
/// ```
public enum UserManagerProvider {
  nonisolated(unsafe) private static var _instance: UserManager?
  private static let lock = NSLock()

  /// Registers `userManager` as the shared manager, replacing any earlier one.
  public static func register(userManager: UserManager) {
    lock.withLock { _instance = userManager }
  }

  /// Returns the shared manager, creating a default one on first use.
  public static func getInstance() -> UserManager {
    lock.withLock {
      if let instance = _instance { return instance }
      let instance = UserManager()
      _instance = instance
      return instance
    }
  }
}
