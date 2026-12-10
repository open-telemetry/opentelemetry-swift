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

  // The request whose target starts with `requestPrefix` went out with the exported span's context,
  // not with the context of a span that was never exported.
  private func assertCarriesContext(of span: ProtoSpan, requestPrefix: String) throws {
    let request = try XCTUnwrap(output.requests.first { $0.target.hasPrefix(requestPrefix) }, "no request for \(requestPrefix)")
    let traceparent = try XCTUnwrap(request.traceparent, "no traceparent on \(request.target)")
    let fields = traceparent.split(separator: "-").map(String.init)
    XCTAssertEqual(fields.count, 4, traceparent)
    guard fields.count == 4 else { return }
    XCTAssertEqual(span.traceID.hexString, fields[1], "the exported span isn't the one whose context went on the wire")
    XCTAssertEqual(span.spanID.hexString, fields[2], "the exported span isn't the one whose context went on the wire")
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
    try assertCarriesContext(of: span, requestPrefix: "/redirect/2")
  }

  func testWebSocketResumedOutsideSwiftConcurrency() throws {
    let span = try onlySpan(.webSocket)
    try assertCarriesContext(of: span, requestPrefix: "/status/200?\(IntegrationRoutes.shapeQueryName)=\(NetworkShape.webSocket.rawValue)")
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
