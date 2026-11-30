/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import DeviceKit

/// Reads this process's use of the device. Every method can be called from any thread, and none
/// calls out to code that could start a span.
protocol ProcessReader: Sendable {
  /// Nanoseconds on a clock that keeps counting while the device sleeps.
  func now() -> UInt64

  /// CPU time, user and system, of every thread the process has had, in nanoseconds.
  func cpuTime() -> UInt64?

  /// The CPUs available to the process.
  func processorCount() -> Int

  /// The process's physical footprint, in bytes.
  func memoryFootprint() -> UInt64?
}

struct SystemProcessReader: ProcessReader {
  func now() -> UInt64 {
    Device.monotonicTime
  }

  func cpuTime() -> UInt64? {
    Device.processCPUTime
  }

  func processorCount() -> Int {
    Device.activeProcessorCount
  }

  func memoryFootprint() -> UInt64? {
    Device.processMemoryFootprint
  }
}
