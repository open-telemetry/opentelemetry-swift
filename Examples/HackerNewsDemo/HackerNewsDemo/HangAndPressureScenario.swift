/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import SwiftUI
import UIKit

// The `hang-and-pressure` launch. A sheet that blocks the main thread on a slow request, then the
// CPU and memory load tests for a few seconds each. What they should record comes with hang (#1348)
// and pressure (#1350) instrumentation; until then the assertions check that each one ran.
@MainActor
enum HangAndPressureScenario {
  static let hangDuration: TimeInterval = 2
  static let loadTestDuration = 3

  static func run() async throws {
    let root = try await rootViewController()
    let sheet = UIHostingController(rootView: Text("Blocking the main thread"))
    await withCheckedContinuation { continuation in
      root.present(sheet, animated: false) { continuation.resume() }
    }
    HangType.syncNetworkCall.perform(for: hangDuration)
    sheet.dismiss(animated: false)

    let loadTests: [LoadTest] = [CPULoadTest.shared, MemoryLoadTest.shared]
    for test in loadTests {
      test.duration = loadTestDuration
      test.start()
      while test.isRunning {
        try await Task.sleep(nanoseconds: 250_000_000)
      }
    }
  }

  private static func rootViewController() async throws -> UIViewController {
    for _ in 0 ..< 100 {
      let root = UIApplication.shared.connectedScenes.lazy
        .compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }
        .first
      if let root {
        return root
      }
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    throw HackerNewsBrowseScenario.Failure.missing("the root view controller")
  }
}
