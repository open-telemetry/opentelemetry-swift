/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import SwiftUI
import UIKit

// The `hn-browse` launch. Goes through the real Hacker News screens against the
// status server's fixtures, the way a person would: the story list and its next
// page, a story's comments with their carousel and info sheet, its article in a
// web view, its author, back to the list, another feed, and a pull to refresh.
// Each step waits until the screen's requests are done, since that's what the
// assertions check.
@MainActor
enum HackerNewsBrowseScenario {
  enum Failure: Error, CustomStringConvertible {
    case missing(String)
    case timedOut(String)

    var description: String {
      switch self {
      case let .missing(what): "missing \(what)"
      case let .timedOut(what): "timed out waiting for \(what)"
      }
    }
  }

  // How long the shared session must have no running task before a screen counts as loaded. Longer
  // than the screens' own artificial delays between batches of requests.
  static let quietPeriod: TimeInterval = 1
  static let stepTimeout: TimeInterval = 30
  static let bestFeedIndex = 1

  static func run() async throws {
    let navigation = try await homeNavigation()
    let list = try unwrap(navigation.viewControllers.first as? HackerNewsViewController, "the story list")
    let table = try tableView(in: list)
    try await waitForRequests()

    // The next page, as when scrolling to the bottom. The scroll is also reported when the first page
    // already fits on screen, as on a large iPad, where the offset doesn't change.
    table.layoutIfNeeded()
    table.setContentOffset(CGPoint(x: 0, y: max(0, table.contentSize.height - table.bounds.height)), animated: false)
    table.delegate?.scrollViewDidScroll?(table)
    try await waitForRequests()

    // A story's comments, as when tapping its row.
    table.delegate?.tableView?(table, didSelectRowAt: IndexPath(row: 0, section: 0))
    let comments = try await topViewController(CommentsViewController.self, in: navigation)
    try await waitForRequests()

    // Its carousel, as when swiping through it.
    let carousel = try unwrap(comments.children.lazy.compactMap { $0 as? StoryCarouselViewController }.first, "the carousel")
    while carousel.showNextPage() {}

    // Its info, a SwiftUI sheet this UIKit screen presents, then closed.
    comments.showInfo()
    let info = try await presented(UIHostingController<StoryInfoView>.self, by: comments)
    comments.dismiss(animated: false)
    try await waitUntil("the info sheet to close") { comments.presentedViewController == nil && !info.isBeingDismissed }

    // Its article, as when tapping the link in the story header.
    try storyHeader(in: tableView(in: comments)).openArticle()
    let article = try await topViewController(ArticleViewController.self, in: navigation)
    try await waitUntil("the article to load") { !article.webView.isLoading && article.webView.estimatedProgress == 1 }
    navigation.popViewController(animated: false)
    try await appeared(comments)

    // Its author, as when tapping the name in the story header.
    navigation.pushViewController(UserViewController(username: comments.story.by), animated: false)
    _ = try await topViewController(UserViewController.self, in: navigation)
    try await waitForRequests()

    navigation.popToRootViewController(animated: false)

    // Another feed, then a pull to refresh.
    let feeds = try unwrap(list.navigationItem.rightBarButtonItem?.customView as? UISegmentedControl, "the feed picker")
    feeds.selectedSegmentIndex = bestFeedIndex
    feeds.sendActions(for: .valueChanged)
    try await waitForRequests()
    try unwrap(table.refreshControl, "the refresh control").sendActions(for: .valueChanged)
    try await waitForRequests()
  }

  private static func homeNavigation() async throws -> UINavigationController {
    var navigation: UINavigationController?
    try await waitUntil("the Home tab") {
      let tabs = UIApplication.shared.connectedScenes.lazy
        .compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController as? UITabBarController }
        .first
      navigation = tabs?.selectedViewController as? UINavigationController
      return navigation?.viewControllers.first is HackerNewsViewController
    }
    return try unwrap(navigation, "the Home tab")
  }

  private static func topViewController<T: UIViewController>(_ type: T.Type, in navigation: UINavigationController) async throws -> T {
    var top: T?
    try await waitUntil("\(T.self)") {
      top = navigation.topViewController as? T
      return top != nil
    }
    return try unwrap(top, "\(T.self)")
  }

  // Waits until `presenter` has finished presenting a `T`, so it can be dismissed.
  private static func presented<T: UIViewController>(_ type: T.Type, by presenter: UIViewController) async throws -> T {
    var presented: T?
    try await waitUntil("\(T.self)") {
      presented = presenter.presentedViewController as? T
      return presented.map { !$0.isBeingPresented && $0.viewIfLoaded?.window != nil } ?? false
    }
    return try unwrap(presented, "\(T.self)")
  }

  // The story header is the comments table's first row.
  private static func storyHeader(in table: UITableView) throws -> StoryHeaderCell {
    let first = IndexPath(row: 0, section: 0)
    table.scrollToRow(at: first, at: .top, animated: false)
    table.layoutIfNeeded()
    return try unwrap(table.cellForRow(at: first) as? StoryHeaderCell, "the story header")
  }

  // Waits until `viewController` is on screen again, as it is for a person before their next tap.
  // UIKit shows it in a later update than the call that revealed it.
  private static func appeared(_ viewController: UIViewController) async throws {
    try await waitUntil("\(type(of: viewController)) to appear") { viewController.viewIfLoaded?.window != nil }
    await nextMainTurn()
    await nextMainTurn()
  }

  private static func nextMainTurn() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
  }

  private static func tableView(in viewController: UIViewController) throws -> UITableView {
    try unwrap(viewController.view.subviews.lazy.compactMap { $0 as? UITableView }.first, "the table of \(type(of: viewController))")
  }

  // Waits until the shared session, which the screens load with, has had no running task for
  // `quietPeriod`.
  private static func waitForRequests() async throws {
    var quietSince = Date()
    try await waitUntil("requests to finish") {
      if await URLSession.shared.allTasks.contains(where: { $0.state == .running }) {
        quietSince = Date()
      }
      return Date().timeIntervalSince(quietSince) >= quietPeriod
    }
  }

  private static func waitUntil(_ what: String, _ condition: () async -> Bool) async throws {
    let deadline = Date().addingTimeInterval(stepTimeout)
    while await !condition() {
      guard Date() < deadline else { throw Failure.timedOut(what) }
      try await Task.sleep(nanoseconds: 100_000_000)
    }
  }

  private static func unwrap<T>(_ value: T?, _ what: String) throws -> T {
    guard let value else { throw Failure.missing(what) }
    return value
  }
}
