/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import IntegrationShared
import XCTest

/// The `hn-browse` launch, which goes through the real Hacker News screens against the status
/// server's fixtures. The status server logs every request it receives, so each one is matched to
/// its span through the traceparent header the instrumentation injected.
final class HackerNewsBrowseTests: XCTestCase {
  private static let urlSessionScope = "NSURLSession"
  private static let pathPrefix = IntegrationRoutes.hackerNewsPrefix
  private static let topFeedPath = pathPrefix + "topstories.json"
  private static let bestFeedPath = pathPrefix + "beststories.json"
  private static let userPrefix = pathPrefix + "user/"
  // The first story on the second page of the top feed, which holds stories 1 to 45 in order.
  private static let secondPagePath = pathPrefix + "item/21.json"
  // The first comment of story 1, the top-scored story, which the scenario opens.
  private static let firstCommentPath = pathPrefix + "item/1000.json"
  private static let articlePath = IntegrationRoutes.articlePrefix + "1"
  private static let articleImageTarget = "/status/200?" + IntegrationRoutes.webViewImageQuery

  private let output = OTLPOutput.launch(.hnBrowse)

  private var requests: [ServerRequest] {
    output.requests.filter { $0.target.hasPrefix(Self.pathPrefix) }
  }

  private var spans: [ProtoSpan] {
    output.spans
      .filter { $0.scope.name == Self.urlSessionScope && $0.span.attributes.string("http.target")?.hasPrefix(Self.pathPrefix) == true }
      .map(\.span)
  }

  func testEveryScreenLoaded() {
    let paths = requests.map(\.target)
    XCTAssertEqual(paths.filter { $0 == Self.topFeedPath }.count, 1, "the top feed")
    XCTAssertEqual(paths.filter { $0 == Self.bestFeedPath }.count, 2, "the best feed, then its refresh")
    XCTAssertTrue(paths.contains(Self.secondPagePath), "the list's second page")
    XCTAssertTrue(paths.contains { $0.hasPrefix(Self.userPrefix) }, "the author's screen")
    XCTAssertTrue(paths.contains(Self.firstCommentPath), "the story's comments")
  }

  // A known gap: the web view loads pages in processes of its own, so the article and its image
  // reach the server without spans. This changes when web views are instrumented.
  func testWebViewRequestsHaveNoSpans() {
    let webTargets = [Self.articlePath, Self.articleImageTarget]
    XCTAssertEqual(output.requests.map(\.target).filter(webTargets.contains), webTargets, "the article and its image")
    let webSpans = output.spans.filter {
      $0.span.attributes.string("http.target") == Self.articlePath
        || $0.span.attributes.string("http.url")?.hasSuffix(Self.articleImageTarget) == true
    }
    XCTAssertTrue(webSpans.isEmpty)
  }

  func testOneSpanPerRequest() {
    XCTAssertFalse(requests.isEmpty)
    XCTAssertEqual(spans.count, requests.count,
                   "\(requests.count) requests reached the server, but \(spans.count) spans were exported for them")
  }

  func testEachRequestCarriesItsSpansContext() throws {
    let spansByID = Dictionary(spans.map { ($0.spanID.hexString, $0) }) { first, _ in first }
    for request in requests {
      let traceparent = try XCTUnwrap(request.traceparent, "no traceparent on \(request.target)")
      let fields = traceparent.split(separator: "-").map(String.init)
      XCTAssertEqual(fields.count, 4, traceparent)
      guard fields.count == 4 else { continue }
      let span = try XCTUnwrap(spansByID[fields[2]], "no span for \(request.target)")
      XCTAssertEqual(span.traceID.hexString, fields[1])
      XCTAssertEqual(span.name, "HTTP GET")
      XCTAssertEqual(span.kind, .client)
      XCTAssertEqual(span.attributes.string("http.target"), request.target)
      XCTAssertEqual(span.attributes.int("http.status_code"), 200)
      XCTAssertEqual(span.status.code, .unset)
    }
  }
}

private extension Data {
  var hexString: String {
    map { String(format: "%02x", $0) }.joined()
  }
}
