/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import OpenTelemetryApi
import OpenTelemetrySdk

/// Adds `app.screen.name` to every span, naming the screen the user was looking at when the span
/// started.
///
/// The attribute is set at start, not at end, so a span that outlives a navigation keeps the
/// screen that produced it. A span that already carries `app.screen.name` is left alone: its
/// producer knew better. A span given a start time in the past, such as `app.start`, would get
/// the screen visible when it is created: set the attribute on it, or keep it from this processor.
public class ScreenSpanProcessor: SpanProcessor {
  public var isStartRequired = true
  public var isEndRequired = false

  private let injectedTracker: ScreenTracker?

  private var screenTracker: ScreenTracker {
    injectedTracker ?? ScreenTrackerProvider.getInstance()
  }

  /// Reads the shared tracker at each span start.
  public convenience init() {
    self.init(screenTracker: nil)
  }

  init(screenTracker: ScreenTracker?) {
    injectedTracker = screenTracker
  }

  public func onStart(parentContext: SpanContext?, span: ReadableSpan) {
    let key = SemanticConventions.App.screenName.rawValue
    guard let screen = screenTracker.currentScreen,
          span.getAttributes()[key] == nil else { return }
    span.setAttribute(key: key, value: screen)
  }

  public func onEnd(span: ReadableSpan) {}

  public func shutdown(explicitTimeout: TimeInterval?) {}

  public func forceFlush(timeout: TimeInterval?) {}
}
