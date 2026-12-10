/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

#if CrashReporting

import XCTest
import OpenTelemetrySdk
import OpenTelemetryApi
@testable import Sessions
@testable import Crash

#if canImport(KSCrashRecording)
  import KSCrashRecording
#elseif canImport(KSCrash)
  import KSCrash
#endif

final class KSCrashInstrumentationTests: XCTestCase {
  /// KSCrash's default monitors, minus the watchdog. KSCrash is installed into the shared test
  /// process, where every later test that blocks the main thread while it waits looks like a hang.
  /// Capturing a hang pauses every thread to write a full report, which stalls unrelated suites
  /// for minutes under Thread Sanitizer. Apps keep the default monitors.
  static func testConfig() -> KSCrashInstrumentationConfig {
    let config = KSCrashInstrumentationConfig()
    config.monitors.remove(.watchdog)
    return config
  }

  override func setUp() {
    super.setUp()
  }

  override func tearDown() {
    NotificationCenter.default.removeObserver(self)
    super.tearDown()
  }

  /// Writes a non-fatal report and returns its `user` section, where KSCrash merges the cached
  /// crash context. KSCrash keeps no readable copy of it, so a report is the only way to see it.
  static func reportedUserInfo() -> [String: Any]? {
    guard let store = KSCrashInstrumentation.reporter.reportStore else {
      return nil
    }
    // Stored crashes from install are processed on `queue`; let them finish so they don't race.
    KSCrashInstrumentation.queue.sync {}
    let existingIDs = Set(store.reportIDs.compactMap { $0 as? Int64 })
    KSCrashInstrumentation.reporter.reportUserException(
      "crash-context-probe",
      reason: nil,
      language: nil,
      lineOfCode: nil,
      stackTrace: nil,
      logAllThreads: false,
      terminateProgram: false
    )
    let newIDs = store.reportIDs.compactMap { $0 as? Int64 }.filter { !existingIDs.contains($0) }
    defer { newIDs.forEach { store.deleteReport(with: $0) } }
    guard let id = newIDs.first, let report = store.report(for: id) else {
      return nil
    }
    return report.value["user"] as? [String: Any]
  }

  // Sorts after `testInstallMethod`: KSCrash only records the crash context once installed.
  func testReporterCachesCrashContext() {
    KSCrashInstrumentation.install(config: Self.testConfig())
    let session = Session(
      id: "cache-session-id",
      expireTime: Date(timeIntervalSinceNow: 1800),
      previousId: "cache-prev-id"
    )

    KSCrashInstrumentation.queue.sync { KSCrashInstrumentation.cacheCrashContext(session: session) }

    let userInfo = Self.reportedUserInfo()
    XCTAssertEqual(userInfo?[SemanticConventions.Session.id.rawValue] as? String, "cache-session-id")
    XCTAssertEqual(userInfo?[SemanticConventions.Session.previousId.rawValue] as? String, "cache-prev-id")
  }

  func testReporterDropsStalePreviousSessionId() {
    KSCrashInstrumentation.install(config: Self.testConfig())
    let first = Session(id: "first-session", expireTime: Date(timeIntervalSinceNow: 1800), previousId: "older-session")
    let second = Session(id: "second-session", expireTime: Date(timeIntervalSinceNow: 1800))

    KSCrashInstrumentation.queue.sync {
      KSCrashInstrumentation.cacheCrashContext(session: first)
      KSCrashInstrumentation.cacheCrashContext(session: second)
    }

    let userInfo = Self.reportedUserInfo()
    XCTAssertEqual(userInfo?[SemanticConventions.Session.id.rawValue] as? String, "second-session")
    XCTAssertNil(userInfo?[SemanticConventions.Session.previousId.rawValue])
  }

  func testReporterConfiguration() {
    XCTAssertNotNil(KSCrashInstrumentation.reporter)
  }

  func testMaxStackTraceBytes() {
    XCTAssertEqual(KSCrashInstrumentation.maxStackTraceBytes, 25 * 1024)
  }

  func testExtractBackupMessageWithExceptionType() {
    let stackTrace = """
    Exception Type:  EXC_BREAKPOINT (SIGTRAP)
    Thread 0 Crashed:
    0   libswiftCore.dylib            0x000000019ed5c8c4 $ss17_assertionFailure + 172
    """

    let result = KSCrashInstrumentation.extractBackupMessage(from: stackTrace)
    XCTAssertEqual(result, "EXC_BREAKPOINT (SIGTRAP) at libswiftCore.dylib + 172")
  }

  func testExtractBackupMessageWithBadAccess() {
    let stackTrace = """
    Exception Type:  EXC_BAD_ACCESS (SIGSEGV)
    Thread 2 Crashed:
    0   MyApp                         0x0000000104abc123 main + 456
    """

    let result = KSCrashInstrumentation.extractBackupMessage(from: stackTrace)
    XCTAssertEqual(result, "EXC_BAD_ACCESS (SIGSEGV) at MyApp + 456")
  }

  func testExtractBackupMessageWithoutExceptionType() {
    let stackTrace = """
    Thread 0 Crashed:
    0   libswiftCore.dylib            0x000000019ed5c8c4 $ss17_assertionFailure + 172
    """

    let result = KSCrashInstrumentation.extractBackupMessage(from: stackTrace)
    XCTAssertEqual(result, "Unknown exception at libswiftCore.dylib + 172")
  }

  func testExtractBackupMessageWithDifferentThread() {
    let stackTrace = """
    Exception Type:  EXC_CRASH (SIGABRT)
    Thread 5 Crashed:
    0   SomeFramework                 0x00000001f14e1a90 someFunction + 8
    """

    let result = KSCrashInstrumentation.extractBackupMessage(from: stackTrace)
    XCTAssertEqual(result, "EXC_CRASH (SIGABRT) at SomeFramework + 8")
    // The same crash on another thread must produce the same message, so it groups together.
    let onThreadZero = stackTrace.replacingOccurrences(of: "Thread 5 Crashed:", with: "Thread 0 Crashed:")
    XCTAssertEqual(KSCrashInstrumentation.extractBackupMessage(from: onThreadZero), result)
  }

  func testExtractBackupMessageEdgeCases() {
    XCTAssertEqual(KSCrashInstrumentation.extractBackupMessage(from: ""), "Unknown exception at unknown location")
    XCTAssertEqual(KSCrashInstrumentation.extractBackupMessage(from: "Thread Crashed:\n0   SomeFramework"), "Unknown exception at unknown location")

    let noThreadCrashed = "Some other content\nThread 1:\n0   libsystem_kernel.dylib"
    XCTAssertEqual(KSCrashInstrumentation.extractBackupMessage(from: noThreadCrashed), "Unknown exception at unknown location")
  }

  func testExtractBackupMessageWithWhitespaceHandling() {
    let stackTrace = """
    Exception Type:  EXC_BAD_ACCESS (SIGSEGV)
    Thread 2 Crashed:
    0     MyFramework     \t\t\t    0x123456789    myFunction    +    123
    """

    let result = KSCrashInstrumentation.extractBackupMessage(from: stackTrace)
    XCTAssertEqual(result, "EXC_BAD_ACCESS (SIGSEGV) at MyFramework + 123")
  }

  func testExtractBackupMessageWithExceptionTypeOnly() {
    let stackTrace = """
    Exception Type:  EXC_CRASH (SIGABRT)
    """

    let result = KSCrashInstrumentation.extractBackupMessage(from: stackTrace)
    XCTAssertEqual(result, "EXC_CRASH (SIGABRT) at unknown location")
  }

  func testRecoverCrashContextSuccess() {
    let mockLogBuilder = MockLogRecordBuilder()
    let initialAttributes: [String: AttributeValue] = [:]

    let rawCrash: [String: Any] = [
      "report": ["timestamp": "2025-10-28T21:38:55.554842Z"],
      "user": [
        SemanticConventions.Session.id.rawValue: "test-session-id",
        SemanticConventions.Session.previousId.rawValue: "test-prev-session-id"
      ]
    ]

    let result = KSCrashInstrumentation.recoverCrashContext(
      from: rawCrash,
      log: mockLogBuilder,
      attributes: initialAttributes
    )

    XCTAssertEqual(result[SemanticConventions.Session.id.rawValue]?.description, "test-session-id")
    XCTAssertEqual(result[SemanticConventions.Session.previousId.rawValue]?.description, "test-prev-session-id")
    XCTAssertEqual(result[KSCrashInstrumentation.contextRecoveredKey], .bool(true))
    XCTAssertEqual(mockLogBuilder.timestamp?.timeIntervalSince1970 ?? 0, 1761687535.554842, accuracy: 0.001)
  }

  func testTimestampIsKeptWhenOnlyTheSessionIsMissing() {
    let builder = MockLogRecordBuilder()
    let rawCrash: [String: Any] = ["report": ["timestamp": "2025-10-28T21:38:55.554842Z"]]

    let result = KSCrashInstrumentation.recoverCrashContext(from: rawCrash, log: builder, attributes: [:])

    XCTAssertEqual(result[KSCrashInstrumentation.contextRecoveredKey], .bool(false))
    XCTAssertNil(result[SemanticConventions.Session.id.rawValue])
    XCTAssertEqual(builder.timestamp?.timeIntervalSince1970 ?? 0, 1761687535.554842, accuracy: 0.001)
  }

  func testSessionIsKeptButContextNotRecoveredWhenOnlyTheTimestampIsMissing() {
    let builder = MockLogRecordBuilder()
    let rawCrash: [String: Any] = ["user": [SemanticConventions.Session.id.rawValue: "test-session-id"]]
    let before = Date()

    let result = KSCrashInstrumentation.recoverCrashContext(from: rawCrash, log: builder, attributes: [:])

    XCTAssertEqual(result[KSCrashInstrumentation.contextRecoveredKey], .bool(false))
    XCTAssertEqual(result[SemanticConventions.Session.id.rawValue], .string("test-session-id"))
    XCTAssertGreaterThanOrEqual(builder.timestamp ?? .distantPast, before)
  }

  func testRecoverCrashContextNoSessionId() {
    let mockLogBuilder = MockLogRecordBuilder()
    let initialAttributes: [String: AttributeValue] = [:]

    let result = KSCrashInstrumentation.recoverCrashContext(from: [:], log: mockLogBuilder, attributes: initialAttributes)
    XCTAssertNil(result[SemanticConventions.Session.id.rawValue])
    XCTAssertEqual(result[KSCrashInstrumentation.contextRecoveredKey], .bool(false))
  }

  func testRecoverCrashContextMissingPreviousSessionId() {
    let mockLogBuilder = MockLogRecordBuilder()
    let initialAttributes: [String: AttributeValue] = [:]

    let rawCrash: [String: Any] = [
      "report": ["timestamp": "2025-10-28T21:38:55.554842Z"],
      "user": [SemanticConventions.Session.id.rawValue: "test-session-id"]
    ]

    let result = KSCrashInstrumentation.recoverCrashContext(
      from: rawCrash,
      log: mockLogBuilder,
      attributes: initialAttributes
    )

    XCTAssertEqual(result[SemanticConventions.Session.id.rawValue]?.description, "test-session-id")
    XCTAssertNil(result[SemanticConventions.Session.previousId.rawValue])
  }

  // KSCrash stitches the run's user info into a non-fatal report when it writes it, so a later
  // session rollover must not move the report to the new session.
  func testNonFatalReportKeepsTheSessionItWasWrittenIn() {
    KSCrashInstrumentation.install(config: Self.testConfig())
    guard let store = KSCrashInstrumentation.reporter.reportStore else {
      return XCTFail("no report store")
    }
    KSCrashInstrumentation.queue.sync {}
    let first = Session(id: "first", expireTime: Date(timeIntervalSinceNow: 1800))
    let second = Session(id: "second", expireTime: Date(timeIntervalSinceNow: 1800), previousId: "first")

    KSCrashInstrumentation.queue.sync { KSCrashInstrumentation.cacheCrashContext(session: first) }
    let existing = Set(store.reportIDs.compactMap { $0 as? Int64 })
    KSCrashInstrumentation.reporter.reportUserException(
      "nonfatal", reason: nil, language: nil, lineOfCode: nil,
      stackTrace: nil, logAllThreads: false, terminateProgram: false
    )
    let ids = store.reportIDs.compactMap { $0 as? Int64 }.filter { !existing.contains($0) }
    defer { ids.forEach { store.deleteReport(with: $0) } }
    KSCrashInstrumentation.queue.sync { KSCrashInstrumentation.cacheCrashContext(session: second) }

    let user = ids.first.flatMap { store.report(for: $0) }?.value["user"] as? [String: Any]
    XCTAssertEqual(user?[SemanticConventions.Session.id.rawValue] as? String, "first")
  }

  func testNotificationHandling() {
    KSCrashInstrumentation.install(config: Self.testConfig())
    KSCrashInstrumentation.queue.sync { KSCrashInstrumentation.setupNotificationObservers() }
    defer {
      KSCrashInstrumentation.queue.sync {
        for observer in KSCrashInstrumentation.observers {
          NotificationCenter.default.removeObserver(observer)
        }
        KSCrashInstrumentation.observers.removeAll()
      }
    }

    let session = Session(id: "notification-session", expireTime: Date(timeIntervalSinceNow: 1800))
    NotificationCenter.default.post(name: Notification.Name(SessionConstants.sessionEventNotification), object: session)

    // The observer hops onto `queue`, so draining it makes the update visible.
    KSCrashInstrumentation.queue.sync {}

    let userInfo = Self.reportedUserInfo()
    XCTAssertEqual(userInfo?[SemanticConventions.Session.id.rawValue] as? String, "notification-session")
  }

  func testSessionRolloverUpdatesCrashContext() throws {
    KSCrashInstrumentation.install(config: Self.testConfig())
    KSCrashInstrumentation.queue.sync { KSCrashInstrumentation.setupNotificationObservers() }
    defer {
      KSCrashInstrumentation.queue.sync {
        for observer in KSCrashInstrumentation.observers {
          NotificationCenter.default.removeObserver(observer)
        }
        KSCrashInstrumentation.observers.removeAll()
      }
    }

    let manager = try SessionManager(persistence: InMemorySessionPersistence())
    let first = manager.getSession()
    let second = manager.resetSession()
    XCTAssertNotEqual(first.id, second.id)

    // The observer hops onto `queue`, so draining it makes the update visible.
    KSCrashInstrumentation.queue.sync {}

    let userInfo = Self.reportedUserInfo()
    XCTAssertEqual(userInfo?[SemanticConventions.Session.id.rawValue] as? String, second.id)
    XCTAssertEqual(userInfo?[SemanticConventions.Session.previousId.rawValue] as? String, first.id)
  }

  func testInstallMethod() {
    XCTAssertFalse(KSCrashInstrumentation.isInstalled)
    XCTAssertNoThrow(KSCrashInstrumentation.install(config: Self.testConfig()))
    XCTAssertTrue(KSCrashInstrumentation.isInstalled)
  }

  func testProcessStoredCrashes() {
    XCTAssertNoThrow(KSCrashInstrumentation.processStoredCrashes())
  }

  func testProcessStoredCrashesRemovesOrphanedRunSidecars() throws {
    KSCrashInstrumentation.install(config: Self.testConfig())
    KSCrashInstrumentation.queue.sync {}
    let runID = String(cString: kscrash_getRunID())
    let runSidecars = try XCTUnwrap(Self.runSidecarsDirectory(containing: runID))
    let orphan = runSidecars.appendingPathComponent(UUID().uuidString.lowercased())
    try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: orphan) }

    KSCrashInstrumentation.queue.sync { KSCrashInstrumentation.processStoredCrashes() }

    XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: runSidecars.appendingPathComponent(runID).path))
  }

  /// KSCrash keeps no public copy of its install path, so find the `RunSidecars` directory that
  /// holds this run's sidecars under its default location.
  static func runSidecarsDirectory(containing runID: String) -> URL? {
    let fileManager = FileManager.default
    guard let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first,
          let installs = try? fileManager.contentsOfDirectory(
            at: caches.appendingPathComponent("KSCrash"),
            includingPropertiesForKeys: nil
          ) else {
      return nil
    }
    return installs
      .map { $0.appendingPathComponent("RunSidecars") }
      .first { fileManager.fileExists(atPath: $0.appendingPathComponent(runID).path) }
  }
}

final class InMemorySessionPersistence: SessionPersistence, @unchecked Sendable {
  private let lock = NSLock()
  private var data: Data?

  func read() -> Data? { lock.withLock { data } }

  func write(_ data: Data) -> Bool {
    lock.withLock { self.data = data }
    return true
  }

  func clear() -> Bool {
    lock.withLock { data = nil }
    return true
  }
}

// The protocol's setters return `Self`: a setter returning `LogRecordBuilder` would not implement
// the requirement, and the protocol's default (which records nothing) would run instead.
final class MockLogRecordBuilder: LogRecordBuilder {
  var timestamp: Date?
  var attributes: [String: AttributeValue] = [:]
  var eventName: String?

  func setTimestamp(_ timestamp: Date) -> Self {
    self.timestamp = timestamp
    return self
  }

  func setObservedTimestamp(_ timestamp: Date) -> Self { return self }
  func setEventName(_ name: String) -> Self {
    eventName = name
    return self
  }

  func setSeverity(_ severity: Severity) -> Self { return self }
  func setBody(_ body: AttributeValue) -> Self { return self }
  func setAttributes(_ attributes: [String: AttributeValue]) -> Self {
    self.attributes = attributes
    return self
  }

  func addAttribute(key: String, value: AttributeValue) -> Self {
    attributes[key] = value
    return self
  }

  func emit() {}
}

#endif
