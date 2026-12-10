/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation

// The `network-shapes` launch: each NetworkShape, one request each, against the status server. Each
// request carries its shape in the query, so the assertions can find its span.
enum NetworkShapesScenario {
  // Nothing listens on port 1, so the connection is refused.
  static let refusedBaseURL = URL(string: "http://127.0.0.1:1")!
  static let timeout: TimeInterval = 1
  static let completionLimit: TimeInterval = 10
  static let webSocketScheme = "ws"

  static func run(statusBaseURL: URL) async {
    for shape in NetworkShape.allCases {
      await run(shape, statusBaseURL: statusBaseURL)
    }
  }

  private static func run(_ shape: NetworkShape, statusBaseURL: URL) async {
    switch shape {
    case .metricsOnlyDelegate:
      let session = URLSession(configuration: .ephemeral, delegate: MetricsOnlyDelegate(), delegateQueue: nil)
      let task = session.dataTask(with: url(statusBaseURL, "status/200", shape))
      task.resume()
      await waitUntilCompleted(task)
      session.finishTasksAndInvalidate()
    case .async:
      _ = try? await URLSession.shared.data(from: url(statusBaseURL, "status/200", shape))
    case .webSocket:
      var components = URLComponents(url: url(statusBaseURL, "status/200", shape), resolvingAgainstBaseURL: false)!
      components.scheme = webSocketScheme
      let session = URLSession(configuration: .ephemeral)
      let task = session.webSocketTask(with: URLRequest(url: components.url!))
      DispatchQueue.global().async { task.resume() }
      await waitUntilCompleted(task)
      session.invalidateAndCancel()
    case .redirect:
      await load(URLRequest(url: url(statusBaseURL, "redirect/2", shape)))
    case .connectionRefused:
      await load(URLRequest(url: url(refusedBaseURL, "status/200", shape)))
    case .timeout:
      let delay = Int(timeout * 3 * 1000)
      await load(URLRequest(url: url(statusBaseURL, "delay/\(delay)", shape), timeoutInterval: timeout))
    }
  }

  private static func url(_ base: URL, _ path: String, _ shape: NetworkShape) -> URL {
    var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
    components.queryItems = [URLQueryItem(name: IntegrationRoutes.shapeQueryName, value: shape.rawValue)]
    return components.url!
  }

  // With a completion handler, as most apps load.
  private static func load(_ request: URLRequest) async {
    await withCheckedContinuation { continuation in
      URLSession.shared.dataTask(with: request) { _, _, _ in continuation.resume() }.resume()
    }
  }

  private static func waitUntilCompleted(_ task: URLSessionTask) async {
    let deadline = Date().addingTimeInterval(completionLimit)
    while task.state != .completed, Date() < deadline {
      try? await Task.sleep(nanoseconds: 100_000_000)
    }
  }
}

private final class MetricsOnlyDelegate: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {}
}
