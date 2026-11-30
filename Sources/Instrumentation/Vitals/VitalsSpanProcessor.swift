/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import OpenTelemetryApi
import OpenTelemetrySdk

/// Adds CPU, memory and battery readings to every span as it starts. A reading the span already
/// carries is left alone.
public final class VitalsSpanProcessor: SpanProcessor {
  public let isStartRequired = true
  public let isEndRequired = false

  private let injectedManager: VitalsManager?

  /// - Parameter vitalsManager: The manager to read. Defaults to the shared one, read at each span
  ///   start.
  public init(vitalsManager: VitalsManager? = nil) {
    injectedManager = vitalsManager
  }

  public func onStart(parentContext: SpanContext?, span: ReadableSpan) {
    let existing = span.getAttributes()
    let vitals = (injectedManager ?? VitalsManagerProvider.getInstance()).attributes()
    for (key, value) in vitals where existing[key] == nil {
      span.setAttribute(key: key, value: value)
    }
  }

  public func onEnd(span: ReadableSpan) {}

  public func shutdown(explicitTimeout: TimeInterval?) {}

  public func forceFlush(timeout: TimeInterval?) {}
}
