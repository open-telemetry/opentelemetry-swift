/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import OpenTelemetryApi
@testable import OpenTelemetrySdk
@testable import Users
import XCTest

final class UserProcessorTests: XCTestCase {
  private let key = SemanticConventions.User.hash.rawValue
  private var manager: UserManager!
  private var previous: UserManager?

  override func setUpWithError() throws {
    try super.setUpWithError()
    previous = UserManagerProvider.holder.replace(with: nil)
    manager = UserManager(userDefaults: try makeDefaults())
    manager.replaceUserHash("user-1")
  }

  override func tearDown() {
    UserManagerProvider.holder.replace(with: previous)
    super.tearDown()
  }

  func testTheAttributeKey() {
    XCTAssertEqual(key, "user.hash")
  }

  // MARK: - Spans

  func testASpanCarriesTheUserHash() throws {
    XCTAssertEqual(try attributes(of: span(UserSpanProcessor(userManager: manager)))[key], .string("user-1"))
  }

  func testASpanKeepsTheUserWhoStartedIt() throws {
    let span = span(UserSpanProcessor(userManager: manager))
    manager.replaceUserHash("user-2")

    XCTAssertEqual(try attributes(of: span)[key], .string("user-1"))
  }

  func testASpanThatAlreadyCarriesAUserHashIsLeftAlone() throws {
    let span = span(UserSpanProcessor(userManager: manager)) { $0.setAttribute(key: self.key, value: "producer") }

    XCTAssertEqual(try attributes(of: span)[key], .string("producer"))
  }

  func testTheSpanProcessorReadsAManagerRegisteredAfterIt() throws {
    let processor = UserSpanProcessor()

    UserManagerProvider.register(userManager: manager)

    XCTAssertEqual(try attributes(of: span(processor))[key], .string("user-1"))
  }

  func testSpansStartedWhileTheHashChangesCarryHashesInOrder() {
    let manager = manager!
    nonisolated(unsafe) let tracer = TracerProviderBuilder().add(spanProcessor: UserSpanProcessor(userManager: manager)).build()
      .get(instrumentationName: "test")
    let key = key

    assertHashesInOrder(changing: manager) {
      let span = tracer.spanBuilder(spanName: "span").startSpan()
      return (span as? ReadableSpan)?.getAttributes()[key]
    }
  }

  func testSpansStartedWhileManagersAreRegisteredCarryOneOfTheirHashes() throws {
    let managers = try ["user-a", "user-b"].map { hash in
      let manager = UserManager(userDefaults: try makeDefaults())
      manager.replaceUserHash(hash)
      return manager
    }
    UserManagerProvider.register(userManager: managers[0])
    nonisolated(unsafe) let tracer = TracerProviderBuilder().add(spanProcessor: UserSpanProcessor()).build()
      .get(instrumentationName: "test")
    let key = key
    let seen = Recorder()
    DispatchQueue.concurrentPerform(iterations: 400) {
      if $0.isMultiple(of: 2) {
        UserManagerProvider.register(userManager: managers[$0 / 2 % 2])
      } else {
        let span = tracer.spanBuilder(spanName: "span").startSpan() as? ReadableSpan
        seen.append(span?.getAttributes()[key]?.description ?? "none")
      }
    }

    XCTAssertEqual(seen.values.count, 200)
    XCTAssertTrue(Set(seen.values).isSubset(of: ["user-a", "user-b"]), "\(Set(seen.values))")
  }

  // MARK: - Log records

  func testALogRecordCarriesTheUserHashAndItsOwnAttributes() {
    let next = RecordingLogRecordProcessor()
    UserLogRecordProcessor(nextProcessor: next, userManager: manager).onEmit(logRecord: record(["own": .string("kept")]))

    XCTAssertEqual(next.records.map { $0.attributes[key] }, [.string("user-1")])
    XCTAssertEqual(next.records.first?.attributes["own"], .string("kept"))
  }

  func testALogRecordThatAlreadyCarriesAUserHashIsLeftAlone() {
    let next = RecordingLogRecordProcessor()
    UserLogRecordProcessor(nextProcessor: next, userManager: manager).onEmit(logRecord: record([key: .string("producer")]))

    XCTAssertEqual(next.records.map { $0.attributes[key] }, [.string("producer")])
  }

  func testALogRecordAtTheAttributeCountLimitGetsNoUserHash() {
    let next = RecordingLogRecordProcessor()
    LoggerProviderBuilder().with(logLimits: LogLimits(maxAttributeCount: 1))
      .with(processors: [UserLogRecordProcessor(nextProcessor: next, userManager: manager,
                                                logLimits: LogLimits(maxAttributeCount: 1))])
      .build().get(instrumentationScopeName: "test").logRecordBuilder()
      .setAttributes(["own": .string("kept")])
      .emit()

    XCTAssertEqual(next.records.map(\.attributes), [["own": .string("kept")]])
  }

  func testALogRecordUnderAZeroAttributeLimitGetsNoUserHash() {
    let next = RecordingLogRecordProcessor()
    LoggerProviderBuilder().with(logLimits: LogLimits(maxAttributeCount: 0))
      .with(processors: [UserLogRecordProcessor(nextProcessor: next, userManager: manager,
                                                logLimits: LogLimits(maxAttributeCount: 0))])
      .build().get(instrumentationScopeName: "test").logRecordBuilder()
      .emit()

    XCTAssertEqual(next.records.map(\.attributes), [[:]])
  }

  func testTheLogProcessorTruncatesTheUserHashToTheLengthLimit() {
    let next = RecordingLogRecordProcessor()
    UserLogRecordProcessor(nextProcessor: next, userManager: manager, logLimits: LogLimits(maxAttributeLength: 4))
      .onEmit(logRecord: record())

    XCTAssertEqual(next.records.map { $0.attributes[key] }, [.string("user")])
  }

  func testTheLogProcessorReadsAManagerRegisteredAfterIt() {
    let next = RecordingLogRecordProcessor()
    let processor = UserLogRecordProcessor(nextProcessor: next)

    UserManagerProvider.register(userManager: manager)
    processor.onEmit(logRecord: record())

    XCTAssertEqual(next.records.map { $0.attributes[key] }, [.string("user-1")])
  }

  func testLogRecordsEmittedWhileTheHashChangesCarryHashesInOrder() {
    let manager = manager!
    let key = key
    let record = record()

    assertHashesInOrder(changing: manager) {
      let next = RecordingLogRecordProcessor()
      UserLogRecordProcessor(nextProcessor: next, userManager: manager).onEmit(logRecord: record)
      return next.records.first?.attributes[key]
    }
  }

  func testShutdownAndForceFlushReachTheNextProcessor() {
    let next = RecordingLogRecordProcessor(result: .failure)
    let processor = UserLogRecordProcessor(nextProcessor: next, userManager: manager)

    XCTAssertEqual(processor.forceFlush(explicitTimeout: nil), .failure)
    XCTAssertEqual(processor.shutdown(explicitTimeout: nil), .failure)
    XCTAssertEqual(next.forceFlushCount, 1)
    XCTAssertEqual(next.shutdownCount, 1)
  }

  // MARK: - Helpers

  /// One thread sets increasing hashes while others read them through a processor. Each reader must
  /// see a hash that was set, and never one older than it has already seen.
  private func assertHashesInOrder(changing manager: UserManager,
                                   file: StaticString = #filePath, line: UInt = #line,
                                   stampedHash: @escaping @Sendable () -> AttributeValue?) {
    let hashes = (0 ..< 500).map { "user-\($0)" }
    manager.replaceUserHash(hashes[0])
    let failures = Recorder()
    DispatchQueue.concurrentPerform(iterations: 8) { thread in
      if thread == 0 {
        hashes.dropFirst().forEach(manager.replaceUserHash)
        return
      }
      var latest = 0
      for _ in 0 ..< 200 {
        let stamped = stampedHash()?.description ?? "none"
        guard let index = hashes.firstIndex(of: stamped), index >= latest else {
          failures.append("\(stamped) after \(hashes[latest])")
          return
        }
        latest = index
      }
    }

    XCTAssertEqual(failures.values, [], file: file, line: line)
    XCTAssertEqual(stampedHash(), .string(hashes[hashes.count - 1]), file: file, line: line)
  }

  private func span(_ processor: UserSpanProcessor, configure: (SpanBuilder) -> Void = { _ in }) -> Span {
    let builder = TracerProviderBuilder().add(spanProcessor: processor).build()
      .get(instrumentationName: "test").spanBuilder(spanName: "span")
    configure(builder)
    return builder.startSpan()
  }

  private func attributes(of span: Span) throws -> [String: AttributeValue] {
    try XCTUnwrap(span as? ReadableSpan).getAttributes()
  }

  private func record(_ attributes: [String: AttributeValue] = [:]) -> ReadableLogRecord {
    ReadableLogRecord(resource: Resource(attributes: [:]),
                      instrumentationScopeInfo: InstrumentationScopeInfo(),
                      timestamp: Date(),
                      attributes: attributes)
  }
}

private final class RecordingLogRecordProcessor: LogRecordProcessor {
  private let result: ExportResult
  private(set) var records: [ReadableLogRecord] = []
  private(set) var shutdownCount = 0
  private(set) var forceFlushCount = 0

  init(result: ExportResult = .success) {
    self.result = result
  }

  func onEmit(logRecord: ReadableLogRecord) {
    records.append(logRecord)
  }

  func shutdown(explicitTimeout: TimeInterval?) -> ExportResult {
    shutdownCount += 1
    return result
  }

  func forceFlush(explicitTimeout: TimeInterval?) -> ExportResult {
    forceFlushCount += 1
    return result
  }
}
