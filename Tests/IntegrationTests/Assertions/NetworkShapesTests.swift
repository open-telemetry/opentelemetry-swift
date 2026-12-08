/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import IntegrationShared
import XCTest

/// The `network-shapes` launch: one request per URLSession call shape the instrumentation already
/// had bugs in. Each request names its shape in the query, which is part of `http.url`.
final class NetworkShapesTests: XCTestCase {
  private static let urlSessionScope = "NSURLSession"

  private let output = OTLPOutput.launch(.networkShapes)

  private func spans(_ shape: NetworkShape) -> [ProtoSpan] {
    let query = "?\(IntegrationRoutes.shapeQueryName)=\(shape.rawValue)"
    return output.spans
      .filter { $0.scope.name == Self.urlSessionScope && $0.span.attributes.string("http.url")?.hasSuffix(query) == true }
      .map(\.span)
  }

  private func onlySpan(_ shape: NetworkShape) throws -> ProtoSpan {
    let spans = spans(shape)
    XCTAssertEqual(spans.count, 1, "expected one span for \(shape.rawValue)")
    return try XCTUnwrap(spans.first, "no span for \(shape.rawValue)")
  }

  func testMetricsOnlyDelegate() throws {
    let span = try onlySpan(.metricsOnlyDelegate)
    XCTAssertEqual(span.attributes.int("http.status_code"), 200)
    XCTAssertEqual(span.status.code, .unset)
  }

  func testAsync() throws {
    let span = try onlySpan(.async)
    XCTAssertEqual(span.attributes.int("http.status_code"), 200)
    XCTAssertEqual(span.status.code, .unset)
  }

  func testRedirectIsOneSpan() throws {
    let span = try onlySpan(.redirect)
    XCTAssertEqual(span.attributes.string("http.target"), "/redirect/2")
    XCTAssertEqual(span.attributes.int("http.status_code"), 200)
    XCTAssertEqual(span.status.code, .unset)
    let redirectSpans = output.spans.filter { $0.span.attributes.string("http.target")?.hasPrefix("/redirect/") == true }
    XCTAssertEqual(redirectSpans.count, 1, "the hops the session followed must not get spans of their own")
    XCTAssertEqual(output.requests.filter { $0.target.hasPrefix("/redirect/") }.count, 3, "the request and its two redirects")
  }

  func testConnectionRefused() throws {
    let span = try onlySpan(.connectionRefused)
    XCTAssertEqual(span.status.code, .error)
  }

  func testTimeout() throws {
    let span = try onlySpan(.timeout)
    XCTAssertEqual(span.status.code, .error)
  }
}
