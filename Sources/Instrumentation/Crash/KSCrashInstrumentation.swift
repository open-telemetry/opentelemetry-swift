/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

#if CrashReporting

import Foundation
import OpenTelemetryApi

#if canImport(KSCrashRecording)
  import KSCrashRecording
#elseif canImport(KSCrash)
  import KSCrash
#endif

#if canImport(KSCrashFilters)
  import KSCrashFilters
#endif

#if canImport(KSCrashDemangleFilter)
  import KSCrashDemangleFilter
#endif

import Sessions

public class KSCrashInstrumentationConfig: KSCrashConfiguration {
  public var maxStackTraceBytes: Int = 25 * 1024
  /// How frames are written in `exception.stacktrace`. KSCrash always records symbol names on the
  /// device; this only chooses whether they appear in the text. The default leaves frames as
  /// addresses for a backend that symbolicates with the app's dSYMs. Use `.symbolicated` if your
  /// backend does no crash processing, so the report is readable as sent.
  ///
  /// See KSCrash's `KSCrashReportFilterAppleFmt.h` for what each style writes:
  /// https://github.com/kstenerud/KSCrash/blob/2.6.0/Sources/KSCrashFilters/include/KSCrashReportFilterAppleFmt.h
  public var reportStyle: AppleReportStyle = .unsymbolicated

  /// A fresh configuration with the defaults, so changes made by one caller never leak to another.
  public static var `default`: KSCrashInstrumentationConfig {
    KSCrashInstrumentationConfig()
  }

  override public init() {
    super.init()
    // Swap C++ throw improves C++ traces but adds launch cost; users with
    // C++-heavy apps can re-enable.
    enableSwapCxaThrow = false
  }
}

public class KSCrashInstrumentation: Instrumentation {
  public static var isInstalled: Bool {
    installLock.withLock { _isInstalled }
  }

  public internal(set) static var maxStackTraceBytes: Int {
    get { installLock.withLock { _maxStackTraceBytes } }
    set { installLock.withLock { _maxStackTraceBytes = newValue } }
  }

  // Only the crash context in its user info is written after install, and only from `queue`.
  nonisolated(unsafe) static let reporter = KSCrash.shared
  // Mutated only from `queue`.
  nonisolated(unsafe) static var observers: [NSObjectProtocol] = []

  // Single serial queue is the only writer of the crash context in
  // `reporter`'s user info and the only mutator of `observers`. Anything
  // that touches that state must hop onto this queue.
  static let queue = DispatchQueue(label: "io.opentelemetry.kscrash", qos: .utility)
  // Guards `_isInstalled`, `_maxStackTraceBytes` and `_installedConfig`, and makes the install()
  // check-then-set on `_isInstalled` one step.
  private static let installLock = NSLock()
  nonisolated(unsafe) private static var _isInstalled = false
  nonisolated(unsafe) private static var _maxStackTraceBytes = 25 * 1024
  nonisolated(unsafe) private static var _installedConfig: KSCrashInstrumentationConfig = .default
  private static var installedConfig: KSCrashInstrumentationConfig {
    installLock.withLock { _installedConfig }
  }

  // No semantic convention covers this yet, so the key is defined here.
  static let contextRecoveredKey = "crash.context.recovered"

  private static var logger: Logger {
    OpenTelemetry.instance.loggerProvider.get(instrumentationScopeName: "io.opentelemetry.kscrash")
  }

  // ISO8601DateFormatter is thread-safe, and this one is never mutated after creation.
  nonisolated(unsafe) private static let timestampFormatter: ISO8601DateFormatter = {
    // Example KSCrash timestamp: `2025-10-28T03:30:53.604204Z`
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [
      .withInternetDateTime,
      .withFractionalSeconds
    ]
    return formatter
  }()

  public init(config: KSCrashInstrumentationConfig = .default) {
    super.init(scope: "io.opentelemetry.kscrash")
    Self.install(config: config)
  }

  /// Installs KSCrash if not already installed. Idempotent and thread-safe.
  /// The session observer is registered before this returns; caching context
  /// and processing stored crashes are dispatched onto `queue`.
  public static func install(config: KSCrashInstrumentationConfig = .default) {
    let didInstall: Bool = installLock.withLock {
      guard !_isInstalled else {
        return false
      }
      do {
        try reporter.install(with: config)
      } catch {
        return false
      }
      _installedConfig = config
      _maxStackTraceBytes = config.maxStackTraceBytes
      _isInstalled = true
      return true
    }
    guard didInstall else {
      return
    }

    // Registered before returning, otherwise a session that starts right after
    // install would never reach the crash context and a crash in it would be
    // reported without its session. Run on `queue`, outside `installLock`,
    // because `observers` belongs to `queue` and work there reads install state.
    queue.sync {
      setupNotificationObservers()
    }

    // Hand off remaining setup to the serial queue so all later writes to
    // the crash context and `observers` happen from the same context.
    queue.async {
      cacheCrashContext()
      processStoredCrashes()
    }
  }

  /// Must run on `queue`. Mutates static `observers`.
  static func setupNotificationObservers() {
    // Update crash context on session start
    let sessionObserver = NotificationCenter.default.addObserver(
      forName: Notification.Name(SessionConstants.sessionEventNotification),
      object: nil,
      queue: nil
    ) { notification in
      if let session = notification.object as? Session {
        queue.async {
          cacheCrashContext(session: session)
        }
      }
    }
    observers.append(sessionObserver)
  }

  /// Must run on `queue`. Sole writer of the crash context in `reporter`'s user info.
  /// A nil value removes the key, so a session without a predecessor doesn't keep the last one's.
  static func cacheCrashContext(session: Session? = nil) {
    let session = session ?? SessionManagerProvider.getInstance().peekSession()
    reporter.setUserInfo(session?.id, forKey: SemanticConventions.Session.id.rawValue)
    reporter.setUserInfo(session?.previousId, forKey: SemanticConventions.Session.previousId.rawValue)
  }

  /// Report cached crashes from KSCrash store (just a local file).
  /// Must run on `queue`.
  static func processStoredCrashes() {
    guard let reportStore = reporter.reportStore else {
      return
    }

    // Pull crash reports
    let reportIDs = reportStore.reportIDs
    for reportID in reportIDs {
      guard let id = reportID as? Int64,
            let crashReport = reportStore.report(for: id) else {
        continue
      }

      // Report crash as log event
      reportCrash(crashReport: crashReport, reportJSON: reportStore.reportData(for: id)?.value)
      // Delete processed report
      reportStore.deleteReport(with: id)
    }
    reportStore.cleanupOrphanedRunSidecars()
  }

  // Report a KSCrash report in Apple format
  private static func reportCrash(crashReport: CrashReportDictionary, reportJSON: Data?) {
    let rawCrash: [String: Any] = crashReport.value
    let log: any LogRecordBuilder = logger.logRecordBuilder()
      .setEventName("device.crash")

    // Type and message come from KSCrash's structured report. The Apple-format text is only parsed
    // for the message when the report cannot be decoded, e.g. one that was only partly written.
    let summary = reportJSON.flatMap {
      CrashSummary(reportJSON: $0, diagnosis: CrashReportFilterDoctor.diagnoseCrash(rawCrash))
    }

    var attributes: [String: AttributeValue] = [
      SemanticConventions.Exception.type.rawValue: AttributeValue.string(summary?.type ?? "crash")
    ]

    // Attempt to recover the original crash context
    attributes = recoverCrashContext(from: rawCrash, log: log, attributes: attributes)

    // Get stack trace in Apple format and emit log event in async callback. Symbols are demangled
    // first so any that the report style shows are readable.
    let filter = CrashReportFilterPipeline(filters: [
      CrashReportFilterDemangle(),
      CrashReportFilterAppleFmt(reportStyle: installedConfig.reportStyle)
    ])
    filter.filterReports([crashReport]) { reports, _ in
      let appleFormatReport = UTF8Truncation.truncate(
        (reports?.first as? CrashReportString)?.value ?? "Failed to format crash report",
        maxBytes: maxStackTraceBytes
      )
      attributes[SemanticConventions.Exception.stacktrace.rawValue] = AttributeValue.string(appleFormatReport)

      attributes[SemanticConventions.Exception.message.rawValue] = AttributeValue.string(
        summary?.message ?? extractBackupMessage(from: appleFormatReport)
      )

      _ = log.setAttributes(attributes)
      log.emit()
    }
  }

  /// Fallback message parsed from the Apple-format text, used only when the structured report
  /// cannot be decoded: the exception type and the crashed frame as module + offset. The thread
  /// number is left out because the same crash can happen on a different thread each time.
  static func extractBackupMessage(from stackTrace: String) -> String {
    let lines = stackTrace.components(separatedBy: "\n")

    // Get exception type
    let exceptionType = lines.first(where: { $0.hasPrefix("Exception Type:") })?
      .replacingOccurrences(of: "Exception Type:", with: "")
      .trimmingCharacters(in: .whitespaces) ?? "Unknown exception"

    guard let crashedLine = lines.first(where: { $0.range(of: #"Thread \d+ Crashed:"#, options: .regularExpression) != nil }),
          let crashedIndex = lines.firstIndex(of: crashedLine),
          let firstFrame = lines.dropFirst(crashedIndex + 1).first(where: { $0.hasPrefix("0   ") }) else {
      return "\(exceptionType) at unknown location"
    }

    // Extract module and offset (skip instruction pointer which is unique per crash and breaks grouping)
    // Frame format: "0   ModuleName   0x00000001dccb1658   0x1dccab000 + 26200"
    //                    ^module      ^instruction pointer  ^base addr   ^offset
    let frameComponents = firstFrame.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
    guard frameComponents.count >= 4,
          let module = frameComponents.dropFirst().first,
          let offset = frameComponents.last else {
      return "\(exceptionType) at unknown location"
    }

    return "\(exceptionType) at \(module) + \(offset)"
  }

  /// If sessionId and timestamp can be recovered, then attempt to restore original context.
  /// However, if user session context cannot be recovered, then we use the current timestamp
  /// and let sessions id processors do their work. For this edge case, users can look
  /// at the current `session.previous_id` to see if the previous session had crashed.
  /// `crash.context.recovered` says which of the two happened.
  static func recoverCrashContext(from rawCrash: [String: Any],
                                  log: LogRecordBuilder,
                                  attributes: [String: AttributeValue]) -> [String: AttributeValue] {
    let context = RecoveredCrashContext(rawCrash: rawCrash)
    var mutatedAttributes = attributes
    mutatedAttributes[contextRecoveredKey] = AttributeValue.bool(context != nil)
    _ = log.setTimestamp(context?.timestamp ?? Date())
    guard let context else {
      return mutatedAttributes
    }

    // required attributes for recovery
    mutatedAttributes[SemanticConventions.Session.id.rawValue] = AttributeValue.string(context.sessionId)

    // `session.previous_id` is also nice-to-have, and may not even exist if there was no previous session
    if let previousSessionId = context.previousSessionId {
      mutatedAttributes[SemanticConventions.Session.previousId.rawValue] = AttributeValue.string(previousSessionId)
    }

    return mutatedAttributes
  }

  /// The crashed run's time and session, read back from a KSCrash report.
  private struct RecoveredCrashContext {
    let timestamp: Date
    let sessionId: String
    let previousSessionId: String?

    /// Nil unless both the timestamp and the session id can be recovered.
    init?(rawCrash: [String: Any]) {
      guard let report = rawCrash["report"] as? [String: Any],
            let timestampString = report["timestamp"] as? String,
            let timestamp = KSCrashInstrumentation.timestampFormatter.date(from: timestampString),
            let userInfo = rawCrash["user"] as? [String: Any],
            let sessionId = userInfo[SemanticConventions.Session.id.rawValue] as? String else {
        return nil
      }
      self.timestamp = timestamp
      self.sessionId = sessionId
      previousSessionId = userInfo[SemanticConventions.Session.previousId.rawValue] as? String
    }
  }
}

#endif
