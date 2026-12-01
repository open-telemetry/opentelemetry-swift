/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation

/// Numbers navigations within a session, and keeps the count across restarts that resume it.
///
/// One `UserDefaults` key holds the session's identifier and its last number. A new session
/// overwrites that one entry, so no key outlives the session it counts.
///
/// Taking a number touches only memory, so a caller may hold its own lock while it does. The
/// save runs later on a serial queue and writes the newest count, so an earlier save never
/// replaces a later one, and `UserDefaults` observers run on that queue, outside any navigation.
final class NavigationSequence: @unchecked Sendable {
  static let defaultsKey = "io.opentelemetry.screen.navigation_sequence"
  private static let sessionIdField = "session_id"
  private static let sequenceField = "sequence"

  private let lock = NSLock()
  private let defaults: UserDefaults
  private let saveQueue = DispatchQueue(label: "io.opentelemetry.screen.navigation_sequence")
  private var last: (sessionId: String, sequence: Int)?

  init(defaults: UserDefaults) {
    self.defaults = defaults
  }

  /// Returns the next number for `sessionId`: one more than the last, or 1 for a new session.
  func next(sessionId: String) -> Int {
    let sequence = lock.withLock {
      if last?.sessionId != sessionId {
        last = storedCount()
      }
      let sequence = last?.sessionId == sessionId ? (last?.sequence ?? 0) + 1 : 1
      last = (sessionId, sequence)
      return sequence
    }
    saveQueue.async { [self] in
      guard let latest = lock.withLock({ last }) else { return }
      defaults.set([Self.sessionIdField: latest.sessionId, Self.sequenceField: latest.sequence],
                   forKey: Self.defaultsKey)
    }
    return sequence
  }

  /// Blocks until every save scheduled so far has run.
  func waitForSaves() {
    saveQueue.sync {}
  }

  /// The count a previous run saved, which a resumed session continues.
  private func storedCount() -> (sessionId: String, sequence: Int)? {
    let stored = defaults.dictionary(forKey: Self.defaultsKey)
    guard let sessionId = stored?[Self.sessionIdField] as? String,
          let sequence = stored?[Self.sequenceField] as? Int else { return nil }
    return (sessionId, sequence)
  }
}
