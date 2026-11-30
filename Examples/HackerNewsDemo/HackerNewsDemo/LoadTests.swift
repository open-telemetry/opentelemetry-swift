/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import InstrumentationSemanticConventions
import OpenTelemetryApi
import SwiftUI
import Vitals

/// A load that ramps from a minimum to a maximum. It belongs to the process, not to the sheet that
/// starts it, so it goes on when the sheet is dismissed.
@MainActor
class LoadTest: ObservableObject {
  @Published var minimum: Double
  @Published var maximum: Double
  @Published var duration = 30
  @Published private(set) var isRunning = false
  @Published private(set) var elapsed: TimeInterval = 0
  @Published private(set) var target: Double = 0
  @Published private(set) var logCount = 0
  @Published private(set) var lastOutcome: String?

  let name: String
  let type: String
  let unit: String

  private let toast: TimelineToast
  private var timer: Timer?
  private var startUptime: TimeInterval = 0

  init(name: String, type: String, unit: String, minimum: Double, maximum: Double, toast: TimelineToast) {
    self.name = name
    self.type = type
    self.unit = unit
    self.minimum = minimum
    self.maximum = maximum
    self.toast = toast
    for notification in stopNotifications {
      NotificationCenter.default.addObserver(forName: notification, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.stopIfUnsafe(notification) }
      }
    }
  }

  var progress: Double { min(elapsed / Double(duration), 1) }

  var summary: String {
    isRunning ? "Running \(Int(elapsed))/\(duration)s" : "Tap to configure"
  }

  /// The notifications that may mean the load is too much for the device.
  var stopNotifications: [Notification.Name] { [] }
  func stopIfUnsafe(_ notification: Notification.Name) {}
  func apply(target: Double) {}
  func release() {}
  var logAttributes: [String: AttributeValue] { [:] }
  /// The live value the toast shows.
  var liveValue: String { "" }

  private func updateToast() {
    toast.show(text: "\(name) \(liveValue) · \(Int(elapsed))/\(duration)s", progress: progress)
  }

  func start() {
    guard !isRunning else { return }
    isRunning = true
    elapsed = 0
    logCount = 0
    lastOutcome = nil
    startUptime = ProcessInfo.processInfo.systemUptime
    target = minimum
    apply(target: target)
    updateToast()
    let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    self.timer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  func stop(outcome: String = "Stopped") {
    guard isRunning else { return }
    timer?.invalidate()
    timer = nil
    emit("\(name) Test Completed", attributes: ["test.total_duration": .double(elapsed)])
    release()
    isRunning = false
    target = 0
    let outcome = "\(outcome) after \(Int(elapsed))s"
    lastOutcome = outcome
    toast.finish(text: "\(name) test: \(outcome)")
  }

  private func tick() {
    elapsed = ProcessInfo.processInfo.systemUptime - startUptime
    target = minimum + (maximum - minimum) * progress
    if Int(elapsed) > logCount {
      logCount += 1
      emit("\(name) Test Progress \(String(format: "%.1f", elapsed))/\(duration)s", attributes: [
        "test.elapsed_seconds": .double(elapsed),
        "test.duration_seconds": .int(duration),
        "test.progress_percent": .double(progress * 100)
      ])
    }
    if elapsed >= Double(duration) {
      stop(outcome: "Finished")
    } else {
      apply(target: target)
      updateToast()
    }
  }

  private func emit(_ eventName: String, attributes: [String: AttributeValue]) {
    OpenTelemetry.instance.loggerProvider.get(instrumentationScopeName: debugScope)
      .logRecordBuilder()
      .setEventName(eventName)
      .setTimestamp(Date())
      .setAttributes(attributes.merging(logAttributes) { $1 }.merging([
        "test.type": .string(type),
        "test.minimum": .double(minimum),
        "test.maximum": .double(maximum)
      ]) { $1 })
      .emit()
  }
}

/// Keeps a share of every core busy, as a percentage of all of them.
final class CPULoadTest: LoadTest {
  static let shared = CPULoadTest()

  /// Read by the worker threads.
  private final class Load: @unchecked Sendable {
    private let lock = NSLock()
    private var _share: Double? = 0
    /// Nil once the workers should end.
    var share: Double? {
      get { lock.withLock { _share } }
      set { lock.withLock { _share = newValue } }
    }
  }

  private var load: Load?

  private init() {
    super.init(name: "CPU", type: "cpu_load", unit: "%", minimum: 10, maximum: 50,
               toast: TimelineToast(color: .systemOrange, row: 0))
  }

  override var stopNotifications: [Notification.Name] { [ProcessInfo.thermalStateDidChangeNotification] }

  override func stopIfUnsafe(_ notification: Notification.Name) {
    if isRunning, ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
      stop(outcome: "Stopped, the device is hot,")
    }
  }

  override var logAttributes: [String: AttributeValue] {
    ["test.cpu_intensity": .double(target.rounded() / 100)]
  }

  override var liveValue: String {
    VitalsManagerProvider.getInstance().cpuUtilization.map { "\(Int(($0 * 100).rounded()))%" } ?? "—"
  }

  override func apply(target: Double) {
    if load == nil {
      let load = Load()
      self.load = load
      for _ in 0 ..< ProcessInfo.processInfo.activeProcessorCount {
        let thread = Thread { Self.work(load) }
        thread.qualityOfService = .userInitiated
        thread.start()
      }
    }
    load?.share = target / 100
  }

  override func release() {
    load?.share = nil
    load = nil
  }

  /// Works for a share of each slot and sleeps for the rest.
  private nonisolated static func work(_ load: Load) {
    let slot: TimeInterval = 0.05
    var counter = 1.0
    while let share = load.share {
      let end = ProcessInfo.processInfo.systemUptime + slot * share
      while ProcessInfo.processInfo.systemUptime < end {
        for i in 1 ... 500 { counter += sin(Double(i)) }
      }
      if share < 1 { Thread.sleep(forTimeInterval: slot * (1 - share)) }
    }
    if counter == 0 { print(counter) }
  }
}

/// Holds memory, in megabytes.
final class MemoryLoadTest: LoadTest {
  static let shared = MemoryLoadTest()
  nonisolated static let megabyte = 1_048_576
  nonisolated static let limit: Double = 500

  @Published private(set) var allocatedMegabytes = 0
  /// The app's memory use, in bytes, when the last run started.
  @Published private(set) var baseline: Int?
  /// The most the app has used over the baseline in the last run, in bytes.
  @Published private(set) var peakOverBaseline = 0

  /// Reads anew each time, so that the baseline isn't one taken during an earlier run, and no peak
  /// is missed.
  private let baselineReader = VitalsManager(
    configuration: VitalsConfig(cpu: false, battery: false, thread: false, memoryExpiration: 0)
  )

  /// Touched only on `queue`.
  private final class Blocks: @unchecked Sendable {
    var pointers: [UnsafeMutableRawPointer] = []
  }

  private let queue = DispatchQueue(label: "HackerNewsDemo.memoryLoad", qos: .userInitiated)
  private let blocks = Blocks()

  private init() {
    super.init(name: "Memory", type: "memory_load", unit: "MB", minimum: 0, maximum: 50,
               toast: TimelineToast(color: .systemBlue, row: 1))
  }

  override var stopNotifications: [Notification.Name] {
    [UIApplication.didReceiveMemoryWarningNotification, UIApplication.didEnterBackgroundNotification]
  }

  override func stopIfUnsafe(_ notification: Notification.Name) {
    let reason = notification == UIApplication.didEnterBackgroundNotification ? "in the background" : "memory is low"
    stop(outcome: "Stopped, \(reason),")
  }

  override var logAttributes: [String: AttributeValue] {
    ["test.memory_allocated_mb": .double(Double(allocatedMegabytes))]
  }

  override var liveValue: String {
    VitalsManagerProvider.getInstance().memoryUsage.map { "\($0 / Self.megabyte) MB" } ?? "—"
  }

  override func start() {
    guard !isRunning else { return }
    baseline = baselineReader.memoryUsage
    peakOverBaseline = 0
    super.start()
  }

  override func apply(target: Double) {
    recordPeak()
    hold(megabytes: Int(target))
  }

  private func recordPeak() {
    if let baseline, let usage = baselineReader.memoryUsage {
      peakOverBaseline = max(peakOverBaseline, usage - baseline)
    }
  }

  override func release() {
    recordPeak()
    hold(megabytes: 0)
  }

  /// Mapped rather than allocated, so that memory goes back to the system at once.
  private func hold(megabytes: Int) {
    let blocks = blocks
    queue.async { [weak self] in
      while blocks.pointers.count < megabytes, Self.hasRoom,
            let pointer = mmap(nil, Self.megabyte, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0),
            pointer != MAP_FAILED {
        memset(pointer, 0x5A, Self.megabyte)
        blocks.pointers.append(pointer)
      }
      while blocks.pointers.count > megabytes, let pointer = blocks.pointers.popLast() {
        munmap(pointer, Self.megabyte)
      }
      let count = blocks.pointers.count
      DispatchQueue.main.async { self?.allocatedMegabytes = count }
    }
  }

  /// Leaves 200 MB of the app's own limit. The simulator has no limit and reports zero.
  private nonisolated static var hasRoom: Bool {
    let available = os_proc_available_memory()
    return available == 0 || available > 200 * megabyte
  }
}

struct CpuTestView: View {
  @ObservedObject private var test = CPULoadTest.shared

  var body: some View {
    LoadTestView(test: test, title: "CPU Test", color: .orange, bounds: 0 ... 100, step: 5,
                 caption: "Ramps from the minimum to the maximum share of all \(ProcessInfo.processInfo.activeProcessorCount) cores. Stops if the device gets hot.") {
      let cpu = VitalsManagerProvider.getInstance().cpu
      return [
        (FederatedSemanticConventions.Process.cpuUtilization.rawValue, cpu.map { String(format: "%.4f", $0.utilization) }),
        (FederatedSemanticConventions.Process.cpuUsedTime.rawValue, cpu.map { String(format: "%.4f s", $0.usedTime) }),
        (FederatedSemanticConventions.Process.cpuAvailableTime.rawValue, cpu.map { String(format: "%.4f s", $0.availableTime) })
      ]
    }
  }
}

struct MemoryTestView: View {
  @ObservedObject private var test = MemoryLoadTest.shared

  var body: some View {
    LoadTestView(test: test, title: "Memory Test", color: .blue, bounds: 0 ... MemoryLoadTest.limit, step: 10,
                 caption: "Ramps from the minimum to the maximum. Stops on a memory warning or in the background.",
                 illustration: {
                   VitalsManagerProvider.getInstance().memoryUsage.map {
                     AnyView(MemoryBaselineBar(usage: $0, baseline: test.baseline, peak: test.peakOverBaseline,
                                               maximumAdded: Int(test.maximum) * MemoryLoadTest.megabyte))
                   }
                 }) {
      let usage = VitalsManagerProvider.getInstance().memoryUsage
      return [
        (FederatedSemanticConventions.Process.memoryUsage.rawValue, usage.map { "\($0) bytes" }),
        ("Held by the test", "\(test.allocatedMegabytes) MB"),
        ("Peak over baseline", test.baseline.map { _ in MemoryBaselineBar.difference(test.peakOverBaseline) } ?? "—")
      ]
    }
  }
}

/// The app's memory use, split into what it used when the test started and what it uses over that.
struct MemoryBaselineBar: View {
  let usage: Int
  let baseline: Int?
  let peak: Int
  let maximumAdded: Int

  private var added: Int { baseline.map { usage - $0 } ?? 0 }

  /// Wide enough for the whole ramp, so the bar grows and its scale stays.
  private var scale: Double {
    Double(max((baseline ?? usage) + max(maximumAdded, peak), usage, 1))
  }

  static func megabytes(_ bytes: Int) -> String {
    String(format: "%.1f MB", Double(bytes) / Double(MemoryLoadTest.megabyte))
  }

  static func difference(_ bytes: Int) -> String {
    (bytes < 0 ? "−" : "+") + megabytes(abs(bytes))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline) {
        Text(baseline == nil ? megabytesNow : Self.difference(added))
          .font(.system(.title2, design: .monospaced, weight: .semibold))
          .foregroundColor(baseline == nil ? .secondary : .blue)
        Text(baseline == nil ? "now; start to set a baseline" : "over baseline")
          .font(.system(.caption, design: .monospaced))
          .foregroundColor(.secondary)
      }
      GeometryReader { geometry in
        let width = geometry.size.width
        let base = width * Double(min(baseline ?? usage, usage)) / scale
        let over = width * Double(max(added, 0)) / scale
        ZStack(alignment: .leading) {
          Rectangle().fill(Color.gray.opacity(0.15))
          HStack(spacing: 0) {
            Rectangle().fill(Color.gray.opacity(0.6)).frame(width: base)
            Rectangle().fill(Color.blue).frame(width: over)
          }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
      }
      .frame(height: 18)
      HStack(spacing: 12) {
        legend(.gray.opacity(0.6), baseline.map { "Baseline \(Self.megabytes($0))" } ?? "In use \(megabytesNow)")
        if baseline != nil {
          legend(.blue, "Added")
          Spacer()
          Text("Now \(megabytesNow)")
        }
      }
      .font(.system(.caption2, design: .monospaced))
      .foregroundColor(.secondary)
    }
    .padding(.vertical, 4)
    .accessibilityElement(children: .combine)
  }

  private var megabytesNow: String { Self.megabytes(usage) }

  private func legend(_ color: Color, _ text: String) -> some View {
    HStack(spacing: 4) {
      RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
      Text(text)
    }
  }
}

struct LoadTestView: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject var test: LoadTest
  let title: String
  let color: Color
  let bounds: ClosedRange<Double>
  let step: Double
  let caption: String
  var illustration: () -> AnyView? = { nil }
  let counts: () -> [(String, String?)]

  var body: some View {
    NavigationView {
      List {
        Section {
          slider("Min", value: Binding(get: { test.minimum }, set: {
            test.minimum = $0
            test.maximum = max(test.maximum, $0)
          }))
          slider("Max", value: Binding(get: { test.maximum }, set: {
            test.maximum = $0
            test.minimum = min(test.minimum, $0)
          }))
          Stepper(value: $test.duration, in: 10 ... 300, step: 10) {
            row("Duration", "\(test.duration)s")
          }
        } header: {
          Text("Load")
        } footer: {
          Text(caption)
        }
        .disabled(test.isRunning)

        Section("Live") {
          // Refreshes while no test runs, too.
          TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(spacing: 10) {
              illustration()
              ForEach(counts(), id: \.0) { count in
                row(count.0, count.1 ?? "unavailable")
              }
            }
          }
          row("Target", test.isRunning ? "\(Int(test.target)) \(test.unit)" : "—")
          row("Elapsed", "\(Int(test.elapsed))/\(test.duration)s")
          row("Logs emitted", "\(test.logCount)")
          ProgressView(value: test.progress).tint(color)
          if let outcome = test.lastOutcome {
            row("Last run", outcome)
          }
        }

        Section {
          Button(test.isRunning ? "Stop Test" : "Start \(title)") {
            if test.isRunning {
              test.stop()
            } else {
              test.start()
            }
          }
          .foregroundColor(test.isRunning ? .red : color)
          .frame(maxWidth: .infinity)
        } footer: {
          Text("The test goes on after you close this, with its progress in a toast.")
        }
      }
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .navigationBarLeading) {
          Button("Close") { dismiss() }
        }
      }
    }
  }

  private func slider(_ label: String, value: Binding<Double>) -> some View {
    VStack(spacing: 4) {
      row(label, "\(Int(value.wrappedValue)) \(test.unit)")
      Slider(value: value, in: bounds, step: step)
        .tint(color)
        .accessibilityLabel(label)
    }
  }

  private func row(_ label: String, _ value: String) -> some View {
    HStack {
      Text(label)
        .font(.system(.caption, design: .monospaced, weight: .medium))
      Spacer()
      Text(value)
        .font(.system(.caption, design: .monospaced))
        .foregroundColor(.secondary)
    }
  }
}
