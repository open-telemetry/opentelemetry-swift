/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation

// Where the Hacker News screens load their data. The public API, except in
// integration test mode, where the status server serves made-up fixtures in the
// same shape so the screens run offline.
enum HackerNewsAPI {
  static let publicBaseURL = "https://hacker-news.firebaseio.com/v0/"

  // Ends with a slash, as `publicBaseURL` does.
  static let baseURL: String = IntegrationTestScenario.hackerNewsBaseURL?.absoluteString ?? publicBaseURL

  /// The URL of a resource under the API, such as `item/8863.json`.
  static func url(_ path: String) -> URL? {
    URL(string: baseURL + path)
  }
}
