import XCTest
import OpenTelemetryApi
@testable import Sessions
@testable import OpenTelemetrySdk

/// `device.app.lifecycle` events describe the app, so only the return to the foreground keeps a session alive.
final class SessionLifecycleRecordTests: XCTestCase {
  private let idKey = SemanticConventions.Session.id.rawValue
  private var sink: MockLogRecordProcessor!

  override func setUp() {
    super.setUp()
    SessionStore.teardown()
    sink = MockLogRecordProcessor()
  }

  override func tearDown() {
    SessionStore.teardown()
    super.tearDown()
  }

  private func lifecycle(_ state: String, key: String = "ios.app.state") -> ReadableLogRecord {
    ReadableLogRecord(
      resource: Resource(attributes: [:]),
      instrumentationScopeInfo: InstrumentationScopeInfo(name: "io.opentelemetry.app_lifecycle"),
      timestamp: Date(),
      observedTimestamp: Date(),
      spanContext: nil,
      severity: nil,
      body: nil,
      attributes: [key: .string(state)],
      eventName: "device.app.lifecycle"
    )
  }

  private var makeProcessors: [(SessionManager) -> LogRecordProcessor] {
    [{ SessionLogRecordProcessor(nextProcessor: self.sink, sessionManager: $0) },
     { SessionSamplingLogRecordProcessor(nextProcessor: self.sink, sessionManager: $0) }]
  }

  func testOnlyForegroundIsActive() {
    XCTAssertFalse(SessionConstants.isPassive(lifecycle("foreground")))
    XCTAssertFalse(SessionConstants.isPassive(lifecycle("foreground", key: "android.app.state")))
    for state in ["active", "inactive", "background", "terminate"] {
      XCTAssertTrue(SessionConstants.isPassive(lifecycle(state)), state)
    }
    for state in ["created", "background"] {
      XCTAssertTrue(SessionConstants.isPassive(lifecycle(state, key: "android.app.state")), state)
    }
  }

  func testAPassiveStateGetsTheSessionWithoutRefreshingIt() {
    for make in makeProcessors {
      SessionStore.teardown()
      let manager = SessionManager()
      let session = manager.getSession()

      Thread.sleep(forTimeInterval: 0.02)
      make(manager).onEmit(logRecord: lifecycle("background"))

      XCTAssertEqual(sink.receivedLogRecords.last?.attributes[idKey], .string(session.id))
      XCTAssertEqual(manager.peekSession()?.expireTime, session.expireTime)
    }
  }

  func testForegroundRefreshesTheSession() {
    for make in makeProcessors {
      SessionStore.teardown()
      let manager = SessionManager()
      let session = manager.getSession()

      Thread.sleep(forTimeInterval: 0.02)
      make(manager).onEmit(logRecord: lifecycle("foreground"))

      XCTAssertGreaterThan(manager.peekSession()?.expireTime ?? .distantPast, session.expireTime)
    }
  }

  func testTheStartingStateStartsTheProcessesFirstSession() {
    for make in makeProcessors {
      SessionStore.teardown()
      let manager = SessionManager()

      make(manager).onEmit(logRecord: lifecycle("background"))

      let session = manager.peekSession()
      XCTAssertNotNil(session)
      XCTAssertEqual(sink.receivedLogRecords.last?.attributes[idKey], session.map { .string($0.id) })
    }
  }

  func testAPassiveStateAfterTheSessionExpiredStartsNone() {
    for make in makeProcessors {
      SessionStore.teardown()
      let manager = SessionManager(configuration: SessionConfig(sessionTimeout: 0))
      let expired = manager.getSession()
      let received = sink.receivedLogRecords.count

      make(manager).onEmit(logRecord: lifecycle("background"))

      XCTAssertNil(sink.receivedLogRecords.dropFirst(received).first?.attributes[idKey])
      XCTAssertEqual(manager.peekSession()?.id, expired.id)
    }
  }

  func testForegroundAfterTheSessionExpiredStartsANewOne() {
    for make in makeProcessors {
      SessionStore.teardown()
      let manager = SessionManager(configuration: SessionConfig(sessionTimeout: 0.05))
      let expired = manager.getSession()
      Thread.sleep(forTimeInterval: 0.1)

      make(manager).onEmit(logRecord: lifecycle("foreground"))

      XCTAssertNotEqual(manager.peekSession()?.id, expired.id)
    }
  }

  func testAResetCountsAsTheFirstAccess() {
    for make in makeProcessors {
      SessionStore.teardown()
      let manager = SessionManager(configuration: SessionConfig(sessionTimeout: 0.05))
      let reset = manager.resetSession()
      let received = sink.receivedLogRecords.count
      Thread.sleep(forTimeInterval: 0.1)

      make(manager).onEmit(logRecord: lifecycle("background"))

      XCTAssertNil(sink.receivedLogRecords.dropFirst(received).first?.attributes[idKey])
      XCTAssertEqual(manager.peekSession()?.id, reset.id)
    }
  }

  /// Pauses one sampling decision, the first by default, or several, each until `release` is
  /// signaled.
  private final class PausedSampler: SessionSampler, @unchecked Sendable {
    let deciding = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    private let pausedDecisions: Set<Int>
    private let lock = NSLock()
    private var _decisions = 0
    var decisions: Int { lock.withLock { _decisions } }

    init(pausing pausedDecision: Int = 1) {
      pausedDecisions = [pausedDecision]
    }

    init(pausingDecisions pausedDecisions: Set<Int>) {
      self.pausedDecisions = pausedDecisions
    }

    func samplingDecision(for sessionId: String) -> SessionSamplingDecision {
      let isPaused: Bool = lock.withLock {
        _decisions += 1
        return pausedDecisions.contains(_decisions)
      }
      if isPaused {
        deciding.signal()
        release.wait()
      }
      return .sampled
    }
  }

  private final class SessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _sessions: [Session?] = []
    var sessions: [Session?] { lock.withLock { _sessions } }
    func append(_ session: Session?) { lock.withLock { _sessions.append(session) } }
  }

  func testAPassiveRecordWaitsForTheFirstSamplingDecision() {
    SessionStore.teardown()
    let sampler = PausedSampler()
    let manager = SessionManager(configuration: SessionConfig(sampler: sampler))
    let box = SessionBox()
    let done = DispatchGroup()

    DispatchQueue.global().async(group: done) { _ = manager.getSession() }
    XCTAssertEqual(sampler.deciding.wait(timeout: .now() + 2), .success)
    DispatchQueue.global().async(group: done) {
      box.append(manager.sessionForPassiveAttribution(startsFirstSession: true))
    }
    Thread.sleep(forTimeInterval: 0.1)
    sampler.release.signal()

    XCTAssertEqual(done.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(box.sessions.count, 1)
    XCTAssertEqual(box.sessions.first??.id, manager.peekSession()?.id)
    XCTAssertNotNil(box.sessions.first ?? nil)
  }

  func testOnlyOneOfTwoFirstPassiveRecordsStartsTheSession() {
    SessionStore.teardown()
    let sampler = PausedSampler()
    let manager = SessionManager(configuration: SessionConfig(sampler: sampler))
    let box = SessionBox()
    let done = DispatchGroup()

    DispatchQueue.global().async(group: done) {
      box.append(manager.sessionForPassiveAttribution(startsFirstSession: true))
    }
    XCTAssertEqual(sampler.deciding.wait(timeout: .now() + 2), .success)
    DispatchQueue.global().async(group: done) {
      box.append(manager.sessionForPassiveAttribution(startsFirstSession: true))
    }
    Thread.sleep(forTimeInterval: 0.1)
    sampler.release.signal()

    XCTAssertEqual(done.wait(timeout: .now() + 2), .success)
    let session = manager.peekSession()
    XCTAssertEqual(box.sessions.map { $0?.id }, [session?.id, session?.id])
    XCTAssertEqual(sampler.decisions, 1)
    // The second record didn't refresh the session it found.
    XCTAssertEqual(session?.expireTime, session.map { $0.startTime.addingTimeInterval($0.sessionTimeout) })
  }

  func testAPassiveRecordDuringAResetGetsTheOutgoingSessionAtOnce() {
    SessionStore.teardown()
    let sampler = PausedSampler(pausing: 2)
    let manager = SessionManager(configuration: SessionConfig(sampler: sampler))
    let outgoing = manager.getSession()
    let reset = DispatchGroup()
    DispatchQueue.global().async(group: reset) { _ = manager.resetSession() }
    XCTAssertEqual(sampler.deciding.wait(timeout: .now() + 2), .success)

    let box = SessionBox()
    let passive = DispatchGroup()
    DispatchQueue.global().async(group: passive) {
      box.append(manager.sessionForPassiveAttribution(startsFirstSession: true))
    }
    // It doesn't wait for the replacement's sampler, which may need the thread it was called on.
    XCTAssertEqual(passive.wait(timeout: .now() + 0.5), .success)
    sampler.release.signal()

    XCTAssertEqual(reset.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(passive.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(box.sessions.map { $0?.id }, [outgoing.id])
  }

  func testAPassiveRecordWaitsForTheFirstAccessBeforeItsDecision() {
    SessionStore.teardown()
    let manager = SessionManager()
    // This thread is the first access, paused before it reserves the session decision.
    XCTAssertTrue(manager.claimFirstAccess())

    let box = SessionBox()
    let passive = DispatchGroup()
    DispatchQueue.global().async(group: passive) {
      box.append(manager.sessionForPassiveAttribution(startsFirstSession: true))
    }
    XCTAssertEqual(passive.wait(timeout: .now() + 0.1), .timedOut)
    let session = manager.getSession()
    manager.finishFirstAccess()

    XCTAssertEqual(passive.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(box.sessions.map { $0?.id }, [session.id])
  }

  func testAPassiveRecordTakesALiveSessionInsteadOfWaitingForTheNextDecision() {
    SessionStore.teardown()
    let sampler = PausedSampler(pausing: 2)
    let manager = SessionManager(configuration: SessionConfig(sampler: sampler))
    // This thread is the first access, still deciding, so the record waits.
    XCTAssertTrue(manager.claimFirstAccess())

    let box = SessionBox()
    let passive = DispatchGroup()
    DispatchQueue.global().async(group: passive) {
      box.append(manager.sessionForPassiveAttribution(startsFirstSession: true))
    }
    XCTAssertEqual(passive.wait(timeout: .now() + 0.1), .timedOut)
    // Another thread stores a session, then a reset starts deciding the next one and pauses.
    let live = DispatchQueue.global().sync { manager.getSession() }
    let reset = DispatchGroup()
    DispatchQueue.global().async(group: reset) { _ = manager.resetSession() }
    XCTAssertEqual(sampler.deciding.wait(timeout: .now() + 2), .success)
    manager.finishFirstAccess()

    let result = passive.wait(timeout: .now() + 1)
    sampler.release.signal()
    XCTAssertEqual(reset.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(result, .success)
    XCTAssertEqual(box.sessions.map { $0?.id }, [live.id])
  }

  func testAPassiveRecordDoesNotWaitForAResetQueuedBeforeIt() {
    SessionStore.teardown()
    let sampler = PausedSampler(pausingDecisions: [1, 2])
    let manager = SessionManager(configuration: SessionConfig(sampler: sampler))
    let first = SessionBox()
    let access = DispatchGroup()
    DispatchQueue.global().async(group: access) { first.append(manager.getSession()) }
    XCTAssertEqual(sampler.deciding.wait(timeout: .now() + 2), .success)
    // A reset queues for the next decision, then a record queues behind it for the first one.
    let reset = DispatchGroup()
    DispatchQueue.global().async(group: reset) { _ = manager.resetSession() }
    Thread.sleep(forTimeInterval: 0.1)
    let box = SessionBox()
    let passive = DispatchGroup()
    DispatchQueue.global().async(group: passive) {
      box.append(manager.sessionForPassiveAttribution(startsFirstSession: true))
    }
    Thread.sleep(forTimeInterval: 0.1)
    sampler.release.signal()

    // The reset is now deciding; the record takes the first session without waiting for it.
    XCTAssertEqual(sampler.deciding.wait(timeout: .now() + 2), .success)
    let result = passive.wait(timeout: .now() + 0.5)
    sampler.release.signal()
    XCTAssertEqual(access.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(reset.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(result, .success)
    XCTAssertEqual(box.sessions.map { $0?.id }, first.sessions.map { $0?.id })
  }

  func testTheFirstPassiveRecordKeepsARestoredSessionWithoutRefreshingIt() throws {
    for make in makeProcessors {
      SessionStore.teardown()
      let persistence = TestSessionPersistence()
      let original = try SessionManager(configuration: SessionConfig(), persistence: persistence).getSession()
      let manager = try SessionManager(configuration: SessionConfig(), persistence: persistence)
      let restored = try XCTUnwrap(manager.peekSession())
      XCTAssertEqual(restored.id, original.id)

      Thread.sleep(forTimeInterval: 0.02)
      make(manager).onEmit(logRecord: lifecycle("background"))

      XCTAssertEqual(sink.receivedLogRecords.last?.attributes[idKey], .string(original.id))
      XCTAssertEqual(manager.peekSession()?.expireTime, restored.expireTime)
    }
  }

  /// Records whether an observer of the first session saw a passive record finish first.
  private final class ObserverResult: @unchecked Sendable {
    private let lock = NSLock()
    private var _results: [DispatchTimeoutResult] = []
    var results: [DispatchTimeoutResult] { lock.withLock { _results } }
    func append(_ result: DispatchTimeoutResult) { lock.withLock { _results.append(result) } }
  }

  func testAPassiveRecordDoesNotWaitForTheFirstAccessToPublishItsSession() {
    SessionStore.teardown()
    let sampler = PausedSampler()
    let manager = SessionManager(configuration: SessionConfig(sampler: sampler))
    let box = SessionBox()
    let observed = ObserverResult()
    let passive = DispatchGroup()
    // Like an observer that needs the main thread while a lifecycle record waits there.
    let token = NotificationCenter.default.addObserver(forName: SessionEventNotification, object: nil, queue: nil) { _ in
      observed.append(passive.wait(timeout: .now() + 1))
    }
    defer { NotificationCenter.default.removeObserver(token) }

    let access = DispatchGroup()
    DispatchQueue.global().async(group: access) { _ = manager.getSession() }
    XCTAssertEqual(sampler.deciding.wait(timeout: .now() + 2), .success)
    DispatchQueue.global().async(group: passive) {
      box.append(manager.sessionForPassiveAttribution(startsFirstSession: true))
    }
    Thread.sleep(forTimeInterval: 0.1)
    sampler.release.signal()

    XCTAssertEqual(access.wait(timeout: .now() + 3), .success)
    XCTAssertEqual(passive.wait(timeout: .now() + 2), .success)
    XCTAssertEqual(observed.results, [.success])
    XCTAssertEqual(box.sessions.map { $0?.id }, [manager.peekSession()?.id])
    XCTAssertNotNil(box.sessions.first ?? nil)
  }

  func testAPassiveRecordDoesNotWaitForTheFirstAccessWhenAnObserverEndsItsSession() {
    assertAPassiveRecordDoesNotWaitForTheFirstAccess(configuration: SessionConfig()) { manager in
      manager.endSession()
    }
  }

  func testAPassiveRecordDoesNotWaitForTheFirstAccessWhenItsSessionExpires() {
    assertAPassiveRecordDoesNotWaitForTheFirstAccess(configuration: SessionConfig(sessionTimeout: 0.05)) { _ in
      Thread.sleep(forTimeInterval: 0.1)
    }
  }

  /// An observer of the first session leaves no live session, then starts a lifecycle record and
  /// waits for it, like an observer that needs the thread where the record waits.
  private func assertAPassiveRecordDoesNotWaitForTheFirstAccess(
    configuration: SessionConfig,
    file: StaticString = #filePath,
    line: UInt = #line,
    observerFirst: @escaping @Sendable (SessionManager) -> Void
  ) {
    SessionStore.teardown()
    let manager = SessionManager(configuration: configuration)
    let box = SessionBox()
    let observed = ObserverResult()
    let passive = DispatchGroup()
    let token = NotificationCenter.default.addObserver(forName: SessionEventNotification, object: nil, queue: nil) { _ in
      observerFirst(manager)
      DispatchQueue.global().async(group: passive) {
        box.append(manager.sessionForPassiveAttribution(startsFirstSession: true))
      }
      observed.append(passive.wait(timeout: .now() + 1))
    }
    defer { NotificationCenter.default.removeObserver(token) }

    let access = DispatchGroup()
    DispatchQueue.global().async(group: access) { _ = manager.getSession() }

    XCTAssertEqual(access.wait(timeout: .now() + 3), .success, file: file, line: line)
    XCTAssertEqual(passive.wait(timeout: .now() + 2), .success, file: file, line: line)
    XCTAssertEqual(observed.results, [.success], file: file, line: line)
    XCTAssertEqual(box.sessions.count, 1, file: file, line: line)
    XCTAssertNil(box.sessions.first ?? nil, file: file, line: line)
  }

  /// Asks for a lifecycle record's session from inside its sampling decision.
  private final class LifecycleRecordingSampler: SessionSampler, @unchecked Sendable {
    weak var manager: SessionManager?
    let box = SessionBox()

    func samplingDecision(for sessionId: String) -> SessionSamplingDecision {
      box.append(manager?.sessionForPassiveAttribution(startsFirstSession: true))
      return .sampled
    }
  }

  func testASamplerDoesNotWaitForAFirstAccessThatWaitsForIt() {
    SessionStore.teardown()
    let sampler = LifecycleRecordingSampler()
    let manager = SessionManager(configuration: SessionConfig(sampler: sampler))
    sampler.manager = manager
    // This thread is the first access, paused before it reserves the session decision.
    XCTAssertTrue(manager.claimFirstAccess())

    let access = DispatchGroup()
    DispatchQueue.global().async(group: access) { _ = manager.getSession() }
    XCTAssertEqual(access.wait(timeout: .now() + 2), .success)
    manager.finishFirstAccess()

    XCTAssertEqual(sampler.box.sessions.count, 1)
    XCTAssertNil(sampler.box.sessions.first ?? nil)
  }
}
