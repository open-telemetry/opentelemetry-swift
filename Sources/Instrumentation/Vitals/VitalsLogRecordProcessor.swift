/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import OpenTelemetryApi
import OpenTelemetrySdk

/// Adds CPU, memory and battery readings, and the current thread, to every log record, then forwards it. A reading the
/// record already carries is left alone, and a group of attributes that would pass `logLimits` is left off whole. An
/// `app.vitals` event gets no CPU or memory readings, as it carries its own, and no thread, as the SDK emits it on a
/// queue of its own.
public final class VitalsLogRecordProcessor: LogRecordProcessor {
  private let nextProcessor: LogRecordProcessor
  private let injectedManager: VitalsManager?
  private let logLimits: LogLimits

  /// - Parameters:
  ///   - nextProcessor: The processor to forward to.
  ///   - vitalsManager: The manager to read. Defaults to the shared one, read at each record.
  ///   - logLimits: The limits the logger provider was built with. A record can't tell the processor
  ///     its limits, so pass them here. Defaults to the SDK's.
  public init(nextProcessor: LogRecordProcessor, vitalsManager: VitalsManager? = nil, logLimits: LogLimits = LogLimits()) {
    self.nextProcessor = nextProcessor
    injectedManager = vitalsManager
    self.logLimits = logLimits
  }

  public func onEmit(logRecord: ReadableLogRecord) {
    var enhancedRecord = logRecord
    let manager = injectedManager ?? VitalsManagerProvider.getInstance()
    let capacity = logLimits.maxAttributeCount - logRecord.attributes.count
    let isVitalsEvent = logRecord.eventName == PeriodicVitals.eventName
      && logRecord.instrumentationScopeInfo.name == VitalsManager.instrumentationScopeName
    let added = manager.attributes(addingTo: logRecord.attributes, capacity: capacity,
                                   process: !isVitalsEvent, thread: !isVitalsEvent)
    for (key, value) in added {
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
