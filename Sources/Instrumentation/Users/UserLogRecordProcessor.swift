/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import OpenTelemetryApi
import OpenTelemetrySdk

/// Adds `user.hash` to every log record, then forwards it. A record that already carries `user.hash` is
/// left alone, and so is one already at the attribute count limit.
public final class UserLogRecordProcessor: LogRecordProcessor {
  private let nextProcessor: LogRecordProcessor
  private let injectedManager: UserManager?
  private let logLimits: LogLimits

  /// - Parameters:
  ///   - nextProcessor: The processor to forward to.
  ///   - userManager: The manager to read. Defaults to the shared one, read at each record.
  ///   - logLimits: The limits `user.hash` must respect. Pass the ones given to the
  ///     `LoggerProviderBuilder`: the SDK applies them before any processor runs, not to the
  ///     attributes a processor adds.
  public init(nextProcessor: LogRecordProcessor, userManager: UserManager? = nil, logLimits: LogLimits = LogLimits()) {
    self.nextProcessor = nextProcessor
    injectedManager = userManager
    self.logLimits = logLimits
  }

  public func onEmit(logRecord: ReadableLogRecord) {
    let key = SemanticConventions.User.hash.rawValue
    guard logRecord.attributes[key] == nil, logRecord.attributes.count < logLimits.maxAttributeCount else {
      nextProcessor.onEmit(logRecord: logRecord)
      return
    }
    let userHash = (injectedManager ?? UserManagerProvider.getInstance()).userHash
    var enhancedRecord = logRecord
    enhancedRecord.setAttribute(key: key, value: String(userHash.prefix(logLimits.maxAttributeLength)))
    nextProcessor.onEmit(logRecord: enhancedRecord)
  }

  public func shutdown(explicitTimeout: TimeInterval?) -> ExportResult {
    nextProcessor.shutdown(explicitTimeout: explicitTimeout)
  }

  public func forceFlush(explicitTimeout: TimeInterval?) -> ExportResult {
    nextProcessor.forceFlush(explicitTimeout: explicitTimeout)
  }
}
