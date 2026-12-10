/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

// What the demo app requests from the status server, which the app, the server and the assertions
// all build.
public enum IntegrationRoutes {
  // The Hacker News fixtures, in the shape of the public API.
  public static let hackerNewsPrefix = "/hn/v0/"
  // A page for each fixture story, which the app shows in a web view.
  public static let articlePrefix = "/article/"
  // On the image an article page loads, so its request can be told apart from the app's own.
  public static let webViewImageQuery = "from=web-view"
  // The query item naming a NetworkShape on each request of the network-shapes launch.
  public static let shapeQueryName = "shape"
}

// The URLSession call shapes the network-shapes launch makes, one request each.
public enum NetworkShape: String, CaseIterable, Sendable {
  // A delegate that implements only the metrics callback (#998).
  case metricsOnlyDelegate = "metrics-only-delegate"
  // async/await on the shared session.
  case async
  // A WebSocket handshake, which no task factory instruments, resumed outside Swift concurrency
  // (#1293). The server answers it as a plain request, so the handshake fails.
  case webSocket = "web-socket"
  // Two redirects before the response (#1158).
  case redirect
  // Nothing listens on the port.
  case connectionRefused = "connection-refused"
  // The server answers after the request's timeout.
  case timeout
}
