/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import OpenTelemetryApi
import OpenTelemetrySdk

/// Adds `user.hash` to every span as it starts, so a span that outlives a sign-in keeps the user who
/// started it. A span that already carries `user.hash` is left alone.
public final class UserSpanProcessor: SpanProcessor {
  public let isStartRequired = true
  public let isEndRequired = false

  private let injectedManager: UserManager?

  /// - Parameter userManager: The manager to read. Defaults to the shared one, read at each span
  ///   start.
  public init(userManager: UserManager? = nil) {
    injectedManager = userManager
  }

  public func onStart(parentContext: SpanContext?, span: ReadableSpan) {
    let key = SemanticConventions.User.hash.rawValue
    guard span.getAttributes()[key] == nil else { return }
    span.setAttribute(key: key, value: (injectedManager ?? UserManagerProvider.getInstance()).userHash)
  }

  public func onEnd(span: ReadableSpan) {}

  public func shutdown(explicitTimeout: TimeInterval?) {}

  public func forceFlush(timeout: TimeInterval?) {}
}
