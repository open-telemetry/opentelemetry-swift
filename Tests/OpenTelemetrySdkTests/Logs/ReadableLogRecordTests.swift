//
// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
//

import Foundation
import OpenTelemetryApi
@testable import OpenTelemetrySdk
import XCTest

class ReadableLogRecordTests: XCTestCase {
  let processor = LogRecordProcessorMock()

  func testLogRecord() {
    let observedTimestamp = Date()
    let provider = LoggerProviderBuilder().with(logLimits: LogLimits(maxAttributeCount: 1, maxAttributeLength: 1)).with(processors: [processor]).build()
    let logger = provider.get(instrumentationScopeName: "temp")
    logger.logRecordBuilder()
      .setBody(AttributeValue.string("hello, world"))
      .setSeverity(.debug)
      .setObservedTimestamp(observedTimestamp)
      .setAttributes(["firstAttribute": AttributeValue.string("only the 'o' will be captured"), "secondAttribute": AttributeValue.string("this attribute will be dropped")])
      .emit()

    let logRecord = processor.onEmitCalledLogRecord
    XCTAssertEqual(logRecord?.observedTimestamp, observedTimestamp)
    XCTAssertEqual(logRecord?.body, AttributeValue.string("hello, world"))
    XCTAssertEqual(logRecord?.attributes.count, 1)
    let key = logRecord?.attributes.keys.first
    XCTAssertEqual(logRecord?.attributes[key!]?.description.count, 1)
  }

  func testSetAttributeDiscardsNewKeyPastMaxAttributeCount() throws {
    let provider = LoggerProviderBuilder().with(logLimits: LogLimits(maxAttributeCount: 1)).with(processors: [processor]).build()
    provider.get(instrumentationScopeName: "temp").logRecordBuilder()
      .setAttributes(["kept": AttributeValue.string("value")])
      .emit()
    var logRecord = try XCTUnwrap(processor.onEmitCalledLogRecord)

    logRecord.setAttribute(key: "added", value: "value")
    logRecord.setAttribute(key: "kept", value: "updated")

    XCTAssertEqual(logRecord.attributes, ["kept": AttributeValue.string("updated")])
  }

  func testSetAttributeTruncatesStringsPastMaxAttributeLength() throws {
    let provider = LoggerProviderBuilder().with(logLimits: LogLimits(maxAttributeLength: 3)).with(processors: [processor]).build()
    provider.get(instrumentationScopeName: "temp").logRecordBuilder().emit()
    var logRecord = try XCTUnwrap(processor.onEmitCalledLogRecord)

    logRecord.setAttribute(key: "string", value: "abcdef")
    logRecord.setAttribute(key: "array", value: AttributeValue.array(AttributeArray(values: [.string("abcdef"), .int(123456)])))

    XCTAssertEqual(logRecord.attributes, [
      "string": AttributeValue.string("abc"),
      "array": AttributeValue.array(AttributeArray(values: [.string("abc"), .int(123456)]))
    ])
  }

  @available(*, deprecated)
  func testSetAttributeTruncatesStringsInDeprecatedStringArray() throws {
    let provider = LoggerProviderBuilder().with(logLimits: LogLimits(maxAttributeLength: 3)).with(processors: [processor]).build()
    provider.get(instrumentationScopeName: "temp").logRecordBuilder().emit()
    var logRecord = try XCTUnwrap(processor.onEmitCalledLogRecord)

    logRecord.setAttribute(key: "stringArray", value: AttributeValue.stringArray(["abcdef", "ab"]))

    XCTAssertEqual(logRecord.attributes, ["stringArray": AttributeValue.stringArray(["abc", "ab"])])
  }

  func testSetAttributeTruncatesStringsInNestedValues() throws {
    let provider = LoggerProviderBuilder().with(logLimits: LogLimits(maxAttributeLength: 3)).with(processors: [processor]).build()
    provider.get(instrumentationScopeName: "temp").logRecordBuilder().emit()
    var logRecord = try XCTUnwrap(processor.onEmitCalledLogRecord)

    logRecord.setAttribute(key: "nestedArray", value: AttributeValue.array(AttributeArray(values: [
      .array(AttributeArray(values: [.string("abcdef")]))
    ])))
    logRecord.setAttribute(key: "set", value: AttributeValue.set(AttributeSet(labels: [
      "string": .string("abcdef"),
      "nestedSet": .set(AttributeSet(labels: ["string": .string("abcdef")])),
      "array": .array(AttributeArray(values: [.string("abcdef")]))
    ])))

    XCTAssertEqual(logRecord.attributes, [
      "nestedArray": AttributeValue.array(AttributeArray(values: [
        .array(AttributeArray(values: [.string("abc")]))
      ])),
      "set": AttributeValue.set(AttributeSet(labels: [
        "string": .string("abc"),
        "nestedSet": .set(AttributeSet(labels: ["string": .string("abc")])),
        "array": .array(AttributeArray(values: [.string("abc")]))
      ]))
    ])
  }

  func testLogLimitsAreNotEncoded() throws {
    let logRecord = ReadableLogRecord(
      resource: Resource(),
      instrumentationScopeInfo: InstrumentationScopeInfo(name: "test"),
      timestamp: Date(),
      attributes: ["key": AttributeValue.string("value")],
      logLimits: LogLimits(maxAttributeCount: 1)
    )

    let data = try JSONEncoder().encode(logRecord)
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let decoded = try JSONDecoder().decode(ReadableLogRecord.self, from: data)

    XCTAssertNil(json["logLimits"])
    XCTAssertEqual(decoded.attributes, logRecord.attributes)
    XCTAssertEqual(decoded.logLimits.maxAttributeCount, LogLimits.defaultMaxAttributeCount)
  }

  func testEventName() {
    let logRecordWithEvent = ReadableLogRecord(
      resource: Resource(),
      instrumentationScopeInfo: InstrumentationScopeInfo(name: "test"),
      timestamp: Date(),
      attributes: [:],
      eventName: "user.login"
    )
    XCTAssertEqual(logRecordWithEvent.eventName, "user.login")
  }

  func testWithoutEventName()  {
    let logRecordWithoutEvent = ReadableLogRecord(
      resource: Resource(),
      instrumentationScopeInfo: InstrumentationScopeInfo(name: "test"),
      timestamp: Date(),
      attributes: [:]
    )
    XCTAssertNil(logRecordWithoutEvent.eventName)
  }

  func testSetAttribute() {
    var logRecord = ReadableLogRecord(
      resource: Resource(),
      instrumentationScopeInfo: InstrumentationScopeInfo(name: "test"),
      timestamp: Date(),
      attributes: [:]
    )

    // Test string attribute
    logRecord.setAttribute(key: "stringKey", value: "stringValue")
    XCTAssertEqual(logRecord.attributes["stringKey"], AttributeValue.string("stringValue"))

    // Test int attribute
    logRecord.setAttribute(key: "intKey", value: 42)
    XCTAssertEqual(logRecord.attributes["intKey"], AttributeValue.int(42))

    // Test double attribute
    logRecord.setAttribute(key: "doubleKey", value: 3.14)
    XCTAssertEqual(logRecord.attributes["doubleKey"], AttributeValue.double(3.14))

    // Test bool attribute
    logRecord.setAttribute(key: "boolKey", value: true)
    XCTAssertEqual(logRecord.attributes["boolKey"], AttributeValue.bool(true))

    // Test AttributeValue attribute
    logRecord.setAttribute(key: "attributeValueKey", value: AttributeValue.string("test"))
    XCTAssertEqual(logRecord.attributes["attributeValueKey"], AttributeValue.string("test"))

    // Test nil value removes attribute
    logRecord.setAttribute(key: "stringKey", value: nil)
    XCTAssertNil(logRecord.attributes["stringKey"])

    // Test session.id attribute
    logRecord.setAttribute(key: "session.id", value: "E6BD5A6F-076A-438C-9E6E-23DCF417F2F5")
    XCTAssertEqual(logRecord.attributes["session.id"], AttributeValue.string("E6BD5A6F-076A-438C-9E6E-23DCF417F2F5"))
  }
}
