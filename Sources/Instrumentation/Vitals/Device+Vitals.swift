/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

@preconcurrency import Darwin
import DeviceKit
import Foundation
#if os(iOS)
  import UIKit
#elseif os(watchOS)
  import WatchKit
#endif

/// The readings DeviceKit lacks, and a battery reading without its side effects.
extension Device {
  /// Nanoseconds on a clock that keeps counting while the device sleeps.
  static var monotonicTime: UInt64 {
    clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
  }

  /// CPU time, user and system, of every thread this process has had, in nanoseconds.
  static var processCPUTime: UInt64? {
    let time = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
    return time == 0 ? nil : time
  }

  /// The CPUs available to this process.
  static var activeProcessorCount: Int {
    ProcessInfo.processInfo.activeProcessorCount
  }

  /// This process's physical footprint, in bytes.
  static var processMemoryFootprint: UInt64? {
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

  /// The system-wide identifier of the calling thread, or nil if it can't be read.
  static var currentThreadID: UInt64? {
    var identifier: UInt64 = 0
    return pthread_threadid_np(nil, &identifier) == 0 ? identifier : nil
  }

  /// Whether the calling thread is the main one.
  static var isMainThread: Bool {
    pthread_main_np() == 1
  }

  #if os(iOS) || os(watchOS)
    /// The battery charge, from 0 to 1, or nil if unknown. DeviceKit's `batteryLevel` turns
    /// monitoring on for each reading and reports an unknown state as full, so this asks it only
    /// when monitoring is on and the state and level are known.
    @MainActor
    static var knownBatteryCharge: Double? {
      #if os(iOS)
        let device = UIDevice.current
      #else
        let device = WKInterfaceDevice.current()
      #endif
      guard device.isBatteryMonitoringEnabled, device.batteryState != .unknown, device.batteryLevel >= 0 else {
        return nil
      }
      return current.batteryLevel.map { Double($0) / 100 }
    }
  #endif
}
