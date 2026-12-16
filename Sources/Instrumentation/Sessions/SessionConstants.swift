/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

// Constants for OpenTelemetry session instrumentation.
//
// Provides standardized attribute names and event types following OpenTelemetry
// semantic conventions for session tracking.
//
// Reference: https://opentelemetry.io/docs/specs/semconv/general/session/

import Foundation
import OpenTelemetrySdk

public class SessionConstants {
  // MARK: - OpenTelemetry Semantic Conventions

  /// Event name for session start events
  public static let sessionStartEvent = "session.start"
  /// Event name for session end events
  public static let sessionEndEvent = "session.end"

  /// Notification name for session events
  public static let sessionEventNotification = "SessionEventInstrumentation.SessionEvent"

  /// SDK-specific lifecycle log attribute containing the event session's sampling decision.
  /// The value is a `SessionSamplingDecision.rawValue`, not an OpenTelemetry semantic convention.
  public static let sessionSamplingDecision = "session.sampling_decision"
}

extension SessionConstants {
  /// Whether the record describes the app rather than someone using it: the periodic `app.vitals` event of the
  /// `Vitals` instrumentation, or a `device.app.lifecycle` event other than `foreground`. Such a record takes the
  /// current session's attributes without refreshing its inactivity timeout, and never replaces an expired session.
  static func isPassive(_ logRecord: ReadableLogRecord) -> Bool {
    if logRecord.eventName == "app.vitals" && logRecord.instrumentationScopeInfo.name == "io.opentelemetry.vitals" {
      return true
    }
    return isPassiveLifecycleEvent(logRecord)
  }

  /// Whether the record is a `device.app.lifecycle` event other than the return to the foreground.
  /// Only `foreground` is the app coming back; `inactive`, `active` (also after Control Center or a
  /// system alert), `background` and `terminate` describe the app, not someone using it.
  static func isPassiveLifecycleEvent(_ logRecord: ReadableLogRecord) -> Bool {
    guard logRecord.eventName == "device.app.lifecycle" else { return false }
    for key in ["ios.app.state", "android.app.state"] {
      if case let .string(state) = logRecord.attributes[key] {
        return state != "foreground"
      }
    }
    return true
  }
}

let SessionEventNotification = Notification.Name(SessionConstants.sessionEventNotification)
