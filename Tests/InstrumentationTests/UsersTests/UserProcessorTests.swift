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
  private var suiteName: String!
  private var defaults: UserDefaults!
  private var manager: UserManager!

  override func setUpWithError() throws {
    try super.setUpWithError()
    suiteName = "UserProcessorTests.\(UUID().uuidString)"
    defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    manager = UserManager(userDefaults: defaults)
    manager.setUserHash("user-1")
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suiteName)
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
    manager.setUserHash("user-2")

    XCTAssertEqual(try attributes(of: span)[key], .string("user-1"))
  }

  func testASpanThatAlreadyCarriesAUserHashIsLeftAlone() throws {
    let span = span(UserSpanProcessor(userManager: manager)) { $0.setAttribute(key: self.key, value: "producer") }

    XCTAssertEqual(try attributes(of: span)[key], .string("producer"))
  }

  func testTheSpanProcessorReadsAManagerRegisteredAfterIt() throws {
    let previous = UserManagerProvider.getInstance()
    defer { UserManagerProvider.register(userManager: previous) }
    let processor = UserSpanProcessor()

    UserManagerProvider.register(userManager: manager)

    XCTAssertEqual(try attributes(of: span(processor))[key], .string("user-1"))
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

  func testTheLogProcessorReadsAManagerRegisteredAfterIt() {
    let previous = UserManagerProvider.getInstance()
    defer { UserManagerProvider.register(userManager: previous) }
    let next = RecordingLogRecordProcessor()
    let processor = UserLogRecordProcessor(nextProcessor: next)

    UserManagerProvider.register(userManager: manager)
    processor.onEmit(logRecord: record())

    XCTAssertEqual(next.records.map { $0.attributes[key] }, [.string("user-1")])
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
