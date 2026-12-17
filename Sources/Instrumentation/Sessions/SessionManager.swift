/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation

/// Manages OpenTelemetry sessions with automatic expiration and persistence.
/// Provides thread-safe access to session information and handles session lifecycle.
/// Sessions are extended on access and persisted through the configured storage implementation.
public class SessionManager: @unchecked Sendable {
  private struct SessionTransition {
    let id: UInt64
    let session: Session?
    let previousSessionToEnd: Session?
    var isPersistenceAttempted = false
  }

  private struct SessionAccess {
    let session: Session
    let transitionId: UInt64?
  }

  private struct SessionCandidate {
    let id: String
    let samplingDecision: SessionSamplingDecision
  }

  private let configuration: SessionConfig
  private var session: Session?
  private var persistedPreviousSession: Session?
  /// Whether anything in this process has accessed the session, which starts or continues it. A
  /// session restored from disk doesn't count until it is accessed.
  private var hasAccessedSessionInProcess = false
  private let sessionStore: SessionStore
  private let sessionMutationLock = NSLock()
  private let sessionCreationCondition = NSCondition()
  private let lock = NSLock()
  private let effectsLock = NSLock()
  private let effectDrainQueue = DispatchQueue(label: "io.opentelemetry.sessions.effects")
  private var pendingTransitions: [SessionTransition] = []
  private var isDrainingEffects = false
  private var nextTransitionId: UInt64 = 0
  /// The lock of the session decision in progress, held by the deciding thread until the decision
  /// ends. Threads that wait for that decision block on it, so the system can run the deciding
  /// thread at the highest waiter's priority, which a condition wait doesn't do. Each decision has
  /// its own lock, so a waiter never ends up waiting for a later decision. Guarded by
  /// `sessionCreationCondition`.
  private var sessionDecision: NSLock?
  private var sessionCreatorThread: ObjectIdentifier?
  /// The thread that made the process's first session access, until that access has its session.
  private var firstAccessThread: ObjectIdentifier?
  private let persistenceFollowUpOwner = SessionStore.PersistenceFollowUp.Owner()

  /// Initializes the session manager and restores any previous session from disk
  /// - Parameter configuration: Session configuration settings
  public init(configuration: SessionConfig = .default) {
    self.configuration = configuration
    sessionStore = SessionStore.shared
    loadPersistedSessionFromDisk()
  }

  /// Initializes a session manager with an injected storage implementation.
  /// - Parameters:
  ///   - configuration: Session configuration settings
  ///   - persistence: Storage implementation that stores the complete versioned session record
  ///   - persistenceAccess: Whether one writer or shared writers own the record
  /// - Throws: ``SessionPersistenceConfigurationError/concurrentWritersUnsupported`` when
  ///   shared access is requested. Cross-process session transitions are not yet supported.
  public init(configuration: SessionConfig = .default,
              persistence: any SessionPersistence,
              persistenceAccess: SessionPersistenceAccess = .exclusive) throws {
    if case .shared = persistenceAccess {
      throw SessionPersistenceConfigurationError.concurrentWritersUnsupported
    }
    self.configuration = configuration
    sessionStore = SessionStore(persistence: persistence)
    loadPersistedSessionFromDisk()
  }

  /// Gets the current session, creating or extending it as needed.
  ///
  /// Access records application activity and extends the inactivity deadline.
  /// - Returns: The current active session
  @discardableResult
  public func getSession() -> Session {
    return accessSession()
  }

  /// Returns the persisted sampling decision for the active session.
  ///
  /// This describes the current session, not an earlier session referenced by telemetry.
  /// Lifecycle log integrations should read `SessionConstants.sessionSamplingDecision` from
  /// the event instead. For other signals, keep attribution and sampling on one `Session` snapshot.
  /// Like other session access, this records application activity. It returns `nil` only when
  /// called reentrantly by the configured sampler before an active session is available.
  public func samplingDecision() -> SessionSamplingDecision? {
    return sessionForSignalAttribution()?.samplingDecision
  }

  /// Gets the session used by automatic signal processors.
  ///
  /// Normal signal access follows `getSession()` and refreshes inactivity. If the sampler itself
  /// emits telemetry while creating a session, there is no decision to attach yet; returning the
  /// existing active session, or `nil`, avoids recursively creating the same session.
  func sessionForSignalAttribution() -> Session? {
    guard isCurrentThreadCreatingSession() else {
      return getSession()
    }
    return sessionMutationLock.withLock {
      accessActiveSession(at: Date())?.session
    }
  }

  /// Gets the session for a passive record, without refreshing its inactivity deadline.
  /// Nil when there is no active session: such a record never starts one.
  ///
  /// With `startsFirstSession`, a record arriving before anything in this process has accessed the
  /// session starts the process's first one, as a cold start does. Lifecycle events use it, so the
  /// starting `device.app.lifecycle` event is kept when it is the first record, including in a
  /// launch into the background. After that, an expired session is never replaced by one. Only one
  /// record can be first. A live session, including one restored at launch and the outgoing one
  /// during a reset, is returned at once, without being refreshed. Without one, a lifecycle record
  /// waits while another thread starts the first session or decides a session, as an active record
  /// does, and stops waiting once a session is live.
  func sessionForPassiveAttribution(startsFirstSession: Bool = false) -> Session? {
    guard startsFirstSession else { return currentActiveSession() }
    if claimFirstAccess() {
      return performSessionAccess(asFirstAccess: true) { decideSessionAccess(refreshingActiveSession: false) }
    }
    if let session = currentActiveSession() {
      return session
    }
    waitForSessionCreationOnOtherThreads()
    return currentActiveSession()
  }

  /// Ends the current session and starts a linked replacement.
  ///
  /// Use this after a sign-out, account change, or another explicit session boundary.
  /// An immediate persistence attempt happens before lifecycle events are emitted. Rejected
  /// writes are retried by the session store. When another write is already in flight, the events
  /// follow it on the writing thread, which can be after this method returns.
  /// - Returns: The newly created session
  @discardableResult
  public func resetSession() -> Session {
    return withSessionAccess(decideReset)
  }

  /// Ends the current session and stores a linked replacement, without persisting or publishing.
  private func decideReset() -> SessionAccess {
    acquireSessionCreation()
    defer { releaseSessionCreation() }
    let candidate = makeSessionCandidate()
    return sessionMutationLock.withLock {
      let now = Date()
      let previousSession = lock.withLock { session ?? persistedPreviousSession }
      let previousSessionToEnd = previousSession.map { previous in
        previous.isExpired() ? previous : endedSession(previous, at: now)
      }
      let nextSession = startSession(candidate: candidate, previousId: previousSession?.id, at: now)
      sessionStore.requestImmediateSave(session: nextSession)
      lock.withLock {
        session = nextSession
        persistedPreviousSession = nil
      }
      let transitionId = enqueueTransition(session: nextSession, previousSessionToEnd: previousSessionToEnd)
      return SessionAccess(session: nextSession, transitionId: transitionId)
    }
  }

  /// Ends the current or pending previous session without starting a replacement.
  /// Attempts to clear persisted session state and discards pending saves. Rejected
  /// removals are retried; records from a newer schema are preserved. Repeated calls without
  /// a session do nothing. Later `getSession()` calls, including automatic span and log
  /// attribution, start a fresh session without a previous-session link.
  /// This does not pause telemetry collection.
  public func endSession() {
    let transitionId: UInt64? = sessionMutationLock.withLock {
      guard let previousSession = lock.withLock({ session ?? persistedPreviousSession }) else { return nil }
      let previousSessionToEnd = previousSession.isExpired()
        ? previousSession
        : endedSession(previousSession, at: Date())
      sessionStore.requestClear()
      lock.withLock {
        session = nil
        persistedPreviousSession = nil
      }
      return enqueueTransition(session: nil, previousSessionToEnd: previousSessionToEnd)
    }

    sessionStore.persistRequestedChanges(then: publishAfterPersistence(of: transitionId))
  }

  /// Gets the current session without extending its inactivity deadline
  /// - Returns: The current session if one exists, nil otherwise
  public func peekSession() -> Session? {
    return lock.withLock { session }
  }

  /// Creates an identifier and sampling decision without holding a manager lock.
  private func makeSessionCandidate() -> SessionCandidate {
    let id = UUID().uuidString
    return SessionCandidate(
      id: id,
      samplingDecision: configuration.sampler.samplingDecision(for: id)
    )
  }

  /// Creates a new session from a previously sampled candidate.
  private func startSession(candidate: SessionCandidate, previousId: String?, at now: Date) -> Session {
    return Session(
      id: candidate.id,
      expireTime: now.addingTimeInterval(Double(configuration.sessionTimeout)),
      previousId: previousId,
      startTime: now,
      sessionTimeout: configuration.sessionTimeout,
      maxLifetime: configuration.maxLifetime,
      samplingDecision: candidate.samplingDecision
    )
  }

  /// Ends a restored historical session at its last known activity, capped at restore time
  private func endPersistedPreviousSession(_ session: Session) -> Session {
    guard !session.isExpired() else {
      return session
    }

    let now = Date()
    var inferredEndTime = session.expireTime.addingTimeInterval(-session.sessionTimeout)
    if inferredEndTime < session.startTime {
      inferredEndTime = session.startTime
    }
    if inferredEndTime > now {
      inferredEndTime = now
    }
    return Session(
      id: session.id,
      expireTime: inferredEndTime,
      previousId: session.previousId,
      startTime: session.startTime,
      // Pin `endTime` to `inferredEndTime`; `Session.endTime` subtracts `sessionTimeout`.
      sessionTimeout: 0,
      maxLifetime: nil,
      samplingDecision: session.samplingDecision
    )
  }

  /// Extends the current session expiry time
  private func refreshedSession(session: Session, at now: Date) -> Session {
    return Session(
      id: session.id,
      expireTime: now.addingTimeInterval(Double(configuration.sessionTimeout)),
      previousId: session.previousId,
      startTime: session.startTime,
      sessionTimeout: configuration.sessionTimeout,
      maxLifetime: session.maxLifetime,
      samplingDecision: session.samplingDecision
    )
  }

  /// Creates an ended snapshot whose end time is fixed to `date`.
  private func endedSession(_ session: Session, at date: Date) -> Session {
    return Session(
      id: session.id,
      expireTime: date,
      previousId: session.previousId,
      startTime: session.startTime,
      sessionTimeout: 0,
      maxLifetime: nil,
      samplingDecision: session.samplingDecision
    )
  }

  /// Retrieves a session and queues any persistence or lifecycle work in state order.
  private func accessSession() -> Session {
    return withSessionAccess { decideSessionAccess(refreshingActiveSession: true) }
  }

  /// Returns the active session, extended when `refreshingActiveSession` is true, or stores a new
  /// one, without persisting or publishing.
  private func decideSessionAccess(refreshingActiveSession refreshing: Bool) -> SessionAccess {
    if let activeAccess = sessionMutationLock.withLock({
      activeSessionAccess(at: Date(), refreshing: refreshing)
    }) {
      return activeAccess
    }

    acquireSessionCreation()
    defer { releaseSessionCreation() }

    if let activeAccess = sessionMutationLock.withLock({
      activeSessionAccess(at: Date(), refreshing: refreshing)
    }) {
      return activeAccess
    }

    let candidate = makeSessionCandidate()
    return sessionMutationLock.withLock {
      let now = Date()
      if let activeAccess = activeSessionAccess(at: now, refreshing: refreshing) {
        return activeAccess
      }

      let previousSession = lock.withLock { session ?? persistedPreviousSession }
      let nextSession = startSession(candidate: candidate, previousId: previousSession?.id, at: now)
      sessionStore.requestImmediateSave(session: nextSession)
      lock.withLock {
        session = nextSession
        persistedPreviousSession = nil
      }
      let transitionId = enqueueTransition(session: nextSession, previousSessionToEnd: previousSession)
      return SessionAccess(session: nextSession, transitionId: transitionId)
    }
  }

  /// Returns the active session, extended when `refreshing` is true. Call while holding
  /// `sessionMutationLock` so persistence and in-memory state remain ordered.
  private func activeSessionAccess(at now: Date, refreshing: Bool) -> SessionAccess? {
    guard refreshing else {
      return currentActiveSession().map { SessionAccess(session: $0, transitionId: nil) }
    }
    return accessActiveSession(at: now)
  }

  /// Returns and extends the active session. Call while holding
  /// `sessionMutationLock` so persistence and in-memory state remain ordered.
  private func accessActiveSession(at now: Date) -> SessionAccess? {
    guard let currentSession = currentActiveSession() else {
      return nil
    }

    let updatedSession = refreshedSession(session: currentSession, at: now)
    sessionStore.requestScheduledSave(session: updatedSession)
    lock.withLock { session = updatedSession }
    return SessionAccess(session: updatedSession, transitionId: nil)
  }

  private func currentActiveSession() -> Session? {
    return lock.withLock {
      guard let session,
            !session.isExpired()
      else {
        return nil
      }
      return session
    }
  }

  /// Waits for any current creator, then claims responsibility for the next session decision.
  private func acquireSessionCreation() {
    let decision = NSLock()
    decision.lock()
    sessionCreationCondition.lock()
    while let current = sessionDecision {
      waitForDecision(current)
    }
    sessionDecision = decision
    sessionCreatorThread = ObjectIdentifier(Thread.current)
    // Lifecycle records waiting for a first access move on to wait for this decision.
    sessionCreationCondition.broadcast()
    sessionCreationCondition.unlock()
  }

  private func releaseSessionCreation() {
    sessionCreationCondition.lock()
    let decision = sessionDecision
    sessionDecision = nil
    sessionCreatorThread = nil
    sessionCreationCondition.broadcast()
    sessionCreationCondition.unlock()
    decision?.unlock()
  }

  /// Blocks until `decision` ends. Called with `sessionCreationCondition` locked, which it releases
  /// while blocked and holds again on return.
  private func waitForDecision(_ decision: NSLock) {
    sessionCreationCondition.unlock()
    decision.lock()
    decision.unlock()
    sessionCreationCondition.lock()
  }

  /// Marks the process's first session access, if nothing has made it yet. Returns true for that
  /// one caller, which must call ``finishFirstAccess()`` once its session is decided. Until then,
  /// lifecycle records on other threads wait, as they do while a session is being decided, so none
  /// is dropped between the first access and its decision.
  func claimFirstAccess() -> Bool {
    if lock.withLock({ hasAccessedSessionInProcess }) { return false }
    sessionCreationCondition.lock()
    defer { sessionCreationCondition.unlock() }
    let isFirst: Bool = lock.withLock {
      defer { hasAccessedSessionInProcess = true }
      return !hasAccessedSessionInProcess
    }
    if isFirst { firstAccessThread = ObjectIdentifier(Thread.current) }
    return isFirst
  }

  func finishFirstAccess() {
    sessionCreationCondition.lock()
    firstAccessThread = nil
    sessionCreationCondition.broadcast()
    sessionCreationCondition.unlock()
  }

  /// Runs an access that starts or continues the session, as the first access if nothing made one.
  private func withSessionAccess(_ decide: () -> SessionAccess) -> Session {
    return performSessionAccess(asFirstAccess: claimFirstAccess(), decide: decide)
  }

  /// Decides the session, then persists and publishes it. A first access ends once its session is
  /// decided, before persistence and observers run: an observer can end the new session and then
  /// need a thread where a lifecycle record waits for the first access.
  private func performSessionAccess(asFirstAccess isFirstAccess: Bool,
                                    decide: () -> SessionAccess) -> Session {
    let access = decide()
    if isFirstAccess { finishFirstAccess() }
    sessionStore.persistRequestedChanges(then: publishAfterPersistence(of: access.transitionId))
    return access.session
  }

  /// Waits while another thread makes the first access or decides a session, until a session is
  /// live. Returns at once on either of those threads: a sampler that emits telemetry would
  /// otherwise wait for itself, or for a first access that is itself waiting for the sampler. The
  /// live-session check matters when one decision ends and another, such as a reset, starts before
  /// this thread wakes: the record takes the live session instead of waiting for the next one.
  /// Every decision stores its session before it ends, so a wakeup isn't missed. A decision in
  /// progress is waited for on its own lock, so the deciding thread runs at this thread's priority.
  private func waitForSessionCreationOnOtherThreads() {
    let current = ObjectIdentifier(Thread.current)
    sessionCreationCondition.lock()
    defer { sessionCreationCondition.unlock() }
    while sessionDecision != nil || firstAccessThread != nil {
      if sessionDecision != nil, sessionCreatorThread == current { return }
      if firstAccessThread == current { return }
      if currentActiveSession() != nil { return }
      if let decision = sessionDecision {
        waitForDecision(decision)
      } else {
        sessionCreationCondition.wait()
      }
    }
  }

  private func isCurrentThreadCreatingSession() -> Bool {
    sessionCreationCondition.lock()
    defer { sessionCreationCondition.unlock() }
    return sessionDecision != nil && sessionCreatorThread == ObjectIdentifier(Thread.current)
  }

  /// Queues a transition while a state transition holds `sessionMutationLock`. It is published
  /// once its own persistence attempt and those of every earlier transition have happened.
  private func enqueueTransition(session: Session?, previousSessionToEnd: Session?) -> UInt64 {
    return effectsLock.withLock {
      nextTransitionId += 1
      pendingTransitions.append(SessionTransition(id: nextTransitionId,
                                                  session: session,
                                                  previousSessionToEnd: previousSessionToEnd))
      return nextTransitionId
    }
  }

  /// The work to run after the persistence attempt for `transitionId`.
  private func publishAfterPersistence(of transitionId: UInt64?) -> SessionStore.PersistenceFollowUp? {
    return transitionId.map { id in
      SessionStore.PersistenceFollowUp(owner: persistenceFollowUpOwner,
                                       acknowledge: { [weak self] in self?.markPersistenceAttempted(of: id) },
                                       run: { [weak self] in self?.publishReadyTransitions() })
    }
  }

  private func markPersistenceAttempted(of transitionId: UInt64) {
    effectsLock.withLock {
      if let index = pendingTransitions.firstIndex(where: { $0.id == transitionId }) {
        pendingTransitions[index].isPersistenceAttempted = true
      }
    }
  }

  /// Publishes the transitions whose persistence was attempted unless another caller is already
  /// publishing them.
  private func publishReadyTransitions() {
    let isClaimed = effectsLock.withLock {
      guard !isDrainingEffects, pendingTransitions.first?.isPersistenceAttempted == true else { return false }
      isDrainingEffects = true
      return true
    }
    if isClaimed {
      drainClaimedTransition()
    }
  }

  /// Publishes the transition claimed by the caller without holding a lock around user code.
  ///
  /// Follow-on transitions queued by concurrent or reentrant callers are handed to a private
  /// serial queue so one caller cannot absorb unrelated exporter or observer work.
  private func drainClaimedTransition() {
    guard let transition = takeNextTransitionOrReleaseClaim() else { return }
    publish(transition)

    let shouldContinue = effectsLock.withLock {
      guard pendingTransitions.first?.isPersistenceAttempted == true else {
        isDrainingEffects = false
        return false
      }
      return true
    }
    if shouldContinue {
      effectDrainQueue.async { [self] in drainRemainingTransitions() }
    }
  }

  /// Drains transitions after caller-side work has been bounded to one transition.
  private func drainRemainingTransitions() {
    while let transition = takeNextTransitionOrReleaseClaim() {
      publish(transition)
    }
  }

  /// Returns the next transition whose persistence was attempted, or releases the drain claim
  /// atomically with that check. A transition still waiting for its write is published by the
  /// caller that attempts it.
  private func takeNextTransitionOrReleaseClaim() -> SessionTransition? {
    return effectsLock.withLock {
      guard pendingTransitions.first?.isPersistenceAttempted == true else {
        isDrainingEffects = false
        return nil
      }
      return pendingTransitions.removeFirst()
    }
  }

  /// Publishes one transition after its immediate persistence attempt.
  private func publish(_ transition: SessionTransition) {
    if let previousSessionToEnd = transition.previousSessionToEnd {
      SessionEventInstrumentation.addSession(session: previousSessionToEnd, eventType: .end)
    }
    if let session = transition.session {
      SessionEventInstrumentation.addSession(session: session, eventType: .start)
      NotificationCenter.default.post(name: SessionEventNotification, object: session)
    }
  }

  /// Loads a saved session from the configured storage implementation.
  private func loadPersistedSessionFromDisk() {
    guard let loadedSession = sessionStore.load() else { return }
    let restoredSession: Session
    if loadedSession.requiresMigration {
      let decision = configuration.sampler.samplingDecision(for: loadedSession.session.id)
      restoredSession = sessionWithSamplingDecision(loadedSession.session, decision: decision)
      sessionStore.migrate(loadedSession, to: restoredSession)
    } else {
      restoredSession = loadedSession.session
    }

    lock.withLock {
      if configuration.restorePersistedSession {
        session = restoredSession
      } else {
        persistedPreviousSession = endPersistedPreviousSession(restoredSession)
      }
    }
  }

  private func sessionWithSamplingDecision(_ session: Session,
                                           decision: SessionSamplingDecision) -> Session {
    return Session(
      id: session.id,
      expireTime: session.expireTime,
      previousId: session.previousId,
      startTime: session.startTime,
      sessionTimeout: session.sessionTimeout,
      maxLifetime: session.maxLifetime,
      samplingDecision: decision
    )
  }
}
