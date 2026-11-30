/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import OpenTelemetryApi
import OpenTelemetrySdk

/// Adds CPU, memory and battery readings, and the current thread, to every log record, then forwards it. A reading the
/// record already carries is left alone.
public final class VitalsLogRecordProcessor: LogRecordProcessor {
  private let nextProcessor: LogRecordProcessor
  private let injectedManager: VitalsManager?

  /// - Parameters:
  ///   - nextProcessor: The processor to forward to.
  ///   - vitalsManager: The manager to read. Defaults to the shared one, read at each record.
  public init(nextProcessor: LogRecordProcessor, vitalsManager: VitalsManager? = nil) {
    self.nextProcessor = nextProcessor
    injectedManager = vitalsManager
  }

  public func onEmit(logRecord: ReadableLogRecord) {
    var enhancedRecord = logRecord
    let manager = injectedManager ?? VitalsManagerProvider.getInstance()
    for (key, value) in manager.attributes(addingTo: logRecord.attributes) {
      enhancedRecord.setAttribute(key: key, value: value)
    }
    nextProcessor.onEmit(logRecord: enhancedRecord)
  }

  public func shutdown(explicitTimeout: TimeInterval?) -> ExportResult {
    nextProcessor.shutdown(explicitTimeout: explicitTimeout)
  }

  public func forceFlush(explicitTimeout: TimeInterval?) -> ExportResult {
    nextProcessor.forceFlush(explicitTimeout: explicitTimeout)
  }
}
