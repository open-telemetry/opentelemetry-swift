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

  /// Pauses the first sampling decision until `release` is signaled.
  private final class PausedSampler: SessionSampler, @unchecked Sendable {
    let deciding = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var _decisions = 0
    var decisions: Int { lock.withLock { _decisions } }

    func samplingDecision(for sessionId: String) -> SessionSamplingDecision {
      let isFirst: Bool = lock.withLock {
        _decisions += 1
        return _decisions == 1
      }
      if isFirst {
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
}
