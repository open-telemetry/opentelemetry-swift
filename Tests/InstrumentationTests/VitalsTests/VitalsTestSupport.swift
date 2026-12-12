/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import OpenTelemetryApi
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
  private var _onMemoryRead: (@Sendable () -> Void)?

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

  /// Called at each memory reading, outside the lock, as if the reading took that long.
  var onMemoryRead: (@Sendable () -> Void)? {
    get { lock.withLock { _onMemoryRead } }
    set { lock.withLock { _onMemoryRead = newValue } }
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
    onMemoryRead?()
    return lock.withLock {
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

/// A scheduler on the fake process's clock. Queued work runs when the test drains it, and timers
/// when the clock passes their deadline.
final class FakeScheduler: VitalsScheduler, @unchecked Sendable {
  private final class Timer: VitalsTimer, @unchecked Sendable {
    let deadline: UInt64
    let order: Int
    let work: @Sendable () -> Void
    private let lock = NSLock()
    private var _isCancelled = false

    init(deadline: UInt64, order: Int, work: @escaping @Sendable () -> Void) {
      self.deadline = deadline
      self.order = order
      self.work = work
    }

    var isCancelled: Bool {
      lock.withLock { _isCancelled }
    }

    func cancel() {
      lock.withLock { _isCancelled = true }
    }
  }

  private let process: FakeProcessReader
  private let lock = NSLock()
  private var queued: [@Sendable () -> Void] = []
  private var timers: [Timer] = []
  private var scheduled = 0

  init(_ process: FakeProcessReader) {
    self.process = process
  }

  /// The timers neither run nor cancelled.
  var pendingTimers: Int {
    lock.withLock { timers.count { !$0.isCancelled } }
  }

  func async(_ work: @escaping @Sendable () -> Void) {
    lock.withLock { queued.append(work) }
  }

  func schedule(after nanoseconds: UInt64, _ work: @escaping @Sendable () -> Void) -> VitalsTimer {
    lock.withLock {
      scheduled += 1
      let timer = Timer(deadline: process.now() + nanoseconds, order: scheduled, work: work)
      timers.append(timer)
      return timer
    }
  }

  /// Runs the queued work, including work it queues.
  func drain() {
    while let work = lock.withLock({ queued.isEmpty ? nil : queued.removeFirst() }) {
      work()
    }
  }

  /// Runs the timers whose deadline has passed, in order, without moving the clock.
  func fireDueTimers() {
    while let timer = nextTimer(dueBy: process.now()) {
      timer.work()
    }
  }

  /// Moves the clock on by `nanoseconds`, stopping at each deadline on the way to run its timer,
  /// with the process using `cpuShare` of one CPU throughout.
  func advance(_ nanoseconds: UInt64, cpuShare: Double = 0) {
    drain()
    let end = process.now() + nanoseconds
    while let timer = nextTimer(dueBy: end) {
      step(to: max(timer.deadline, process.now()), cpuShare: cpuShare)
      timer.work()
      drain()
    }
    step(to: end, cpuShare: cpuShare)
  }

  private func step(to time: UInt64, cpuShare: Double) {
    guard time > process.now() else { return }
    let elapsed = time - process.now()
    process.advance(elapsed, cpuTime: UInt64(Double(elapsed) * cpuShare))
  }

  private func nextTimer(dueBy time: UInt64) -> Timer? {
    lock.withLock {
      timers.removeAll { $0.isCancelled }
      guard let next = timers.filter({ $0.deadline <= time }).min(by: { ($0.deadline, $0.order) < ($1.deadline, $1.order) }) else {
        return nil
      }
      timers.removeAll { $0 === next }
      return next
    }
  }
}

/// A visibility the test sets. Tests run on the main thread, where changes are reported.
final class FakeVisibility: AppVisibility, @unchecked Sendable {
  private let lock = NSLock()
  private var onChange: (@MainActor @Sendable (Bool?) -> Void)?
  private var initial: Bool?
  private var _stops = 0

  init(_ initial: Bool? = true) {
    self.initial = initial
  }

  var isStarted: Bool {
    lock.withLock { onChange != nil }
  }

  var stops: Int {
    lock.withLock { _stops }
  }

  func start(_ onChange: @escaping @MainActor @Sendable (Bool?) -> Void) {
    lock.withLock { self.onChange = onChange }
    let initial = lock.withLock { self.initial }
    MainActor.assumeIsolated { onChange(initial) }
  }

  func stop() {
    lock.withLock {
      _stops += 1
      onChange = nil
    }
  }

  func set(_ isVisible: Bool?) {
    let onChange = lock.withLock { self.onChange }
    MainActor.assumeIsolated { onChange?(isVisible) }
  }
}

/// The `app.vitals` events a manager emits.
final class EmittedEvents: @unchecked Sendable {
  private let lock = NSLock()
  private var _all: [[String: AttributeValue]] = []
  private var _onEmit: (@Sendable () -> Void)?

  /// Called after each event is recorded, as if exporting it took that long.
  var onEmit: (@Sendable () -> Void)? {
    get { lock.withLock { _onEmit } }
    set { lock.withLock { _onEmit = newValue } }
  }

  var all: [[String: AttributeValue]] {
    lock.withLock { _all }
  }

  func append(_ attributes: [String: AttributeValue]) {
    lock.withLock { _all.append(attributes) }
    onEmit?()
  }
}

extension VitalsManager {
  convenience init(_ process: FakeProcessReader,
                   scheduler: FakeScheduler,
                   visibility: FakeVisibility,
                   events: EmittedEvents,
                   configuration: VitalsConfig = VitalsConfig(battery: false, periodicEvents: true)) {
    self.init(configuration: configuration,
              processReader: process,
              makeBatteryDevice: { nil },
              scheduler: scheduler,
              visibility: visibility,
              emitEvent: { attributes, _ in events.append(attributes) })
  }
}
