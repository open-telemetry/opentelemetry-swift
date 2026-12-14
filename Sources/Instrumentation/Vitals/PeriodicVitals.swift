/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import InstrumentationSemanticConventions
import OpenTelemetryApi

/// Runs work on one serial queue, now or after a delay.
protocol VitalsScheduler: Sendable {
  func async(_ work: @escaping @Sendable () -> Void)

  /// Runs `work` after `nanoseconds`, unless the returned timer is cancelled first.
  func schedule(after nanoseconds: UInt64, _ work: @escaping @Sendable () -> Void) -> VitalsTimer
}

protocol VitalsTimer: Sendable {
  func cancel()
}

/// A serial queue of utility priority, off the main thread.
struct QueueScheduler: VitalsScheduler {
  let queue = DispatchQueue(label: "io.opentelemetry.vitals", qos: .utility)

  func async(_ work: @escaping @Sendable () -> Void) {
    queue.async(execute: work)
  }

  func schedule(after nanoseconds: UInt64, _ work: @escaping @Sendable () -> Void) -> VitalsTimer {
    let item = DispatchWorkItem(block: work)
    queue.asyncAfter(deadline: Self.deadline(after: nanoseconds, from: .now()), execute: item)
    return WorkItemTimer(item: item)
  }

  /// `now` plus `nanoseconds`, in 64 bits: `DispatchTimeInterval.nanoseconds` takes an `Int`, which
  /// is 32 bits on `arm64_32` watches and would cut a 30 second delay to about two seconds.
  static func deadline(after nanoseconds: UInt64, from now: DispatchTime) -> DispatchTime {
    let (deadline, overflow) = now.uptimeNanoseconds.addingReportingOverflow(nanoseconds)
    return overflow ? .distantFuture : DispatchTime(uptimeNanoseconds: deadline)
  }

  /// `DispatchWorkItem` is thread-safe, but not marked `Sendable` on every SDK.
  private struct WorkItemTimer: VitalsTimer, @unchecked Sendable {
    let item: DispatchWorkItem

    func cancel() {
      item.cancel()
    }
  }
}

/// Emits an `app.vitals` event at the end of each window of the interval while the app is visible,
/// and one with memory only two seconds after it becomes visible.
///
/// Readings are taken on the scheduler's queue, which alone touches the window state. Each change of
/// visibility advances `generation` at once, on the main thread, so work already queued for an
/// earlier visit neither reads nor emits. The windows are its own: the stamping cache in
/// `VitalsManager` neither shortens them nor is shortened by them.
final class PeriodicVitals: @unchecked Sendable {
  /// The event's name. Not in the federated registry's generated constants, which have no events.
  static let eventName = "app.vitals"

  /// The delay of the memory reading after the app becomes visible, past the busiest part of a
  /// launch or return.
  static let memoryDelay: UInt64 = 2_000_000_000

  private static let nanosecondsPerSecond: Double = 1_000_000_000

  private struct Sample {
    let time: UInt64
    let cpuTime: UInt64?
  }

  private let interval: UInt64
  private let readsCPU: Bool
  private let readsMemory: Bool
  private let processReader: ProcessReader
  private let scheduler: VitalsScheduler
  private let visibility: AppVisibility
  private let emit: @Sendable ([String: AttributeValue], Date) -> Void

  private let lock = NSLock()
  private var reportedVisibility = false
  private var generation = 0
  private var isStopped = false

  // On the scheduler's queue only.
  private var windowStart: Sample?
  private var memoryTimer: VitalsTimer?
  private var windowTimer: VitalsTimer?

  /// - Parameter emit: Called on the scheduler's queue with the attributes of one event and the
  ///   time of its readings.
  init(interval: UInt64,
       cpu: Bool,
       memory: Bool,
       processReader: ProcessReader,
       scheduler: VitalsScheduler,
       visibility: AppVisibility,
       emit: @escaping @Sendable ([String: AttributeValue], Date) -> Void) {
    self.interval = interval
    readsCPU = cpu
    readsMemory = memory
    self.processReader = processReader
    self.scheduler = scheduler
    self.visibility = visibility
    self.emit = emit
  }

  func start() {
    visibility.start { [weak self] isVisible in
      self?.visibilityChanged(to: isVisible ?? false)
    }
  }

  /// Stops following the visibility, and drops the work of the current visit, so a reading in
  /// flight on the scheduler's queue isn't emitted.
  func stop() {
    let wasStopped = lock.withLock {
      defer {
        isStopped = true
        generation += 1
      }
      return isStopped
    }
    guard !wasStopped else { return }
    visibility.stop()
  }

  deinit {
    // A queued block holds the instance while it runs, so none is running now.
    stop()
    memoryTimer?.cancel()
    windowTimer?.cancel()
  }

  private func visibilityChanged(to isVisible: Bool) {
    let current: Int? = lock.withLock {
      guard !isStopped, isVisible != reportedVisibility else { return nil }
      reportedVisibility = isVisible
      generation += 1
      return generation
    }
    guard let current else { return }
    scheduler.async { [weak self] in self?.startVisit(current, isVisible: isVisible) }
  }

  private func isCurrent(_ visit: Int) -> Bool {
    lock.withLock { generation == visit }
  }

  /// Drops the window and the memory reading of the last visit, and if the app is now visible,
  /// starts them anew.
  private func startVisit(_ visit: Int, isVisible: Bool) {
    memoryTimer?.cancel()
    windowTimer?.cancel()
    memoryTimer = nil
    windowTimer = nil
    windowStart = nil
    guard isVisible, isCurrent(visit) else { return }
    startWindow(visit, from: sample())
    if readsMemory {
      memoryTimer = scheduler.schedule(after: Self.memoryDelay) { [weak self] in self?.readMemory(visit) }
    }
  }

  /// Starts a window at `start`, and the timer for its end an interval after it.
  private func startWindow(_ visit: Int, from start: Sample) {
    windowStart = start
    let now = processReader.now()
    let spent = now > start.time ? now - start.time : 0
    windowTimer = scheduler.schedule(after: interval - min(spent, interval)) { [weak self] in self?.endWindow(visit) }
  }

  private func readMemory(_ visit: Int) {
    memoryTimer = nil
    guard isCurrent(visit) else { return }
    let attributes = memoryAttributes()
    let time = Date()
    guard isCurrent(visit) else { return }
    emitIfAny(attributes, at: time)
  }

  private func endWindow(_ visit: Int) {
    guard isCurrent(visit) else { return }
    let start = windowStart
    let end = sample()
    let time = Date()
    var attributes = memoryAttributes()
    if let start {
      attributes.merge(cpuAttributes(from: start, to: end)) { $1 }
    }
    // The next window starts where this one ended, so time spent reading memory and exporting
    // belongs to it.
    startWindow(visit, from: end)
    // The app was hidden while this window was read, so the window was cut short.
    guard isCurrent(visit) else { return }
    emitIfAny(attributes, at: time)
  }

  /// The time, which bounds the window whatever is read, and the CPU time if that is read.
  private func sample() -> Sample {
    Sample(time: processReader.now(), cpuTime: readsCPU ? processReader.cpuTime() : nil)
  }

  /// The CPU attributes of the window, or none if it can't be measured, or is over twice the
  /// interval long, which means the timer was held up, as while the process is suspended.
  private func cpuAttributes(from start: Sample, to end: Sample) -> [String: AttributeValue] {
    guard let startCPU = start.cpuTime, let endCPU = end.cpuTime, endCPU >= startCPU,
          end.time > start.time else { return [:] }
    let elapsed = end.time - start.time
    let (longest, overflow) = interval.multipliedReportingOverflow(by: 2)
    guard overflow || elapsed <= longest else { return [:] }
    let processors = processReader.processorCount()
    guard processors > 0 else { return [:] }
    let reading = CPUReading(
      usedTime: Double(endCPU - startCPU) / Self.nanosecondsPerSecond,
      availableTime: Double(elapsed) / Self.nanosecondsPerSecond * Double(processors)
    )
    guard reading.utilization.isFinite, (0 ... 1).contains(reading.utilization) else { return [:] }
    return [
      FederatedSemanticConventions.Process.cpuUtilization.rawValue: .double(reading.utilization),
      FederatedSemanticConventions.Process.cpuUsedTime.rawValue: .double(reading.usedTime),
      FederatedSemanticConventions.Process.cpuAvailableTime.rawValue: .double(reading.availableTime),
      FederatedSemanticConventions.Process.cpuCount.rawValue: .int(processors)
    ]
  }

  private func memoryAttributes() -> [String: AttributeValue] {
    guard readsMemory, let footprint = processReader.memoryFootprint() else { return [:] }
    return [
      FederatedSemanticConventions.Process.memoryUsage.rawValue: .int(Int(clamping: footprint)),
      FederatedSemanticConventions.Memory.basis.rawValue: .string("phys_footprint")
    ]
  }

  private func emitIfAny(_ attributes: [String: AttributeValue], at time: Date) {
    guard !attributes.isEmpty else { return }
    emit(attributes, time)
  }
}
