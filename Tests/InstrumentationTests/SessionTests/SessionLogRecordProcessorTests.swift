import XCTest
import OpenTelemetryApi
@testable import Sessions
@testable import OpenTelemetrySdk

final class SessionLogRecordProcessorTests: XCTestCase {
  var mockSessionManager: MockSessionManager!
  var mockNextProcessor: MockLogRecordProcessor!
  var logRecordProcessor: SessionLogRecordProcessor!
  var testLogRecord: ReadableLogRecord!

  override func setUp() {
    super.setUp()
    mockSessionManager = MockSessionManager()
    mockNextProcessor = MockLogRecordProcessor()
    logRecordProcessor = SessionLogRecordProcessor(nextProcessor: mockNextProcessor, sessionManager: mockSessionManager)

    testLogRecord = ReadableLogRecord(
      resource: Resource(attributes: [:]),
      instrumentationScopeInfo: InstrumentationScopeInfo(),
      timestamp: Date(),
      observedTimestamp: Date(),
      spanContext: nil,
      severity: .info,
      body: AttributeValue.string("Test log message"),
      attributes: ["original.key": AttributeValue.string("original.value")]
    )
  }

  func testOnEmitAddsSessionAttributes() {
    let expectedSessionId = "test-session-123"
    mockSessionManager.sessionId = expectedSessionId

    logRecordProcessor.onEmit(logRecord: testLogRecord)

    XCTAssertEqual(mockNextProcessor.receivedLogRecords.count, 1)
    XCTAssertEqual(mockSessionManager.sessionAccessCount, 1)
    let enhancedRecord = mockNextProcessor.receivedLogRecords[0]

    if case let .string(sessionId) = enhancedRecord.attributes[SemanticConventions.Session.id.rawValue] {
      XCTAssertEqual(sessionId, expectedSessionId)
    } else {
      XCTFail("Expected session.id attribute to be a string value")
    }
  }

  func testOnEmitAppliesProviderLogLimitsToSessionAttributes() {
    mockSessionManager.sessionId = "test-session"
    let provider = LoggerProviderBuilder().with(logLimits: LogLimits(maxAttributeCount: 1))
      .with(processors: [logRecordProcessor]).build()

    provider.get(instrumentationScopeName: "test").logRecordBuilder()
      .setAttributes(["original.key": AttributeValue.string("original.value")])
      .emit()

    XCTAssertEqual(mockNextProcessor.receivedLogRecords.count, 1)
    XCTAssertEqual(mockNextProcessor.receivedLogRecords.first?.attributes, ["original.key": AttributeValue.string("original.value")])
  }

  func testOnEmitRefreshesSessionActivity() {
    SessionStore.teardown()
    defer { SessionStore.teardown() }
    let manager = SessionManager()
    let session = manager.getSession()
    let processor = SessionLogRecordProcessor(
      nextProcessor: mockNextProcessor,
      sessionManager: manager
    )

    Thread.sleep(forTimeInterval: 0.01)
    processor.onEmit(logRecord: testLogRecord)

    XCTAssertGreaterThan(manager.peekSession()?.expireTime ?? .distantPast, session.expireTime)
  }

  func testOnEmitPreservesOriginalAttributes() {
    mockSessionManager.sessionId = "test-session"

    logRecordProcessor.onEmit(logRecord: testLogRecord)

    let enhancedRecord = mockNextProcessor.receivedLogRecords[0]

    if case let .string(originalValue) = enhancedRecord.attributes["original.key"] {
      XCTAssertEqual(originalValue, "original.value")
    } else {
      XCTFail("Expected original.key attribute to be preserved")
    }

    XCTAssertEqual(enhancedRecord.resource.attributes, testLogRecord.resource.attributes)
    XCTAssertEqual(enhancedRecord.instrumentationScopeInfo.name, testLogRecord.instrumentationScopeInfo.name)
    XCTAssertEqual(enhancedRecord.timestamp, testLogRecord.timestamp)
    XCTAssertEqual(enhancedRecord.observedTimestamp, testLogRecord.observedTimestamp)
    XCTAssertEqual(enhancedRecord.severity, testLogRecord.severity)
    XCTAssertEqual(enhancedRecord.body?.description, testLogRecord.body?.description)
    XCTAssertEqual(enhancedRecord.spanContext, testLogRecord.spanContext)
  }

  func testOnEmitAddsPreviousSessionId() {
    let expectedSessionId = "current-session-123"
    let expectedPreviousSessionId = "previous-session-456"
    mockSessionManager.sessionId = expectedSessionId
    mockSessionManager.previousSessionId = expectedPreviousSessionId

    logRecordProcessor.onEmit(logRecord: testLogRecord)

    let enhancedRecord = mockNextProcessor.receivedLogRecords[0]

    if case let .string(sessionId) = enhancedRecord.attributes[SemanticConventions.Session.id.rawValue] {
      XCTAssertEqual(sessionId, expectedSessionId)
    } else {
      XCTFail("Expected session.id attribute to be a string value")
    }

    if case let .string(previousSessionId) = enhancedRecord.attributes[SemanticConventions.Session.previousId.rawValue] {
      XCTAssertEqual(previousSessionId, expectedPreviousSessionId)
    } else {
      XCTFail("Expected session.previous_id attribute to be a string value")
    }
  }

  func testOnEmitWithoutPreviousSessionId() {
    let expectedSessionId = "current-session-123"
    mockSessionManager.sessionId = expectedSessionId
    mockSessionManager.previousSessionId = nil

    logRecordProcessor.onEmit(logRecord: testLogRecord)

    let enhancedRecord = mockNextProcessor.receivedLogRecords[0]

    if case let .string(sessionId) = enhancedRecord.attributes[SemanticConventions.Session.id.rawValue] {
      XCTAssertEqual(sessionId, expectedSessionId)
    } else {
      XCTFail("Expected session.id attribute to be a string value")
    }

    XCTAssertNil(enhancedRecord.attributes[SemanticConventions.Session.previousId.rawValue], "Previous session ID should not be set when nil")
  }

  func testOnEmitWithDifferentSessionIds() {
    mockSessionManager.sessionId = "session-1"
    logRecordProcessor.onEmit(logRecord: testLogRecord)

    mockSessionManager.sessionId = "session-2"
    logRecordProcessor.onEmit(logRecord: testLogRecord)

    XCTAssertEqual(mockNextProcessor.receivedLogRecords.count, 2)

    if case let .string(sessionId1) = mockNextProcessor.receivedLogRecords[0].attributes[SemanticConventions.Session.id.rawValue] {
      XCTAssertEqual(sessionId1, "session-1")
    } else {
      XCTFail("Expected first log record to have session-1")
    }

    if case let .string(sessionId2) = mockNextProcessor.receivedLogRecords[1].attributes[SemanticConventions.Session.id.rawValue] {
      XCTAssertEqual(sessionId2, "session-2")
    } else {
      XCTFail("Expected second log record to have session-2")
    }
  }

  func testShutdownDelegatesToNextProcessor() {
    let result = logRecordProcessor.shutdown(explicitTimeout: 5.0)

    XCTAssertEqual(result, .success)
    XCTAssertEqual(mockNextProcessor.shutdownCalls.count, 1)
    XCTAssertEqual(mockNextProcessor.shutdownCalls[0], 5.0)
  }

  func testForceFlushDelegatesToNextProcessor() {
    let result = logRecordProcessor.forceFlush(explicitTimeout: 5.0)

    XCTAssertEqual(result, .success)
    XCTAssertEqual(mockNextProcessor.forceFlushCalls.count, 1)
    XCTAssertEqual(mockNextProcessor.forceFlushCalls[0], 5.0)
  }

  func testShutdownPropagatesNilTimeout() {
    _ = logRecordProcessor.shutdown(explicitTimeout: nil)

    XCTAssertEqual(mockNextProcessor.shutdownCalls.count, 1)
    XCTAssertNil(mockNextProcessor.shutdownCalls[0])
  }

  func testForceFlushPropagatesNilTimeout() {
    _ = logRecordProcessor.forceFlush(explicitTimeout: nil)

    XCTAssertEqual(mockNextProcessor.forceFlushCalls.count, 1)
    XCTAssertNil(mockNextProcessor.forceFlushCalls[0])
  }

  func testShutdownPropagatesFailureFromNextProcessor() {
    mockNextProcessor.shutdownResult = .failure

    let result = logRecordProcessor.shutdown(explicitTimeout: 5.0)

    XCTAssertEqual(result, .failure)
  }

  func testForceFlushPropagatesFailureFromNextProcessor() {
    mockNextProcessor.forceFlushResult = .failure

    let result = logRecordProcessor.forceFlush(explicitTimeout: 5.0)

    XCTAssertEqual(result, .failure)
  }

  /// End-to-end coverage for the reported case: a real batching processor behind the session
  /// processor must still be reachable by `forceFlush` and `shutdown`. The session processor is
  /// the only handle the caller has, since `LoggerProviderSdk` exposes neither operation.
  private func makeBatchingProvider(exporter: LogRecordExporter) -> (LoggerProviderSdk, SessionLogRecordProcessor) {
    let batch = BatchLogRecordProcessor(logRecordExporter: exporter, scheduleDelay: 60)
    let session = SessionLogRecordProcessor(nextProcessor: batch, sessionManager: MockSessionManager())
    return (LoggerProviderBuilder().with(processors: [session]).build(), session)
  }

  func testForceFlushExportsRecordsQueuedInWrappedBatchProcessor() {
    let exporter = InMemoryLogRecordExporter()
    let (provider, session) = makeBatchingProvider(exporter: exporter)
    defer { _ = session.shutdown(explicitTimeout: nil) }

    provider.get(instrumentationScopeName: "test")
      .logRecordBuilder()
      .setBody(.string("hello"))
      .emit()

    XCTAssertTrue(exporter.getFinishedLogRecords().isEmpty, "Record should still be queued in the batch processor")

    let result = session.forceFlush(explicitTimeout: 5.0)

    XCTAssertEqual(result, .success)
    XCTAssertEqual(exporter.getFinishedLogRecords().count, 1)
    XCTAssertEqual(exporter.getFinishedLogRecords()[0].body?.description, "hello")
  }

  func testShutdownExportsRecordsQueuedInWrappedBatchProcessor() {
    let exporter = CountingLogRecordExporter()
    let (provider, session) = makeBatchingProvider(exporter: exporter)

    provider.get(instrumentationScopeName: "test")
      .logRecordBuilder()
      .setBody(.string("goodbye"))
      .emit()

    XCTAssertEqual(exporter.exportedCount, 0, "Record should still be queued in the batch processor")

    let result = session.shutdown(explicitTimeout: 5.0)

    XCTAssertEqual(result, .success)
    XCTAssertEqual(exporter.exportedCount, 1, "Shutdown should drain the wrapped batch processor")
  }

  func testSessionStartEventPreservesExistingAttributes() {
    let sessionStartRecord = ReadableLogRecord(
      resource: Resource(attributes: [:]),
      instrumentationScopeInfo: InstrumentationScopeInfo(),
      timestamp: Date(),
      observedTimestamp: Date(),
      spanContext: nil,
      severity: .info,
      body: AttributeValue.string("session.start"),
      attributes: [
        SemanticConventions.Session.id.rawValue: AttributeValue.string("existing-session-123"),
        SemanticConventions.Session.previousId.rawValue: AttributeValue.string("existing-previous-456")
      ],
      eventName: SessionConstants.sessionStartEvent
    )

    mockSessionManager.sessionId = "current-session-999"
    logRecordProcessor.onEmit(logRecord: sessionStartRecord)

    let enhancedRecord = mockNextProcessor.receivedLogRecords[0]

    if case let .string(sessionId) = enhancedRecord.attributes[SemanticConventions.Session.id.rawValue] {
      XCTAssertEqual(sessionId, "existing-session-123", "Should preserve existing session ID for session.start")
    } else {
      XCTFail("Expected existing session.id to be preserved")
    }

    if case let .string(previousId) = enhancedRecord.attributes[SemanticConventions.Session.previousId.rawValue] {
      XCTAssertEqual(previousId, "existing-previous-456", "Should preserve existing previous session ID")
    } else {
      XCTFail("Expected existing session.previous_id to be preserved")
    }
    XCTAssertEqual(mockSessionManager.sessionAccessCount, 0)
  }

  func testSessionEndEventPreservesExistingAttributes() {
    let sessionEndRecord = ReadableLogRecord(
      resource: Resource(attributes: [:]),
      instrumentationScopeInfo: InstrumentationScopeInfo(),
      timestamp: Date(),
      observedTimestamp: Date(),
      spanContext: nil,
      severity: .info,
      body: AttributeValue.string("session.end"),
      attributes: [
        SemanticConventions.Session.id.rawValue: AttributeValue.string("ending-session-789")
      ],
      eventName: SessionConstants.sessionEndEvent
    )

    mockSessionManager.sessionId = "current-session-999"
    logRecordProcessor.onEmit(logRecord: sessionEndRecord)

    let enhancedRecord = mockNextProcessor.receivedLogRecords[0]

    if case let .string(sessionId) = enhancedRecord.attributes[SemanticConventions.Session.id.rawValue] {
      XCTAssertEqual(sessionId, "ending-session-789", "Should preserve existing session ID for session.end")
    } else {
      XCTFail("Expected existing session.id to be preserved")
    }
    XCTAssertNil(enhancedRecord.attributes[SemanticConventions.Session.previousId.rawValue])
    XCTAssertEqual(mockSessionManager.sessionAccessCount, 0)
  }

  func testApplicationEventsUsingLifecycleNamesStillGetSessionAttributes() {
    mockSessionManager.sessionId = "current-session-123"

    for eventName in [SessionConstants.sessionStartEvent, SessionConstants.sessionEndEvent] {
      let applicationRecord = ReadableLogRecord(
        resource: Resource(attributes: [:]),
        instrumentationScopeInfo: InstrumentationScopeInfo(),
        timestamp: Date(),
        observedTimestamp: Date(),
        spanContext: nil,
        severity: .info,
        body: AttributeValue.string("application event"),
        attributes: [:],
        eventName: eventName
      )
      logRecordProcessor.onEmit(logRecord: applicationRecord)
    }

    XCTAssertEqual(mockSessionManager.sessionAccessCount, 2)
    for record in mockNextProcessor.receivedLogRecords {
      XCTAssertEqual(
        record.attributes[SemanticConventions.Session.id.rawValue],
        AttributeValue.string("current-session-123")
      )
    }
  }

  func testSessionEndEventDoesNotInheritCurrentSessionPreviousId() {
    // The session.end for the very first session has no predecessor. The
    // current session's previous_id is that ending session itself, so copying
    // it over would mark the session as its own predecessor.
    let sessionEndRecord = ReadableLogRecord(
      resource: Resource(attributes: [:]),
      instrumentationScopeInfo: InstrumentationScopeInfo(),
      timestamp: Date(),
      observedTimestamp: Date(),
      spanContext: nil,
      severity: .info,
      body: AttributeValue.string("session.end"),
      attributes: [
        SemanticConventions.Session.id.rawValue: AttributeValue.string("ending-session-789")
      ]
    )

    mockSessionManager.sessionId = "current-session-999"
    mockSessionManager.previousSessionId = "ending-session-789"
    logRecordProcessor.onEmit(logRecord: sessionEndRecord)

    let enhancedRecord = mockNextProcessor.receivedLogRecords[0]
    XCTAssertEqual(enhancedRecord.attributes[SemanticConventions.Session.id.rawValue], AttributeValue.string("ending-session-789"))
    XCTAssertNil(enhancedRecord.attributes[SemanticConventions.Session.previousId.rawValue],
                 "session.previous_id must not be filled in from the current session")
  }

  func testDataIsPreserved() {
    let logRecordWithEventName = ReadableLogRecord(
      resource: Resource(attributes: [:]),
      instrumentationScopeInfo: InstrumentationScopeInfo(),
      timestamp: Date(),
      observedTimestamp: Date(),
      spanContext: nil,
      severity: .info,
      body: AttributeValue.string("Test log message"),
      attributes: ["test.key": AttributeValue.string("test.value")],
      eventName: "user.login"
    )

    mockSessionManager.sessionId = "test-session-123"
    logRecordProcessor.onEmit(logRecord: logRecordWithEventName)

    XCTAssertEqual(mockNextProcessor.receivedLogRecords.count, 1)
    let enhancedRecord = mockNextProcessor.receivedLogRecords[0]

    // Verify all fields are preserved
    XCTAssertEqual(enhancedRecord.eventName, "user.login", "EventName should be preserved")
    XCTAssertEqual(enhancedRecord.resource.attributes, logRecordWithEventName.resource.attributes)
    XCTAssertEqual(enhancedRecord.instrumentationScopeInfo.name, logRecordWithEventName.instrumentationScopeInfo.name)
    XCTAssertEqual(enhancedRecord.timestamp, logRecordWithEventName.timestamp)
    XCTAssertEqual(enhancedRecord.observedTimestamp, logRecordWithEventName.observedTimestamp)
    XCTAssertEqual(enhancedRecord.severity, logRecordWithEventName.severity)
    XCTAssertEqual(enhancedRecord.body?.description, logRecordWithEventName.body?.description)
    XCTAssertEqual(enhancedRecord.spanContext, logRecordWithEventName.spanContext)

    // Verify session attributes were added
    if case let .string(sessionId) = enhancedRecord.attributes[SemanticConventions.Session.id.rawValue] {
      XCTAssertEqual(sessionId, "test-session-123")
    } else {
      XCTFail("Expected session.id attribute to be added")
    }

    // Verify original attributes preserved
    if case let .string(testValue) = enhancedRecord.attributes["test.key"] {
      XCTAssertEqual(testValue, "test.value")
    } else {
      XCTFail("Expected original attributes to be preserved")
    }

    // Verify total attribute count (original + session attributes)
    XCTAssertEqual(enhancedRecord.attributes.count, 2, "Should have original attribute + session.id")
  }

  func testConcurrentOnEmitThreadSafety() throws {
    let mockNextProcessor = MockLogRecordProcessor()
    let expectation = XCTestExpectation(description: "Concurrent processing")
    let queue = DispatchQueue(label: "test.concurrent", attributes: .concurrent)
    let group = DispatchGroup()

    let logRecord = try XCTUnwrap(testLogRecord)
    for i in 0 ..< 10 {
      group.enter()
      queue.async {
        let sessionManager = MockSessionManager()
        sessionManager.sessionId = "session-\(i)"
        let processor = SessionLogRecordProcessor(nextProcessor: mockNextProcessor, sessionManager: sessionManager)
        processor.onEmit(logRecord: logRecord)
        group.leave()
      }
    }

    group.notify(queue: .main) {
      expectation.fulfill()
    }

    wait(for: [expectation], timeout: 5.0)

    XCTAssertEqual(mockNextProcessor.receivedLogRecords.count, 10)
    for record in mockNextProcessor.receivedLogRecords {
      XCTAssertTrue(record.attributes.keys.contains(SemanticConventions.Session.id.rawValue))
    }
  }
}

// MARK: - Mock Classes

class MockLogRecordProcessor: LogRecordProcessor, @unchecked Sendable {
  private let queue = DispatchQueue(label: "MockLogRecordProcessor")
  private var _receivedLogRecords: [ReadableLogRecord] = []
  private var _shutdownCalls: [TimeInterval?] = []
  private var _forceFlushCalls: [TimeInterval?] = []
  private var _shutdownResult: ExportResult = .success
  private var _forceFlushResult: ExportResult = .success

  var receivedLogRecords: [ReadableLogRecord] {
    return queue.sync { _receivedLogRecords }
  }

  var shutdownCalls: [TimeInterval?] {
    return queue.sync { _shutdownCalls }
  }

  var forceFlushCalls: [TimeInterval?] {
    return queue.sync { _forceFlushCalls }
  }

  var shutdownResult: ExportResult {
    get { queue.sync { _shutdownResult } }
    set { queue.sync { _shutdownResult = newValue } }
  }

  var forceFlushResult: ExportResult {
    get { queue.sync { _forceFlushResult } }
    set { queue.sync { _forceFlushResult = newValue } }
  }

  func onEmit(logRecord: ReadableLogRecord) {
    queue.sync {
      _receivedLogRecords.append(logRecord)
    }
  }

  func shutdown(explicitTimeout: TimeInterval?) -> ExportResult {
    return queue.sync {
      _shutdownCalls.append(explicitTimeout)
      return _shutdownResult
    }
  }

  func forceFlush(explicitTimeout: TimeInterval?) -> ExportResult {
    return queue.sync {
      _forceFlushCalls.append(explicitTimeout)
      return _forceFlushResult
    }
  }
}

class CountingLogRecordExporter: LogRecordExporter, @unchecked Sendable {
  private let queue = DispatchQueue(label: "CountingLogRecordExporter")
  private var _exportedCount = 0

  var exportedCount: Int {
    return queue.sync { _exportedCount }
  }

  func export(logRecords: [ReadableLogRecord], explicitTimeout: TimeInterval?) -> ExportResult {
    queue.sync { _exportedCount += logRecords.count }
    return .success
  }

  func shutdown(explicitTimeout: TimeInterval?) {}

  func forceFlush(explicitTimeout: TimeInterval?) -> ExportResult {
    return .success
  }
}
