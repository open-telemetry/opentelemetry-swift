/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import OpenTelemetryApi
import OpenTelemetrySdk

/// Adds CPU, memory and battery readings, and the current thread, to every span as it starts. A reading the span already
/// carries is left alone, and a group of attributes that would pass the span's attribute limit is left off whole.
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
    let manager = injectedManager ?? VitalsManagerProvider.getInstance()
    let capacity = (span as? SpanSdk).map { $0.maxNumberOfAttributes - $0.totalAttributeCount } ?? .max
    for (key, value) in manager.attributes(addingTo: span.getAttributes(), capacity: capacity) {
      span.setAttribute(key: key, value: value)
    }
  }

  public func onEnd(span: ReadableSpan) {}

  public func shutdown(explicitTimeout: TimeInterval?) {}

  public func forceFlush(timeout: TimeInterval?) {}
}
