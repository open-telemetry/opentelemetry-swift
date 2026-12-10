/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import UIKit

// Cards about a story at the top of its comments, swiped through sideways, as detail screens often
// have. The pages are part of the comments screen, not screens of their own.
final class StoryCarouselViewController: UIPageViewController, UIPageViewControllerDataSource {
  static let height: CGFloat = 72

  private let pages: [UIViewController]

  init(story: HNStory) {
    pages = [
      ("Score", "\(story.score) points"),
      ("Discussion", "\(story.descendants) comments"),
      ("Posted", timeAgo(from: story.time)),
    ].map { CarouselCardViewController(title: $0.0, value: $0.1) }
    super.init(transitionStyle: .scroll, navigationOrientation: .horizontal)
    dataSource = self
    setViewControllers([pages[0]], direction: .forward, animated: false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  /// Moves to the next card, as a swipe does. False on the last card.
  @discardableResult
  func showNextPage() -> Bool {
    guard let next = viewControllers?.first.flatMap(page(after:)) else { return false }
    setViewControllers([next], direction: .forward, animated: false)
    return true
  }

  func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
    pages.firstIndex(of: viewController).flatMap { $0 > 0 ? pages[$0 - 1] : nil }
  }

  func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
    page(after: viewController)
  }

  private func page(after viewController: UIViewController) -> UIViewController? {
    pages.firstIndex(of: viewController).flatMap { $0 + 1 < pages.count ? pages[$0 + 1] : nil }
  }
}

private final class CarouselCardViewController: UIViewController {
  private let value: String

  init(title: String, value: String) {
    self.value = value
    super.init(nibName: nil, bundle: nil)
    self.title = title
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    let titleLabel = UILabel()
    titleLabel.text = title
    titleLabel.font = .preferredFont(forTextStyle: .caption1)
    titleLabel.textColor = .secondaryLabel
    let valueLabel = UILabel()
    valueLabel.text = value
    valueLabel.font = .preferredFont(forTextStyle: .headline)
    let stack = UIStackView(arrangedSubviews: [titleLabel, valueLabel])
    stack.axis = .vertical
    stack.alignment = .center
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
    ])
  }
}
