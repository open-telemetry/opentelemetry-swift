/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation

struct PersistedSessionRecord: Codable, Equatable {
  static let currentVersion = 2

  let version: Int
  let session: PersistedSession

  init(version: Int, session: PersistedSession) {
    self.version = version
    self.session = session
  }

  init(session: Session) {
    self.init(version: Self.currentVersion, session: PersistedSession(session: session))
  }
}

private struct PersistedSessionRecordVersion: Codable {
  let version: Int
}

struct PersistedSession: Codable, Equatable {
  let id: String
  let expireTime: Date
  let previousId: String?
  let startTime: Date
  let sessionTimeout: TimeInterval
  let maxLifetime: TimeInterval?
  /// Raw values are part of the record schema; new decision semantics require a version bump.
  let samplingDecision: SessionSamplingDecision

  init(session: Session) {
    id = session.id
    expireTime = session.expireTime
    previousId = session.previousId
    startTime = session.startTime
    sessionTimeout = session.sessionTimeout
    maxLifetime = session.maxLifetime
    samplingDecision = session.samplingDecision
  }

  var value: Session {
    return Session(
      id: id,
      expireTime: expireTime,
      previousId: previousId,
      startTime: startTime,
      sessionTimeout: sessionTimeout,
      maxLifetime: maxLifetime,
      samplingDecision: samplingDecision
    )
  }
}

private struct PersistedSessionRecordV1: Codable {
  let version: Int
  let session: PersistedSessionV1
}

private struct PersistedSessionV1: Codable {
  let id: String
  let expireTime: Date
  let previousId: String?
  let startTime: Date
  let sessionTimeout: TimeInterval
  let maxLifetime: TimeInterval?

  var value: Session {
    return Session(
      id: id,
      expireTime: expireTime,
      previousId: previousId,
      startTime: startTime,
      sessionTimeout: sessionTimeout,
      maxLifetime: maxLifetime
    )
  }
}

struct LoadedSession {
  enum Source: Equatable {
    case current
    case version1
    case legacyKeys
  }

  let session: Session
  let source: Source

  var requiresMigration: Bool {
    return source != .current
  }
}

/// Encodes and schedules complete session-record writes through an injected storage implementation.
final class SessionStore: @unchecked Sendable {
  private static let defaultPersistence = UserDefaultsSessionPersistence()
  static let shared = SessionStore(persistence: defaultPersistence)

  /// Legacy aliases remain internal so migration behavior can be tested directly.
  static var idKey: String {
    defaultPersistence.idKey
  }

  static var previousIdKey: String {
    defaultPersistence.previousIdKey
  }

  static var expireTimeKey: String {
    defaultPersistence.expireTimeKey
  }

  static var startTimeKey: String {
    defaultPersistence.startTimeKey
  }

  static var sessionTimeoutKey: String {
    defaultPersistence.sessionTimeoutKey
  }

  static var maxLifetimeKey: String {
    defaultPersistence.maxLifetimeKey
  }

  static var recordKey: String {
    defaultPersistence.recordKey
  }

  private enum PersistenceChange {
    case save(Session, clearsLegacySession: Bool)
    case clear
  }

  private let persistence: any SessionPersistence
  private let lock = NSLock()
  private var pendingSession: Session?
  private var previousSavedSession: Session?
  private var isClearPending = false
  /// Prevents an older SDK from replacing a record written with a newer schema.
  private var isWriteBlockedByFutureRecord = false
  private var shouldClearLegacyAfterNextSave = false
  private var isPersistenceRequested = false
  private var isPersisting = false
  /// Work, such as publishing lifecycle events, that waits for the caller now persisting to write
  /// the change it follows.
  private var effectsAwaitingPersistence: [() -> Void] = []
  private let saveInterval: TimeInterval
  private var saveTimer: Timer?

  /// Writes one caller makes before leaving the rest to the retry timer. A storage observer that
  /// starts a session on every write, as one can with a zero session timeout, would otherwise
  /// keep its caller writing forever.
  static let maxWritesPerClaim = 4

  init(persistence: any SessionPersistence, saveInterval: TimeInterval = 30) {
    self.persistence = persistence
    self.saveInterval = saveInterval
  }

  deinit {
    lock.withLock {
      saveTimer?.invalidate()
      saveTimer = nil
    }
  }

  static func scheduleSave(session: Session) {
    shared.scheduleSave(session: session)
  }

  static func saveImmediately(session: Session) {
    shared.saveImmediately(session: session)
  }

  static func load() -> LoadedSession? {
    return shared.load()
  }

  static func teardown() {
    shared.teardown()
  }

  func scheduleSave(session: Session) {
    requestScheduledSave(session: session)
    persistRequestedChanges()
  }

  func saveImmediately(session: Session) {
    requestImmediateSave(session: session)
    persistRequestedChanges()
  }

  /// Records a throttled save. Call `persistRequestedChanges()` after releasing caller locks.
  func requestScheduledSave(session: Session) {
    let timerToSchedule: Timer? = lock.withLock {
      guard !isWriteBlockedByFutureRecord else { return nil }
      isClearPending = false
      pendingSession = session
      guard let timer = locked_makeSaveTimerIfNeeded() else { return nil }
      isPersistenceRequested = true
      return timer
    }

    scheduleTimerOnMainIfNeeded(timerToSchedule)
  }

  /// Records a save to attempt at once. Call `persistRequestedChanges()` after releasing caller locks.
  func requestImmediateSave(session: Session) {
    lock.withLock {
      guard !isWriteBlockedByFutureRecord else { return }
      isClearPending = false
      pendingSession = session
      isPersistenceRequested = true
    }
  }

  func load() -> LoadedSession? {
    var isRecordUnreadable = false
    let loadedSession: LoadedSession? = lock.withLock {
      guard !isClearPending else { return nil }
      guard !isPersisting, !isPersistenceRequested else {
        return (pendingSession ?? previousSavedSession).map { LoadedSession(session: $0, source: .current) }
      }
      if let data = persistence.read() {
        if let storedVersion = try? PropertyListDecoder().decode(PersistedSessionRecordVersion.self, from: data) {
          if storedVersion.version > PersistedSessionRecord.currentVersion {
            pendingSession = nil
            previousSavedSession = nil
            isWriteBlockedByFutureRecord = true
            shouldClearLegacyAfterNextSave = false
            return nil
          }

          let loadedSession: LoadedSession? = switch storedVersion.version {
          case PersistedSessionRecord.currentVersion:
            if let record = try? PropertyListDecoder().decode(PersistedSessionRecord.self, from: data) {
              LoadedSession(session: record.session.value, source: .current)
            } else {
              nil
            }
          case 1:
            if let record = try? PropertyListDecoder().decode(PersistedSessionRecordV1.self, from: data) {
              LoadedSession(session: record.session.value, source: .version1)
            } else {
              nil
            }
          default:
            nil
          }

          if let loadedSession {
            pendingSession = nil
            previousSavedSession = loadedSession.session
            isWriteBlockedByFutureRecord = false
            shouldClearLegacyAfterNextSave = false
            return loadedSession
          }
        }

        // Session persistence is a cache. Drop unreadable records so later writes can recover.
        isWriteBlockedByFutureRecord = false
        shouldClearLegacyAfterNextSave = false
        isRecordUnreadable = true
        isPersisting = true
      } else {
        isWriteBlockedByFutureRecord = false
      }

      guard let userDefaultsPersistence = persistence as? UserDefaultsSessionPersistence,
            let legacySession = userDefaultsPersistence.loadLegacySession()
      else {
        return nil
      }

      pendingSession = nil
      previousSavedSession = legacySession
      return LoadedSession(session: legacySession, source: .legacyKeys)
    }

    if isRecordUnreadable {
      _ = persistence.clear()
      finish(persistClaimedChanges())
    }
    return loadedSession
  }

  /// Replaces a legacy record after its missing fields have been supplied.
  func migrate(_ loadedSession: LoadedSession, to session: Session) {
    guard loadedSession.requiresMigration else { return }
    lock.withLock {
      pendingSession = session
      shouldClearLegacyAfterNextSave = loadedSession.source == .legacyKeys
      // The decoded v1 session can equal the v2 value when the new decision is `.sampled`.
      // Clear the deduplication baseline so the timer still writes the newer schema.
      previousSavedSession = nil
      isPersistenceRequested = true
    }
    persistRequestedChanges()
  }

  func clear() {
    requestClear()
    persistRequestedChanges()
  }

  /// Records a clear and drops pending saves. Call `persistRequestedChanges()` after releasing caller locks.
  func requestClear() {
    let timerToInvalidate: Timer? = lock.withLock {
      let timer = saveTimer
      saveTimer = nil
      pendingSession = nil
      previousSavedSession = nil
      isClearPending = false
      shouldClearLegacyAfterNextSave = false
      guard !isWriteBlockedByFutureRecord else { return timer }
      isClearPending = true
      isPersistenceRequested = true
      return timer
    }
    timerToInvalidate?.invalidate()
  }

  func teardown() {
    let timer = lock.withLock {
      let timer = saveTimer
      saveTimer = nil
      pendingSession = nil
      previousSavedSession = nil
      isClearPending = false
      isWriteBlockedByFutureRecord = false
      shouldClearLegacyAfterNextSave = false
      isPersistenceRequested = false
      return timer
    }
    timer?.invalidate()
    _ = persistence.clear()
    if let userDefaultsPersistence = persistence as? UserDefaultsSessionPersistence {
      userDefaultsPersistence.clearLegacySession()
    }
  }

  private enum PersistenceClaim {
    case claimed
    case deferred
    case idle
  }

  /// Writes requested changes without holding `lock`, because storage can run observer code synchronously.
  ///
  /// One caller persists at a time. A call made while another caller is persisting, including a
  /// reentrant call from a storage observer, returns at once and leaves its change to that caller.
  ///
  /// - Parameter effects: Work that must follow this change's persistence attempt, such as
  ///   publishing lifecycle events. It runs on this thread after the writes, or, when another
  ///   caller is persisting, on that caller's thread once it has written this change too.
  func persistRequestedChanges(then effects: (() -> Void)? = nil) {
    let claim: PersistenceClaim = lock.withLock {
      if isPersisting {
        if let effects {
          effectsAwaitingPersistence.append(effects)
        }
        return .deferred
      }
      guard isPersistenceRequested else { return .idle }
      isPersisting = true
      return .claimed
    }
    switch claim {
    case .deferred:
      return
    case .idle:
      effects?()
    case .claimed:
      let released = persistClaimedChanges()
      effects?()
      finish(released)
    }
  }

  /// Writes the requested changes, at most `maxWritesPerClaim` of them, then releases the claim.
  private func persistClaimedChanges() -> (effects: [() -> Void], timer: Timer?) {
    var writes = 0
    while true {
      let next: (change: PersistenceChange?, released: (effects: [() -> Void], timer: Timer?)?) = lock.withLock {
        if writes < Self.maxWritesPerClaim, let change = locked_takeRequestedChange() {
          return (change, nil)
        }
        return (nil, locked_releasePersistenceClaim())
      }
      guard let change = next.change else { return next.released ?? ([], nil) }
      writes += 1
      let isPersisted = persist(change)
      let (timerToInvalidate, timerToSchedule) = lock.withLock {
        locked_recordResult(of: change, isPersisted: isPersisted)
      }
      timerToInvalidate?.invalidate()
      scheduleTimerOnMainIfNeeded(timerToSchedule)
    }
  }

  /// Returns the latest requested change, or `nil` when none remains.
  private func locked_takeRequestedChange() -> PersistenceChange? {
    guard isPersistenceRequested else { return nil }
    isPersistenceRequested = false
    if isClearPending {
      return .clear
    }
    if let pendingSession, !isWriteBlockedByFutureRecord {
      return .save(pendingSession, clearsLegacySession: shouldClearLegacyAfterNextSave)
    }
    return nil
  }

  /// Ends the caller's persistence and hands back the effects that waited for it. A change still
  /// requested goes to the retry timer.
  private func locked_releasePersistenceClaim() -> (effects: [() -> Void], timer: Timer?) {
    isPersisting = false
    let effects = effectsAwaitingPersistence
    effectsAwaitingPersistence = []
    return (effects, isPersistenceRequested ? locked_makeSaveTimerIfNeeded() : nil)
  }

  private func finish(_ released: (effects: [() -> Void], timer: Timer?)) {
    scheduleTimerOnMainIfNeeded(released.timer)
    released.effects.forEach { $0() }
  }

  private func persist(_ change: PersistenceChange) -> Bool {
    switch change {
    case let .save(session, clearsLegacySession):
      guard let data = try? PropertyListEncoder().encode(PersistedSessionRecord(session: session)),
            persistence.write(data)
      else {
        return false
      }
      if clearsLegacySession,
         let userDefaultsPersistence = persistence as? UserDefaultsSessionPersistence {
        userDefaultsPersistence.clearLegacySession()
      }
      return true
    case .clear:
      guard persistence.clear() else { return false }
      if let userDefaultsPersistence = persistence as? UserDefaultsSessionPersistence {
        userDefaultsPersistence.clearLegacySession()
      }
      return true
    }
  }

  /// Applies a persistence result while `lock` is held and returns the timers to invalidate and schedule.
  private func locked_recordResult(of change: PersistenceChange, isPersisted: Bool) -> (Timer?, Timer?) {
    switch change {
    case let .save(session, clearsLegacySession):
      guard isPersisted else { return (nil, locked_makeSaveTimerIfNeeded()) }
      guard !isClearPending else { return (nil, nil) }
      if clearsLegacySession {
        shouldClearLegacyAfterNextSave = false
      }
      previousSavedSession = session
      if pendingSession == session {
        pendingSession = nil
      }
      return (nil, nil)
    case .clear:
      guard isClearPending else { return (nil, nil) }
      guard isPersisted else { return (nil, locked_makeSaveTimerIfNeeded()) }
      isClearPending = false
      let timer = saveTimer
      saveTimer = nil
      return (timer, nil)
    }
  }

  private func savePendingSession() {
    lock.withLock {
      guard isClearPending || (pendingSession != nil && previousSavedSession != pendingSession) else { return }
      isPersistenceRequested = true
    }
    persistRequestedChanges()
  }

  /// Creates the retry timer while `lock` is held, if this store does not already own one.
  private func locked_makeSaveTimerIfNeeded() -> Timer? {
    guard saveTimer == nil else { return nil }
    let timer = Timer(timeInterval: saveInterval, repeats: true) { [weak self] _ in
      self?.savePendingSession()
    }
    saveTimer = timer
    return timer
  }

  private func scheduleTimerOnMainIfNeeded(_ timer: Timer?) {
    guard let timer else { return }
    if Thread.isMainThread {
      scheduleTimerIfCurrent(timer)
    } else {
      nonisolated(unsafe) let timerRef = timer
      weak let weakSelf = self
      DispatchQueue.main.async {
        guard let weakSelf else {
          timerRef.invalidate()
          return
        }
        weakSelf.scheduleTimerIfCurrent(timerRef)
      }
    }
  }

  /// Adds only the timer that still owns this store's pending-save slot.
  private func scheduleTimerIfCurrent(_ timer: Timer) {
    guard lock.withLock({ saveTimer === timer }) else {
      timer.invalidate()
      return
    }
    RunLoop.main.add(timer, forMode: .common)
  }
}
