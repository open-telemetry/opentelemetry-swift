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
/// Readings are taken on demand, and each is reused until it expires. Between telemetry, nothing
/// runs, unless `VitalsConfig.periodicEvents` is on.
public final class VitalsManager: @unchecked Sendable {
  private static let nanosecondsPerSecond: Double = 1_000_000_000

  /// The first CPU window's length, unless readings expire sooner, so a long expiration doesn't
  /// leave the first reading missing for as long.
  private static let firstCPUWindow: UInt64 = 1_000_000_000

  /// The shortest CPU window. A shorter one is mostly clock granularity.
  private static let minimumCPUWindow: UInt64 = 100_000_000

  /// The longest CPU window reported, and the oldest battery reading, unless readings expire after
  /// half as long. Past it a value says more about the time nothing was read, such as while the app
  /// was suspended, than about now.
  private static let maximumAge: UInt64 = 60_000_000_000

  /// The shortest `app.vitals` window.
  private static let minimumEventInterval: UInt64 = 1_000_000_000

  /// The scope of the `app.vitals` events.
  static let instrumentationScopeName = "io.opentelemetry.vitals"

  private let configuration: VitalsConfig
  private let processReader: ProcessReader
  private let makeBatteryDevice: @MainActor @Sendable () -> BatteryDevice?
  @MainActor private lazy var batteryReader = BatteryReader(
    device: makeBatteryDevice(),
    enablesMonitoring: configuration.enablesBatteryMonitoring
  )

  private let cpuExpiration: UInt64
  private let memoryExpiration: UInt64
  private let batteryExpiration: UInt64

  private var periodicVitals: PeriodicVitals?

  private let lock = NSLock()
  private var cpuAttempt: UInt64?
  private var cpuWindowStart: CPUSample?
  private var cpuReading: CPUReading?
  private var memoryAttempt: UInt64?
  private var memory: Int?
  private var batteryAttempt: UInt64?
  private var isBatteryRefreshPending = false
  private var battery: (charge: Double, time: UInt64)?

  private struct CPUSample {
    let time: UInt64
    let cpuTime: UInt64
  }

  struct Readings: Equatable {
    var cpu: CPUReading?
    var memoryUsage: Int?
    var batteryCharge: Double?
  }

  /// Starts the first CPU window and, if `periodicEvents` is on, follows the app's visibility to
  /// emit `app.vitals` events through the logger provider registered with `OpenTelemetry` at the
  /// time of each event.
  public convenience init(configuration: VitalsConfig = VitalsConfig()) {
    self.init(configuration: configuration,
              processReader: SystemProcessReader(),
              makeBatteryDevice: { BatteryReader.systemDevice })
  }

  init(configuration: VitalsConfig = VitalsConfig(),
       processReader: ProcessReader,
       makeBatteryDevice: @escaping @MainActor @Sendable () -> BatteryDevice?,
       scheduler: @autoclosure () -> VitalsScheduler = QueueScheduler(),
       visibility: @autoclosure () -> AppVisibility = SystemAppVisibility(),
       emitEvent: @escaping @Sendable ([String: AttributeValue], Date) -> Void = VitalsManager.emitEvent) {
    self.configuration = configuration
    self.processReader = processReader
    self.makeBatteryDevice = makeBatteryDevice
    cpuExpiration = max(Self.nanoseconds(configuration.cpuExpiration), Self.minimumCPUWindow)
    memoryExpiration = Self.nanoseconds(configuration.memoryExpiration)
    batteryExpiration = Self.nanoseconds(configuration.batteryExpiration)
    if configuration.cpu {
      let now = processReader.now()
      cpuAttempt = now
      cpuWindowStart = sampleCPU(at: now)
    }
    if configuration.periodicEvents, configuration.cpu || configuration.memory {
      let periodicVitals = PeriodicVitals(
        interval: max(Self.nanoseconds(configuration.periodicEventInterval), Self.minimumEventInterval),
        cpu: configuration.cpu,
        memory: configuration.memory,
        processReader: processReader,
        scheduler: scheduler(),
        visibility: visibility(),
        emit: emitEvent
      )
      self.periodicVitals = periodicVitals
      periodicVitals.start()
    }
  }

  deinit {
    // A reading in flight holds `periodicVitals` past this point; stopping it drops its event.
    periodicVitals?.stop()
  }

  /// Emits an `app.vitals` event through the logger provider registered at this moment.
  static func emitEvent(_ attributes: [String: AttributeValue], at timestamp: Date) {
    OpenTelemetry.instance.loggerProvider
      .get(instrumentationScopeName: instrumentationScopeName)
      .logRecordBuilder()
      .setEventName(PeriodicVitals.eventName)
      .setSeverity(.info)
      .setTimestamp(timestamp)
      .setAttributes(attributes)
      .emit()
  }

  /// The process's CPU use since the last measurement. Nil until the first window has passed, and
  /// after a window too long to say much about now.
  public var cpu: CPUReading? {
    readings().cpu
  }

  /// The share of the available CPU time the process used, from 0 to 1.
  public var cpuUtilization: Double? {
    cpu?.utilization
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

  /// The current readings as attributes to add to `existing`, without those that are unavailable,
  /// and at most `capacity` of them.
  ///
  /// The CPU attributes are parts of one measurement, so they are added together or not at all: not
  /// if one is there already, nor if all three don't fit. The thread attributes, which describe the
  /// calling thread, go together in the same way. Groups that fit are added in the order CPU,
  /// thread, memory, battery. Without `process`, CPU and memory are neither read nor added.
  func attributes(addingTo existing: [String: AttributeValue] = [:],
                  capacity: Int = .max,
                  process: Bool = true,
                  thread: Bool = true) -> [String: AttributeValue] {
    let readings = readings(process: process)
    var groups: [[String: AttributeValue]] = []
    if process, let cpu = readings.cpu {
      groups.append([
        FederatedSemanticConventions.Process.cpuUtilization.rawValue: .double(cpu.utilization),
        FederatedSemanticConventions.Process.cpuUsedTime.rawValue: .double(cpu.usedTime),
        FederatedSemanticConventions.Process.cpuAvailableTime.rawValue: .double(cpu.availableTime)
      ])
    }
    if thread, configuration.thread, let identifier = Device.currentThreadID {
      groups.append([
        SemanticConventions.Thread.id.rawValue: .int(Int(clamping: identifier)),
        FederatedSemanticConventions.Thread.isMain.rawValue: .bool(Device.isMainThread)
      ])
    }
    if process, let memoryUsage = readings.memoryUsage {
      groups.append([FederatedSemanticConventions.Process.memoryUsage.rawValue: .int(memoryUsage)])
    }
    if let batteryCharge = readings.batteryCharge {
      groups.append([FederatedSemanticConventions.Hw.batteryCharge.rawValue: .double(batteryCharge)])
    }
    var attributes: [String: AttributeValue] = [:]
    for group in groups where attributes.count + group.count <= capacity && group.keys.allSatisfy({ existing[$0] == nil }) {
      attributes.merge(group) { $1 }
    }
    return attributes
  }

  /// Without `process`, refreshes only the battery reading, and leaves CPU and memory as they are.
  func readings(process: Bool = true) -> Readings {
    let isBatteryDue: Bool = lock.withLock {
      let now = processReader.now()
      if process {
        refreshCPUIfDue(at: now)
        refreshMemoryIfDue(at: now)
      }
      return claimBatteryRefreshIfDue(at: now)
    }
    // Outside the lock: turning battery monitoring on can post notifications, and an observer of
    // one can start a span, which reads the vitals again on this thread.
    if isBatteryDue {
      refreshBattery()
    }
    return lock.withLock {
      Readings(cpu: cpuReading, memoryUsage: memory, batteryCharge: freshBatteryCharge())
    }
  }

  private func refreshMemoryIfDue(at now: UInt64) {
    guard configuration.memory, Self.isDue(memoryAttempt, after: memoryExpiration, at: now) else { return }
    memoryAttempt = now
    memory = processReader.memoryFootprint().map { Int(clamping: $0) }
  }

  /// Claims the refresh, so of several threads only one carries it out, and none claims another
  /// while one waits for the main thread.
  private func claimBatteryRefreshIfDue(at now: UInt64) -> Bool {
    guard configuration.battery, !isBatteryRefreshPending,
          Self.isDue(batteryAttempt, after: batteryExpiration, at: now) else { return false }
    batteryAttempt = now
    isBatteryRefreshPending = true
    return true
  }

  private func refreshCPUIfDue(at now: UInt64) {
    let window = cpuReading == nil ? min(cpuExpiration, Self.firstCPUWindow) : cpuExpiration
    guard configuration.cpu, Self.isDue(cpuAttempt, after: window, at: now) else { return }
    cpuAttempt = now
    let start = cpuWindowStart
    cpuWindowStart = sampleCPU(at: now)
    cpuReading = nil
    guard let start, let end = cpuWindowStart, end.cpuTime >= start.cpuTime else { return }
    let elapsed = end.time - start.time
    guard elapsed > 0, elapsed <= Self.maximumAge(expiration: cpuExpiration) else { return }
    cpuReading = CPUReading(
      usedTime: Double(end.cpuTime - start.cpuTime) / Self.nanosecondsPerSecond,
      availableTime: Double(elapsed) / Self.nanosecondsPerSecond * Double(max(processReader.processorCount(), 1))
    )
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
      isBatteryRefreshPending = false
    }
  }

  private func freshBatteryCharge() -> Double? {
    guard let battery,
          processReader.now() - battery.time <= Self.maximumAge(expiration: batteryExpiration) else { return nil }
    return battery.charge
  }

  private static func isDue(_ last: UInt64?, after interval: UInt64, at now: UInt64) -> Bool {
    guard let last else { return true }
    return now - last >= interval
  }

  private static func maximumAge(expiration: UInt64) -> UInt64 {
    let (doubled, overflow) = expiration.multipliedReportingOverflow(by: 2)
    return max(maximumAge, overflow ? .max : doubled)
  }

  private static func nanoseconds(_ seconds: TimeInterval) -> UInt64 {
    guard seconds > 0 else { return 0 }
    return UInt64(exactly: (seconds * nanosecondsPerSecond).rounded()) ?? .max
  }
}
