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
  /// Whether the SDK emitted the record on a timer, not because the app did anything: the periodic `app.vitals` event of
  /// the `Vitals` instrumentation. Such a record takes the current session's attributes without refreshing its
  /// inactivity timeout, and never starts a session.
  static func isPassive(_ logRecord: ReadableLogRecord) -> Bool {
    logRecord.eventName == "app.vitals" && logRecord.instrumentationScopeInfo.name == "io.opentelemetry.vitals"
  }
}

let SessionEventNotification = Notification.Name(SessionConstants.sessionEventNotification)
