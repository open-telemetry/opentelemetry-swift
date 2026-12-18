/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import OpenTelemetryApi

/// Enum to specify the type of session event
public enum SessionEventType: Sendable {
  case start
  case end
}

/// Represents a session event with its associated session and event type
public struct SessionEvent: Sendable {
  let session: Session
  let eventType: SessionEventType
}

/// Instrumentation for tracking and logging session lifecycle events.
///
/// This class is responsible for creating OpenTelemetry log records for session start and end events.
/// It handles sessions that are created both before and after the instrumentation is initialized by
/// using a queue mechanism and notification system.
///
/// The instrumentation follows these key patterns:
/// - Sessions created before instrumentation is applied are stored in a static queue
/// - Sessions created after instrumentation is applied trigger notifications
/// - All session events are converted to OpenTelemetry log records with appropriate attributes
/// - Session end events include duration and end time attributes
public final class SessionEventInstrumentation: @unchecked Sendable {
  private static var logger: Logger {
    return OpenTelemetry.instance.loggerProvider.get(instrumentationScopeName: SessionEventInstrumentation.instrumentationKey)
  }

  /// Guards `queue`, `isApplied` and `isInstalling` so `install()`, `addSession(session:eventType:)`,
  /// and `processQueuedSessions()` can be invoked from different threads.
  private static let lock = NSLock()
  /// Queue for storing session events that were created before instrumentation was initialized.
  /// This allows capturing session events that occur during application startup before
  /// the OpenTelemetry SDK is fully initialized.
  /// Limited to 20 items to prevent memory issues.
  nonisolated(unsafe) static var queue: [SessionEvent] = []

  /// Maximum number of sessions that can be queued before instrumentation is applied
  static let maxQueueSize: UInt8 = 32

  /// Notification name for new session events.
  /// Used to broadcast session creation and expiration events after instrumentation is applied.
  @available(*, deprecated, message: "Use SessionEventNotification instead")
  static let sessionEventNotification = SessionEventNotification

  static let instrumentationKey = "io.opentelemetry.sessions"

  @available(*, deprecated, message: "Use SessionEventInstrumentation.install() instead")
  public init() {
    SessionEventInstrumentation.install()
  }

  /// Flag to track if the instrumentation has been applied.
  /// Controls whether new sessions are queued or immediately processed via notifications.
  nonisolated(unsafe) static var isApplied = false
  /// Whether the queue is being emitted. Events added meanwhile join the queue, so they are
  /// emitted after the ones queued before them.
  nonisolated(unsafe) private static var isInstalling = false
  /// Emits the events added while `install()` emitted the queue, so its caller doesn't wait for
  /// the export of events it didn't queue.
  static let followUpQueue = DispatchQueue(label: "\(instrumentationKey).events")

  /// Emits the session events queued before installation, then each new one as it is added. Events
  /// added while the queue is emitted follow it in order on a private queue, so they and any added
  /// until that queue is empty may be emitted after `install()` returns.
  public static func install() {
    let queued: [SessionEvent]? = lock.withLock {
      guard !isApplied, !isInstalling else { return nil }
      isInstalling = true
      return takeQueue()
    }
    guard let queued else { return }
    emit(queued)
    if lock.withLock({ finishIfQueueIsEmpty() }) { return }
    followUpQueue.async { processQueuedSessions() }
  }

  /// Emits the events added while `install()` emitted the queue, including those added while this
  /// runs, and marks the instrumentation as applied once the queue is empty.
  private static func processQueuedSessions() {
    while let sessionEvents = lock.withLock({ finishIfQueueIsEmpty() ? nil : takeQueue() }) {
      emit(sessionEvents)
    }
  }

  /// Empties the queue and returns what it held. Call with `lock` held.
  private static func takeQueue() -> [SessionEvent] {
    defer { queue.removeAll() }
    return queue
  }

  /// Marks the instrumentation as applied if the queue is empty. Call with `lock` held.
  private static func finishIfQueueIsEmpty() -> Bool {
    guard queue.isEmpty else { return false }
    isApplied = true
    isInstalling = false
    return true
  }

  private static func emit(_ sessionEvents: [SessionEvent]) {
    for sessionEvent in sessionEvents {
      createSessionEvent(session: sessionEvent.session, eventType: sessionEvent.eventType)
    }
  }

  /// Create session start or end log record based on the specified event type.
  ///
  /// - Parameters:
  ///   - session: The session to create an event for
  ///   - eventType: The type of event to create (start or end)
  private static func createSessionEvent(session: Session, eventType: SessionEventType) {
    switch eventType {
    case .start:
      createSessionStartEvent(session: session)
    case .end:
      createSessionEndEvent(session: session)
    }
  }

  /// Create a log record for a `session.start` event.
  ///
  /// Creates an OpenTelemetry log record with session attributes including ID, start time,
  /// and previous session ID (if available).
  /// - Parameter session: The session that has started
  private static func createSessionStartEvent(session: Session) {
    var attributes: [String: AttributeValue] = [
      SemanticConventions.Session.id.rawValue: AttributeValue.string(session.id),
      SessionConstants.sessionSamplingDecision: .string(session.samplingDecision.rawValue)
    ]

    if let previousId = session.previousId {
      attributes[SemanticConventions.Session.previousId.rawValue] = AttributeValue.string(previousId)
    }

    // Create `session.start` log record according to otel semantic convention
    // https://opentelemetry.io/docs/specs/semconv/general/session/
    logger.logRecordBuilder()
      .setEventName(SessionConstants.sessionStartEvent)
      .setAttributes(attributes)
      .setTimestamp(session.startTime)
      .emit()
  }

  /// Create a log record for a `session.end` event.
  ///
  /// Creates an OpenTelemetry log record with session attributes including ID, start time,
  /// end time, duration, and previous session ID (if available).
  /// - Parameter session: The expired session
  private static func createSessionEndEvent(session: Session) {
    guard let endTime = session.endTime else {
      return
    }

    var attributes: [String: AttributeValue] = [
      SemanticConventions.Session.id.rawValue: AttributeValue.string(session.id),
      SessionConstants.sessionSamplingDecision: .string(session.samplingDecision.rawValue)
    ]

    if let previousId = session.previousId {
      attributes[SemanticConventions.Session.previousId.rawValue] = AttributeValue.string(previousId)
    }

    // Create `session.end`` log record according to otel semantic convention
    // https://opentelemetry.io/docs/specs/semconv/general/session/
    logger.logRecordBuilder()
      .setEventName(SessionConstants.sessionEndEvent)
      .setAttributes(attributes)
      .setTimestamp(endTime)
      .emit()
  }

  /// Add a session to the queue or send notification if instrumentation is already applied.
  ///
  /// This static method is the main entry point for handling new sessions. It either:
  /// - Adds the session to the static queue if instrumentation hasn't been applied yet (max 10 items)
  /// - Posts a notification with the session if instrumentation has been applied
  ///
  /// - Parameter session: The session to process
  static func addSession(session: Session, eventType: SessionEventType) {
    let shouldCreate: Bool = lock.withLock {
      if isApplied {
        return true
      }
      // SessionManager creates sessions before SessionEventInstrumentation is applied,
      // which the notification observer cannot see. So we need to keep the sessions in a queue.
      // While `install()` empties it, every event is kept, so none is dropped or emitted early.
      if isInstalling || queue.count < maxQueueSize {
        queue.append(SessionEvent(session: session, eventType: eventType))
      }
      return false
    }
    if shouldCreate {
      createSessionEvent(session: session, eventType: eventType)
    }
  }
}
