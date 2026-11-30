/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import InstrumentationSemanticConventions
import OpenTelemetryApi

/// Reads the process's CPU and memory use and the device's battery charge, which
/// `VitalsSpanProcessor` and `VitalsLogRecordProcessor` stamp on telemetry.
///
/// Readings are taken on demand, at most once a second. Between telemetry, nothing runs.
public final class VitalsManager: @unchecked Sendable {
  static let refreshInterval: UInt64 = 1_000_000_000

  /// The longest CPU window reported, and the oldest battery reading. Past it a value says more
  /// about the time nothing was read, such as while the app was suspended, than about now.
  static let maximumAge: UInt64 = 60_000_000_000

  private let configuration: VitalsConfig
  private let processReader: ProcessReader
  private let makeBatteryDevice: @MainActor @Sendable () -> BatteryDevice?
  @MainActor private lazy var batteryReader = BatteryReader(
    device: makeBatteryDevice(),
    enablesMonitoring: configuration.enablesBatteryMonitoring
  )

  private let lock = NSLock()
  private var lastRefresh: UInt64?
  private var cpuWindowStart: CPUSample?
  private var cpu: Double?
  private var memory: Int?
  private var battery: (charge: Double, time: UInt64)?

  private struct CPUSample {
    let time: UInt64
    let cpuTime: UInt64
  }

  struct Readings: Equatable {
    var cpuUtilization: Double?
    var memoryUsage: Int?
    var batteryCharge: Double?
  }

  public convenience init(configuration: VitalsConfig = VitalsConfig()) {
    self.init(configuration: configuration,
              processReader: SystemProcessReader(),
              makeBatteryDevice: { BatteryReader.systemDevice })
  }

  init(configuration: VitalsConfig = VitalsConfig(),
       processReader: ProcessReader,
       makeBatteryDevice: @escaping @MainActor @Sendable () -> BatteryDevice?) {
    self.configuration = configuration
    self.processReader = processReader
    self.makeBatteryDevice = makeBatteryDevice
    if configuration.cpu {
      cpuWindowStart = sampleCPU(at: processReader.now())
    }
  }

  /// The share of the available CPU time the process used since the last measurement, from 0 to 1.
  /// Nil until a second has passed, and after a minute without a reading.
  public var cpuUtilization: Double? {
    readings().cpuUtilization
  }

  /// The process's physical footprint, in bytes.
  public var memoryUsage: Int? {
    readings().memoryUsage
  }

  /// The remaining fraction of the device's battery charge, from 0 to 1. Nil where the platform
  /// reports none, and while battery monitoring is off.
  public var batteryCharge: Double? {
    readings().batteryCharge
  }

  /// The current readings as attributes, without those that are unavailable.
  func attributes() -> [String: AttributeValue] {
    let readings = readings()
    var attributes: [String: AttributeValue] = [:]
    attributes[FederatedSemanticConventions.Process.cpuUtilization.rawValue] = readings.cpuUtilization.map { .double($0) }
    attributes[FederatedSemanticConventions.Process.memoryUsage.rawValue] = readings.memoryUsage.map { .int($0) }
    attributes[FederatedSemanticConventions.Hw.batteryCharge.rawValue] = readings.batteryCharge.map { .double($0) }
    return attributes
  }

  func readings() -> Readings {
    let isDue = lock.withLock { refreshProcessReadingsIfDue() }
    // Outside the lock: turning battery monitoring on can post notifications, and an observer of
    // one can start a span, which reads the vitals again on this thread.
    if isDue, configuration.battery {
      refreshBattery()
    }
    return lock.withLock {
      Readings(cpuUtilization: cpu, memoryUsage: memory, batteryCharge: freshBatteryCharge())
    }
  }

  /// Claims the refresh, so of several threads only one carries it out.
  private func refreshProcessReadingsIfDue() -> Bool {
    let now = processReader.now()
    if let lastRefresh, now < lastRefresh + Self.refreshInterval { return false }
    lastRefresh = now
    if configuration.cpu {
      refreshCPU(at: now)
    }
    if configuration.memory {
      memory = processReader.memoryFootprint().map { Int(clamping: $0) }
    }
    return true
  }

  private func refreshCPU(at now: UInt64) {
    guard let end = sampleCPU(at: now) else {
      cpuWindowStart = nil
      cpu = nil
      return
    }
    guard let start = cpuWindowStart else {
      cpuWindowStart = end
      return
    }
    let elapsed = end.time - start.time
    guard elapsed >= Self.refreshInterval else { return }
    cpuWindowStart = end
    guard elapsed <= Self.maximumAge, end.cpuTime >= start.cpuTime else {
      cpu = nil
      return
    }
    let available = Double(elapsed) * Double(max(processReader.processorCount(), 1))
    cpu = Double(end.cpuTime - start.cpuTime) / available
  }

  private func sampleCPU(at time: UInt64) -> CPUSample? {
    processReader.cpuTime().map { CPUSample(time: time, cpuTime: $0) }
  }

  /// Reads the battery at once on the main thread. Elsewhere it asks the main thread to, without
  /// waiting, because the main thread may itself be waiting for this one.
  private func refreshBattery() {
    if Thread.isMainThread {
      MainActor.assumeIsolated { storeBatteryCharge() }
    } else {
      DispatchQueue.main.async { self.storeBatteryCharge() }
    }
  }

  @MainActor
  private func storeBatteryCharge() {
    let charge = batteryReader.charge()
    lock.withLock {
      battery = charge.map { ($0, processReader.now()) }
    }
  }

  private func freshBatteryCharge() -> Double? {
    guard let battery, processReader.now() - battery.time <= Self.maximumAge else { return nil }
    return battery.charge
  }
}
