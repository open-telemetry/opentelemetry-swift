/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import UIKit
import WebKit

// A story's article, shown inside the app as many apps do. The web view loads the page in processes
// of its own, so URLSession instrumentation doesn't see its requests.
final class ArticleViewController: UIViewController {
  let webView = WKWebView()
  private let url: URL

  init(url: URL) {
    self.url = url
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func loadView() {
    view = webView
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = url.host
    webView.load(URLRequest(url: url))
  }
}
