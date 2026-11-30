/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import OpenTelemetryApi
import OpenTelemetrySdk

/// Adds `user.hash` to every log record, then forwards it. A record that already carries `user.hash` is
/// left alone.
public final class UserLogRecordProcessor: LogRecordProcessor {
  private let nextProcessor: LogRecordProcessor
  private let injectedManager: UserManager?

  /// - Parameters:
  ///   - nextProcessor: The processor to forward to.
  ///   - userManager: The manager to read. Defaults to the shared one, read at each record.
  public init(nextProcessor: LogRecordProcessor, userManager: UserManager? = nil) {
    self.nextProcessor = nextProcessor
    injectedManager = userManager
  }

  public func onEmit(logRecord: ReadableLogRecord) {
    let key = SemanticConventions.User.hash.rawValue
    guard logRecord.attributes[key] == nil else {
      nextProcessor.onEmit(logRecord: logRecord)
      return
    }
    var enhancedRecord = logRecord
    enhancedRecord.setAttribute(key: key, value: (injectedManager ?? UserManagerProvider.getInstance()).userHash)
    nextProcessor.onEmit(logRecord: enhancedRecord)
  }

  public func shutdown(explicitTimeout: TimeInterval?) -> ExportResult {
    nextProcessor.shutdown(explicitTimeout: explicitTimeout)
  }

  public func forceFlush(explicitTimeout: TimeInterval?) -> ExportResult {
    nextProcessor.forceFlush(explicitTimeout: explicitTimeout)
  }
}
