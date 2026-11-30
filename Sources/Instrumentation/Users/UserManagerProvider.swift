/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation

/// Thread-safe access to the one `UserManager` the process shares.
///
/// ```swift
/// UserManagerProvider.getInstance().setRawUserHash([accountId, email])
/// ```
public enum UserManagerProvider {
  static let holder = UserManagerHolder {
    UserManager(unstoredWithHashKey: nil, userDefaults: .standard, storageKey: UserManager.defaultStorageKey)
  }

  /// Registers `userManager` as the shared manager, replacing any earlier one.
  public static func register(userManager: UserManager) {
    holder.replace(with: userManager)
  }

  /// Returns the shared manager, creating a default one on first use.
  public static func getInstance() -> UserManager {
    holder.getInstance()
  }
}

/// Holds one manager, creating it on first use.
///
/// The manager is created and stored outside the lock, because its storage write runs other code,
/// which can ask for the manager. When two threads race, only the one installed is stored.
final class UserManagerHolder: @unchecked Sendable {
  private let lock = NSLock()
  private let make: @Sendable () -> UserManager
  private var instance: UserManager?

  init(make: @escaping @Sendable () -> UserManager) {
    self.make = make
  }

  func getInstance() -> UserManager {
    if let instance = lock.withLock({ instance }) { return instance }
    let candidate = make()
    let installed: UserManager = lock.withLock {
      if let instance { return instance }
      instance = candidate
      return candidate
    }
    if installed === candidate {
      candidate.store()
    }
    return installed
  }

  @discardableResult
  func replace(with userManager: UserManager?) -> UserManager? {
    lock.withLock {
      defer { instance = userManager }
      return instance
    }
  }
}
