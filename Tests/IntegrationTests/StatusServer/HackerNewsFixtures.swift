/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import IntegrationShared

// Made-up Hacker News data, served under /hn/v0 in the shape of the public
// Firebase API, so the demo's real screens run in integration mode without the
// internet. Built the same way on every start, so the ids are stable. Each
// story links to its article on this server, at /article/<id>.
enum HackerNewsFixtures {
  // Stands for the server's own origin in story URLs, which depends on the port the request came in on.
  private static let originPlaceholder = "{origin}"
  static let storyCount = 45
  static let users = ["alice", "bob", "carol"]
  // 2026-01-01T00:00:00Z.
  private static let time = 1_767_225_600
  private static let topLevelCommentsPerStory = 3
  private static let repliesPerComment = 2
  private static let maxCommentDepth = 2

  private static let storyIds = Array(1 ... storyCount)

  private static let feeds: [String: [Int]] = [
    "topstories": storyIds,
    "beststories": storyIds.reversed(),
    "newstories": storyIds.filter { $0.isMultiple(of: 2) } + storyIds.filter { !$0.isMultiple(of: 2) },
  ]

  // Serialized up front: JSON objects aren't Sendable, so they can't be stored in a static.
  private static let items: [Int: Data] = {
    var items: [Int: [String: Any]] = [:]
    var nextCommentId = 1000

    func addComments(parent: Int, count: Int, depth: Int) -> [Int] {
      (0 ..< count).map { _ in
        let id = nextCommentId
        nextCommentId += 1
        let kids = depth < maxCommentDepth ? addComments(parent: id, count: repliesPerComment, depth: depth + 1) : []
        var comment: [String: Any] = [
          "id": id, "type": "comment", "by": users[id % users.count], "parent": parent,
          "text": "Fixture comment \(id)", "time": time,
        ]
        if !kids.isEmpty {
          comment["kids"] = kids
        }
        items[id] = comment
        return id
      }
    }

    for id in storyIds {
      let firstCommentId = nextCommentId
      let kids = addComments(parent: id, count: topLevelCommentsPerStory, depth: 0)
      items[id] = [
        "id": id, "type": "story", "by": users[id % users.count], "title": "Fixture story \(id)",
        "url": "\(originPlaceholder)\(IntegrationRoutes.articlePrefix)\(id)", "score": 1000 - id, "time": time,
        "descendants": nextCommentId - firstCommentId, "kids": kids,
      ]
    }
    return items.compactMapValues(json)
  }()

  /// The JSON body for a path under `IntegrationRoutes.hackerNewsPrefix`, or nil when there is no such fixture. Story URLs
  /// point at `origin`, such as `http://localhost:4319`.
  static func body(for path: String, origin: String) -> Data? {
    guard let body = body(for: path),
          let text = String(data: body, encoding: .utf8) else { return nil }
    // JSONSerialization escapes slashes.
    let escapedOrigin = origin.replacingOccurrences(of: "/", with: "\\/")
    return Data(text.replacingOccurrences(of: originPlaceholder, with: escapedOrigin).utf8)
  }

  /// A small HTML page for a story's article, with one image, so a web view showing it makes
  /// requests of its own.
  static func article(for path: String) -> Data? {
    let prefix = IntegrationRoutes.articlePrefix
    guard path.hasPrefix(prefix), let id = Int(path.dropFirst(prefix.count)), storyIds.contains(id) else { return nil }
    return Data("""
    <!doctype html>
    <html><head><meta name="viewport" content="width=device-width"><title>Fixture story \(id)</title></head>
    <body><h1>Fixture story \(id)</h1><p>A made-up article.</p><img src="/status/200?\(IntegrationRoutes.webViewImageQuery)" alt=""></body></html>
    """.utf8)
  }

  private static func body(for path: String) -> Data? {
    let prefix = IntegrationRoutes.hackerNewsPrefix
    guard path.hasPrefix(prefix), path.hasSuffix(".json") else { return nil }
    let resource = path.dropFirst(prefix.count).dropLast(".json".count)
    let parts = resource.split(separator: "/", maxSplits: 1).map(String.init)
    switch (parts.first, parts.count) {
    case let (feed?, 1):
      return feeds[feed].flatMap(json)
    case ("item"?, 2):
      return Int(parts[1]).flatMap { items[$0] }
    case ("user"?, 2):
      return user(parts[1]).flatMap(json)
    default:
      return nil
    }
  }

  private static func json(_ object: Any) -> Data? {
    try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
  }

  private static func user(_ name: String) -> [String: Any]? {
    guard let index = users.firstIndex(of: name) else { return nil }
    let submitted = storyIds.filter { $0 % users.count == index }.reversed()
    return ["id": name, "created": time, "karma": 100 * (index + 1), "about": "Fixture user \(name)", "submitted": Array(submitted)]
  }
}
