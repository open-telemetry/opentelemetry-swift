/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

@preconcurrency import Darwin
import Foundation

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
    clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
  }

  func cpuTime() -> UInt64? {
    let time = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
    return time == 0 ? nil : time
  }

  func processorCount() -> Int {
    ProcessInfo.processInfo.activeProcessorCount
  }

  func memoryFootprint() -> UInt64? {
    var info = task_vm_info_data_t()
    let words = MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
    var count = mach_msg_type_number_t(words)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
      pointer.withMemoryRebound(to: integer_t.self, capacity: words) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    guard result == KERN_SUCCESS else { return nil }
    return info.phys_footprint
  }
}
