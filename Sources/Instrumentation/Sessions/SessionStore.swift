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

  /// Work that must follow a change's persistence attempt, such as publishing lifecycle events.
  /// A caller acknowledges every follow-up it releases before running any of them, so the work
  /// for several changes starts as one batch.
  struct PersistenceFollowUp {
    /// Identifies the work a follow-up's `run` performs, such as one manager's publisher.
    final class Owner: Sendable {}

    /// Follow-ups with the same owner share one `run`. Holding the owner keeps its identity
    /// unique while the follow-up waits, even after the object that issued it is released.
    let owner: Owner
    let acknowledge: () -> Void
    let run: () -> Void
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
  /// Follow-ups for changes requested while another caller persists. Each waits until a write
  /// that includes its change has been attempted.
  private var followUpsAwaitingPersistence: [PersistenceFollowUp] = []
  /// Continuations scheduled since a claim last ended with nothing requested.
  private var chainedContinuations = 0
  /// The one continuation that may run. Claims that end while it waits, such as the save timer's,
  /// leave their follow-ups to it instead of starting more chains. A claim that ends with nothing
  /// requested retires it, so a backed-off continuation cannot delay later follow-ups.
  private var scheduledContinuation: UInt64?
  private var lastContinuation: UInt64 = 0
  private let saveInterval: TimeInterval
  private let continuationQueue = DispatchQueue(label: "io.opentelemetry.sessions.persistence")
  private var saveTimer: Timer?

  /// Writes one caller makes before handing the rest to `continuationQueue`, when follow-ups wait,
  /// or to the retry timer. A storage observer that starts a session on every write, as one can
  /// with a zero session timeout, would otherwise keep its caller writing forever.
  static let maxWritesPerClaim = 4

  /// Delay before the second chained continuation. Each later one waits twice as long, up to the
  /// save interval, so follow-ups that every write requests back off instead of looping.
  static let firstContinuationBackoff: TimeInterval = 0.001

  init(persistence: any SessionPersistence, saveInterval: TimeInterval = 30) {
    self.persistence = persistence
    self.saveInterval = saveInterval
  }

  deinit {
    let timer: Timer? = lock.withLock {
      defer { saveTimer = nil }
      return saveTimer
    }
    Self.invalidateOnMain(timer)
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
    Self.invalidateOnMain(timerToInvalidate)
  }

  func teardown() {
    let (timer, followUps) = lock.withLock {
      let timer = saveTimer
      saveTimer = nil
      pendingSession = nil
      previousSavedSession = nil
      isClearPending = false
      isWriteBlockedByFutureRecord = false
      shouldClearLegacyAfterNextSave = false
      isPersistenceRequested = false
      chainedContinuations = 0
      scheduledContinuation = nil
      guard !isPersisting else { return (timer, [PersistenceFollowUp]()) }
      let followUps = followUpsAwaitingPersistence
      followUpsAwaitingPersistence = []
      return (timer, followUps)
    }
    Self.invalidateOnMain(timer)
    _ = persistence.clear()
    if let userDefaultsPersistence = persistence as? UserDefaultsSessionPersistence {
      userDefaultsPersistence.clearLegacySession()
    }
    finish((followUps, nil))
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
  /// - Parameter followUp: Work that must follow this change's persistence attempt. It runs on
  ///   this thread after the writes, or, when another caller is persisting, on the thread of the
  ///   caller that attempts a write including this change.
  func persistRequestedChanges(then followUp: PersistenceFollowUp? = nil) {
    let claim: PersistenceClaim = lock.withLock {
      if isPersisting {
        if let followUp {
          followUpsAwaitingPersistence.append(followUp)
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
      finish(([], nil), leading: followUp)
    case .claimed:
      finish(persistClaimedChanges(), leading: followUp)
    }
  }

  /// Writes the requested changes, at most `maxWritesPerClaim` of them, then releases the claim.
  /// Returns the follow-ups whose changes were attempted.
  private func persistClaimedChanges() -> (followUps: [PersistenceFollowUp], timer: Timer?) {
    var writes = 0
    var attemptedFollowUps: [PersistenceFollowUp] = []
    while true {
      let next: (change: PersistenceChange?, released: Release?) = lock.withLock {
        if writes < Self.maxWritesPerClaim, let change = locked_takeRequestedChange() {
          attemptedFollowUps += followUpsAwaitingPersistence
          followUpsAwaitingPersistence = []
          return (change, nil)
        }
        return (nil, locked_releasePersistenceClaim())
      }
      guard let change = next.change else {
        let released = next.released ?? Release(followUps: [], timer: nil, continuation: nil)
        if let continuation = released.continuation {
          continuationQueue.asyncAfter(deadline: .now() + continuation.delay) { [weak self] in
            self?.runContinuation(continuation.id)
          }
        }
        return (attemptedFollowUps + released.followUps, released.timer)
      }
      writes += 1
      let isPersisted = persist(change)
      let (timerToInvalidate, timerToSchedule) = lock.withLock {
        locked_recordResult(of: change, isPersisted: isPersisted)
      }
      Self.invalidateOnMain(timerToInvalidate)
      scheduleTimerOnMainIfNeeded(timerToSchedule)
    }
  }

  private func runContinuation(_ id: UInt64) {
    let isCurrent = lock.withLock {
      guard scheduledContinuation == id else { return false }
      scheduledContinuation = nil
      return true
    }
    if isCurrent {
      persistRequestedChanges()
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

  private struct Release {
    let followUps: [PersistenceFollowUp]
    let timer: Timer?
    let continuation: (id: UInt64, delay: TimeInterval)?
  }

  /// Ends the caller's persistence. A change still requested stays queued with the follow-ups
  /// waiting for it, and goes to the backed-off continuation when follow-ups wait, or to the retry
  /// timer. With nothing requested, no write will include the follow-ups, so they are handed back.
  private func locked_releasePersistenceClaim() -> Release {
    isPersisting = false
    guard isPersistenceRequested else {
      chainedContinuations = 0
      scheduledContinuation = nil
      let followUps = followUpsAwaitingPersistence
      followUpsAwaitingPersistence = []
      return Release(followUps: followUps, timer: nil, continuation: nil)
    }
    guard !followUpsAwaitingPersistence.isEmpty else {
      return Release(followUps: [], timer: locked_makeSaveTimerIfNeeded(), continuation: nil)
    }
    guard scheduledContinuation == nil else {
      return Release(followUps: [], timer: nil, continuation: nil)
    }
    lastContinuation += 1
    scheduledContinuation = lastContinuation
    let delay = chainedContinuations == 0
      ? 0
      : min(saveInterval, Self.firstContinuationBackoff * pow(2, Double(chainedContinuations - 1)))
    chainedContinuations += 1
    return Release(followUps: [], timer: nil, continuation: (lastContinuation, delay))
  }

  private func finish(_ released: (followUps: [PersistenceFollowUp], timer: Timer?),
                      leading followUp: PersistenceFollowUp? = nil) {
    scheduleTimerOnMainIfNeeded(released.timer)
    let followUps = (followUp.map { [$0] } ?? []) + released.followUps
    followUps.forEach { $0.acknowledge() }
    var ranOwners = Set<ObjectIdentifier>()
    for followUp in followUps where ranOwners.insert(ObjectIdentifier(followUp.owner)).inserted {
      followUp.run()
    }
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

  /// Runs when the retry timer fires. A timer this store has already replaced or stopped does
  /// nothing: it is stopped on the main thread, so it can still fire once before that happens.
  func savePendingSession(firedBy timer: Timer) {
    let isCurrentTimer: Bool = lock.withLock {
      guard saveTimer === timer else { return false }
      if isClearPending || (pendingSession != nil && previousSavedSession != pendingSession) {
        isPersistenceRequested = true
      }
      return true
    }
    guard isCurrentTimer else { return }
    persistRequestedChanges()
  }

  /// Creates the retry timer while `lock` is held, if this store does not already own one.
  private func locked_makeSaveTimerIfNeeded() -> Timer? {
    guard saveTimer == nil else { return nil }
    let timer = Timer(timeInterval: saveInterval, repeats: true) { [weak self] timer in
      self?.savePendingSession(firedBy: timer)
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

  /// Stops a timer on the main thread, whose run loop it was added to, as `Timer` requires.
  private static func invalidateOnMain(_ timer: Timer?) {
    guard let timer else { return }
    if Thread.isMainThread {
      timer.invalidate()
    } else {
      nonisolated(unsafe) let timerRef = timer
      DispatchQueue.main.async {
        timerRef.invalidate()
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
