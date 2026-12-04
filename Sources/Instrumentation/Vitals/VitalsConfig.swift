/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation

/// Which readings a `VitalsManager` takes, and how long it reuses each.
public struct VitalsConfig: Sendable {
  /// Whether to read the process's CPU use.
  public let cpu: Bool

  /// Whether to read the process's memory use.
  public let memory: Bool

  /// Whether to read the battery charge.
  public let battery: Bool

  /// Whether to stamp the thread a span starts on or a log record is emitted on.
  public let thread: Bool

  /// Whether to turn on the device's battery monitoring, which the battery charge needs, if it is
  /// off when the battery is first read. It is never turned on again after that, and never off.
  public let enablesBatteryMonitoring: Bool

  /// How long a CPU reading is reused, in seconds. Also the length of the window it averages, since
  /// the next reading measures from this one. Values under a tenth of a second count as that.
  public let cpuExpiration: TimeInterval

  /// How long a memory reading is reused, in seconds.
  public let memoryExpiration: TimeInterval

  /// How long a battery reading is reused, in seconds.
  public let batteryExpiration: TimeInterval

  /// Whether to emit an `app.vitals` event with the CPU and memory readings at the end of every
  /// `periodicEventInterval` while the app is visible, and one with memory only two seconds after it
  /// becomes visible. Off by default. The readings are taken off the main thread, and follow `cpu`
  /// and `memory`.
  public let periodicEvents: Bool

  /// The length of each `app.vitals` window, in seconds. Default 30. Values under a second, and
  /// undefined ones, count as a second.
  public let periodicEventInterval: TimeInterval

  /// A negative or undefined expiration counts as zero, which takes a new reading every time.
  public init(cpu: Bool = true,
              memory: Bool = true,
              battery: Bool = true,
              thread: Bool = true,
              enablesBatteryMonitoring: Bool = true,
              cpuExpiration: TimeInterval = 1,
              memoryExpiration: TimeInterval = 1,
              batteryExpiration: TimeInterval = 1,
              periodicEvents: Bool = false,
              periodicEventInterval: TimeInterval = 30) {
    self.cpu = cpu
    self.memory = memory
    self.battery = battery
    self.thread = thread
    self.enablesBatteryMonitoring = enablesBatteryMonitoring
    self.cpuExpiration = cpuExpiration
    self.memoryExpiration = memoryExpiration
    self.batteryExpiration = batteryExpiration
    self.periodicEvents = periodicEvents
    self.periodicEventInterval = periodicEventInterval
  }
}
