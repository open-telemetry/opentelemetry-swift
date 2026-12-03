/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
@testable import Vitals

let second: UInt64 = 1_000_000_000

/// A process whose clock and readings the test sets.
final class FakeProcessReader: ProcessReader, @unchecked Sendable {
  private let lock = NSLock()
  private var _now: UInt64 = 1_000 * second
  private var _cpuTime: UInt64? = 0
  private var _memory: UInt64? = 1
  private var _memoryReads = 0
  private var _cpuReads = 0

  let processors: Int

  init(processors: Int = 4) {
    self.processors = processors
  }

  var memory: UInt64? {
    get { lock.withLock { _memory } }
    set { lock.withLock { _memory = newValue } }
  }

  var cpu: UInt64? {
    get { lock.withLock { _cpuTime } }
    set { lock.withLock { _cpuTime = newValue } }
  }

  var memoryReads: Int { lock.withLock { _memoryReads } }
  var cpuReads: Int { lock.withLock { _cpuReads } }

  func advance(_ nanoseconds: UInt64, cpuTime: UInt64 = 0) {
    lock.withLock {
      _now += nanoseconds
      _cpuTime = _cpuTime.map { $0 + cpuTime }
    }
  }

  func now() -> UInt64 {
    lock.withLock { _now }
  }

  func cpuTime() -> UInt64? {
    lock.withLock {
      _cpuReads += 1
      return _cpuTime
    }
  }

  func processorCount() -> Int {
    processors
  }

  func memoryFootprint() -> UInt64? {
    lock.withLock {
      _memoryReads += 1
      return _memory
    }
  }
}

/// A battery that records every write to its monitoring setting.
@MainActor
final class FakeBattery: BatteryDevice {
  var level: Float
  var isBatteryStateKnown = true
  var monitoringWrites: [Bool] = []
  var levelReads = 0
  var onMonitoringChange: () -> Void = {}
  private var monitoring: Bool

  nonisolated init(level: Float = 0.5, monitoring: Bool = true) {
    self.level = level
    self.monitoring = monitoring
  }

  var isBatteryMonitoringEnabled: Bool {
    get { monitoring }
    set {
      monitoring = newValue
      monitoringWrites.append(newValue)
      onMonitoringChange()
    }
  }

  /// Changes the setting as the app would, without recording it as a write of the module's.
  func appSetsMonitoring(_ enabled: Bool) {
    monitoring = enabled
  }

  var batteryLevel: Float {
    levelReads += 1
    return monitoring ? level : -1
  }
}

extension VitalsManager {
  convenience init(_ process: FakeProcessReader,
                   battery: FakeBattery? = nil,
                   configuration: VitalsConfig = VitalsConfig()) {
    self.init(configuration: configuration, processReader: process, makeBatteryDevice: { battery })
  }
}
