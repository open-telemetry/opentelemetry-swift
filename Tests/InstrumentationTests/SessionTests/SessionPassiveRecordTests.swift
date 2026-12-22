import XCTest
import OpenTelemetryApi
@testable import Sessions
@testable import OpenTelemetrySdk

/// The periodic `app.vitals` event is emitted by the SDK on a timer, so it must not keep a session alive.
final class SessionPassiveRecordTests: XCTestCase {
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

  private func record(event: String? = "app.vitals", scope: String = "io.opentelemetry.vitals") -> ReadableLogRecord {
    ReadableLogRecord(
      resource: Resource(attributes: [:]),
      instrumentationScopeInfo: InstrumentationScopeInfo(name: scope),
      timestamp: Date(),
      observedTimestamp: Date(),
      spanContext: nil,
      severity: .info,
      body: nil,
      attributes: [:],
      eventName: event
    )
  }

  /// Both processors that attribute log records to a session.
  private var makeProcessors: [(SessionManager) -> LogRecordProcessor] {
    [{ SessionLogRecordProcessor(nextProcessor: self.sink, sessionManager: $0) },
     { SessionSamplingLogRecordProcessor(nextProcessor: self.sink, sessionManager: $0) }]
  }

  func testAnAppVitalsEventGetsTheSessionWithoutRefreshingIt() {
    for make in makeProcessors {
      SessionStore.teardown()
      let manager = SessionManager()
      let session = manager.getSession()
      let processor = make(manager)

      Thread.sleep(forTimeInterval: 0.02)
      processor.onEmit(logRecord: record())

      XCTAssertEqual(sink.receivedLogRecords.last?.attributes[idKey], .string(session.id))
      XCTAssertEqual(manager.peekSession()?.expireTime, session.expireTime)
    }
  }

  func testAnEventOfAnotherScopeOrNameRefreshesTheSession() {
    for other in [record(scope: "other"), record(event: "app.other"), record(event: nil)] {
      for make in makeProcessors {
        SessionStore.teardown()
        let manager = SessionManager()
        let session = manager.getSession()

        Thread.sleep(forTimeInterval: 0.02)
        make(manager).onEmit(logRecord: other)

        XCTAssertGreaterThan(manager.peekSession()?.expireTime ?? .distantPast, session.expireTime)
      }
    }
  }

  func testAnAppVitalsEventNeverStartsASession() {
    for make in makeProcessors {
      SessionStore.teardown()
      let manager = SessionManager()
      let processor = make(manager)
      let received = sink.receivedLogRecords.count

      processor.onEmit(logRecord: record())

      XCTAssertNil(manager.peekSession())
      // The sampling processor drops a record with no session; the other forwards it without one.
      if processor is SessionLogRecordProcessor {
        XCTAssertEqual(sink.receivedLogRecords.count, received + 1)
        XCTAssertNil(sink.receivedLogRecords.last?.attributes[idKey])
      } else {
        XCTAssertEqual(sink.receivedLogRecords.count, received)
      }
    }
  }

  func testAnAppVitalsEventAfterTheSessionExpiredHasNoSessionAndStartsNone() {
    for make in makeProcessors {
      SessionStore.teardown()
      let manager = SessionManager(configuration: SessionConfig(sessionTimeout: 0))
      let expired = manager.getSession()
      let received = sink.receivedLogRecords.count

      make(manager).onEmit(logRecord: record())

      XCTAssertNil(sink.receivedLogRecords.dropFirst(received).first?.attributes[idKey])
      XCTAssertEqual(manager.peekSession()?.id, expired.id)
    }
  }

  func testAnAppVitalsEventOfAnUnsampledSessionIsDropped() {
    SessionStore.teardown()
    let manager = SessionManager(configuration: SessionConfig(sampler: AlwaysOffSessionSampler()))
    manager.getSession()

    SessionSamplingLogRecordProcessor(nextProcessor: sink, sessionManager: manager).onEmit(logRecord: record())

    XCTAssertTrue(sink.receivedLogRecords.isEmpty)
  }

  func testAnAppVitalsEventAfterAnUnsampledSessionExpiredIsDropped() {
    SessionStore.teardown()
    let manager = SessionManager(configuration: SessionConfig(sessionTimeout: 0, sampler: AlwaysOffSessionSampler()))
    manager.getSession()

    SessionSamplingLogRecordProcessor(nextProcessor: sink, sessionManager: manager).onEmit(logRecord: record())

    XCTAssertTrue(sink.receivedLogRecords.isEmpty)
  }
}
