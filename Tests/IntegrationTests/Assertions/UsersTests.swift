/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import OpenTelemetryApi
import XCTest

/// Checks that `user.hash` reaches the exported OTLP, and that the generated hash survives a
/// restart while the session does not.
final class UsersTests: XCTestCase {
  private let key = SemanticConventions.User.hash.rawValue

  func testEverySpanCarriesOneGeneratedUserHash() throws {
    let spans = OTLPOutput.spans
    XCTAssertFalse(spans.isEmpty)
    let hashes = try spans.map { try XCTUnwrap($0.span.attributes.string(key), "no \(key) on \($0.span.name)") }

    XCTAssertEqual(Set(hashes).count, 1)
    XCTAssertNotNil(hashes.first?.range(of: "^[0-9a-f]{64}$", options: .regularExpression))
  }

  func testEveryLogRecordCarriesTheSpansUserHash() throws {
    let logs = OTLPOutput.logs
    XCTAssertFalse(logs.isEmpty)
    let hashes = try logs.map { try XCTUnwrap($0.record.attributes.string(key), "no \(key) on \($0.record.eventName)") }

    XCTAssertEqual(Set(hashes), try userHashes(.main))
  }

  func testTheUserHashSurvivesARestartThatStartsANewSession() throws {
    XCTAssertEqual(try userHashes(.noRestore), try userHashes(.main))
  }

  private func userHashes(_ launch: Scenario.Launch) throws -> Set<String> {
    let hashes = Set(OTLPOutput.launch(launch).spans.compactMap { $0.span.attributes.string(key) })
    XCTAssertEqual(hashes.count, 1, "\(launch)")
    return hashes
  }
}
