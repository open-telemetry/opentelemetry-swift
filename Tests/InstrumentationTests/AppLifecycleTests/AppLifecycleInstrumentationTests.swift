/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

@testable import AppLifecycleInstrumentation
import OpenTelemetryApi
@testable import OpenTelemetrySdk
import XCTest
#if os(iOS) && !targetEnvironment(macCatalyst)
  import UIKit
#endif

final class AppLifecycleInstrumentationTests: XCTestCase {
  private typealias State = AppLifecycleInstrumentation.State

  private let center = NotificationCenter()
  private let names: [(Notification.Name, State)] = State.allCases.map {
    (Notification.Name("test.lifecycle.\($0.rawValue)"), $0)
  }

  private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _states: [State] = []
    var states: [State] { lock.withLock { _states } }
    func append(_ state: State) { lock.withLock { _states.append(state) } }
  }

  private func makeInstrumentation(initial: State?, recorder: Recorder) -> AppLifecycleInstrumentation {
    let names = self.names
    return AppLifecycleInstrumentation(
      notificationCenter: center,
      notifications: { names },
      readState: { initial },
      emit: { state, _ in recorder.append(state) }
    )
  }

  private func post(_ state: State) {
    center.post(name: Notification.Name("test.lifecycle.\(state.rawValue)"), object: nil)
  }

  @MainActor
  func testItEmitsTheStartingStateThenEachChange() {
    let recorder = Recorder()
    let instrumentation = makeInstrumentation(initial: .background, recorder: recorder)
    instrumentation.start()

    post(.foreground)
    post(.active)
    post(.inactive)
    post(.background)
    post(.foreground)
    post(.active)

    XCTAssertEqual(recorder.states, [.background, .foreground, .active, .inactive, .background, .foreground, .active])
    instrumentation.stop()
  }

  @MainActor
  func testARepeatedStateSendsNothing() {
    let recorder = Recorder()
    let instrumentation = makeInstrumentation(initial: .active, recorder: recorder)
    instrumentation.start()

    post(.active)
    post(.inactive)
    post(.inactive)

    XCTAssertEqual(recorder.states, [.active, .inactive])
    instrumentation.stop()
  }

  private final class TimeRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _times: [Date] = []
    var times: [Date] { lock.withLock { _times } }
    func append(_ time: Date) { lock.withLock { _times.append(time) } }
  }

  /// Locking posts `inactive`, `active` and `inactive` in the same millisecond on the simulator.
  @MainActor
  func testChangesInTheSameMillisecondAreOneMillisecondApart() {
    let times = TimeRecorder()
    let names = self.names
    let clock = Date(timeIntervalSince1970: 1_000)
    let instrumentation = AppLifecycleInstrumentation(
      notificationCenter: center,
      notifications: { names },
      readState: { .active },
      emit: { _, time in times.append(time) },
      now: { clock }
    )
    instrumentation.start()

    post(.inactive)
    post(.active)
    post(.inactive)

    let offsets = times.times.map { ($0.timeIntervalSince(clock) * 1000).rounded() }
    XCTAssertEqual(offsets, [0, 1, 2, 3])
    instrumentation.stop()
  }

  private final class StateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _state: State?
    var state: State? {
      get { lock.withLock { _state } }
      set { lock.withLock { _state = newValue } }
    }
  }

  /// A SwiftUI app can start the instrumentation before `UIApplication.shared` exists. It reads
  /// `.background` once launched, before its scene comes to the foreground.
  @MainActor
  func testTheStartingStateIsReadAtLaunchWhenTheAppDoesNotExistYet() {
    let recorder = Recorder()
    let box = StateBox()
    let names = self.names
    let launch = Notification.Name("test.lifecycle.launch")
    let instrumentation = AppLifecycleInstrumentation(
      notificationCenter: center,
      notifications: { names },
      launchNotification: { launch },
      readState: { box.state },
      emit: { state, _ in recorder.append(state) }
    )
    instrumentation.start()
    XCTAssertEqual(recorder.states, [])

    box.state = .background
    center.post(name: launch, object: nil)
    post(.foreground)
    post(.active)
    center.post(name: launch, object: nil)

    XCTAssertEqual(recorder.states, [.background, .foreground, .active])
    instrumentation.stop()
  }

  /// In an app extension nothing is observed.
  @MainActor
  func testNothingIsEmittedWithoutNotifications() {
    let recorder = Recorder()
    let instrumentation = AppLifecycleInstrumentation(
      notificationCenter: center,
      notifications: { [] },
      readState: { .active },
      emit: { state, _ in recorder.append(state) }
    )
    instrumentation.start()

    post(.inactive)

    XCTAssertEqual(recorder.states, [])
    instrumentation.stop()
  }

  @MainActor
  func testNothingIsEmittedAfterStop() {
    let recorder = Recorder()
    let instrumentation = makeInstrumentation(initial: .active, recorder: recorder)
    instrumentation.start()
    instrumentation.stop()

    post(.inactive)

    XCTAssertEqual(recorder.states, [.active])
  }

  private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    var count: Int { lock.withLock { _count } }
    func increment() { lock.withLock { _count += 1 } }
  }

  @MainActor
  func testStartingAgainDoesNothing() {
    let recorder = Recorder()
    let reads = Counter()
    let names = self.names
    let instrumentation = AppLifecycleInstrumentation(
      notificationCenter: center,
      notifications: { names },
      readState: {
        reads.increment()
        return .active
      },
      emit: { state, _ in recorder.append(state) }
    )

    instrumentation.start()
    instrumentation.start()
    post(.inactive)

    XCTAssertEqual(reads.count, 1)
    XCTAssertEqual(recorder.states, [.active, .inactive])
    instrumentation.stop()
  }

  func testStopWaitsForAnEventBeingEmitted() {
    let recorder = Recorder()
    let emitting = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let instrumentation = AppLifecycleInstrumentation(
      notificationCenter: center,
      notifications: { [] },
      readState: { nil },
      emit: { state, _ in
        emitting.signal()
        release.wait()
        recorder.append(state)
      }
    )
    DispatchQueue.global().async { instrumentation.record(.background, at: Date()) }
    XCTAssertEqual(emitting.wait(timeout: .now() + 2), .success)

    let stopped = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      instrumentation.stop()
      stopped.signal()
    }
    XCTAssertEqual(stopped.wait(timeout: .now() + 0.2), .timedOut, "stop() returned during an emission")
    release.signal()
    XCTAssertEqual(stopped.wait(timeout: .now() + 2), .success)

    instrumentation.record(.foreground, at: Date())
    XCTAssertEqual(recorder.states, [.background])
  }

  func testStartingOffTheMainThreadObservesOnIt() {
    let recorder = Recorder()
    let instrumentation = makeInstrumentation(initial: .background, recorder: recorder)
    let started = expectation(description: "started")
    DispatchQueue.global().async {
      instrumentation.start()
      // Queued after the observation `start()` hands to the main queue, so it runs once that has.
      DispatchQueue.main.async { started.fulfill() }
    }
    wait(for: [started], timeout: 2)

    post(.foreground)

    XCTAssertEqual(recorder.states, [.background, .foreground])
    instrumentation.stop()
  }

  func testTheEventCarriesTheOpenTelemetryNameAndAttribute() {
    let savedProvider = OpenTelemetry.instance.loggerProvider
    defer { OpenTelemetry.registerLoggerProvider(loggerProvider: savedProvider) }
    let exporter = InMemoryLogRecordExporter()
    let provider = LoggerProviderBuilder()
      .with(processors: [SimpleLogRecordProcessor(logRecordExporter: exporter)])
      .build()
    OpenTelemetry.registerLoggerProvider(loggerProvider: provider)

    AppLifecycleInstrumentation.emitEvent(.background, at: Date(timeIntervalSince1970: 10))

    let record = exporter.getFinishedLogRecords().last
    XCTAssertEqual(record?.eventName, "device.app.lifecycle")
    XCTAssertEqual(record?.attributes["ios.app.state"], .string("background"))
    XCTAssertEqual(record?.attributes.count, 1)
    XCTAssertEqual(record?.instrumentationScopeInfo.name, "io.opentelemetry.app_lifecycle")
    XCTAssertEqual(record?.timestamp, Date(timeIntervalSince1970: 10))
    XCTAssertNil(record?.body)
  }

  /// With no starting state, as for an app without scenes at launch, the next change is the first event.
  @MainActor
  func testAnAppWithNoStartingStateStartsWithTheNextChange() {
    let recorder = Recorder()
    let names = self.names
    let launch = Notification.Name("test.lifecycle.launch")
    let instrumentation = AppLifecycleInstrumentation(
      notificationCenter: center,
      notifications: { names },
      launchNotification: { launch },
      readState: { nil },
      emit: { state, _ in recorder.append(state) }
    )
    instrumentation.start()
    center.post(name: launch, object: nil)
    post(.active)

    XCTAssertEqual(recorder.states, [.active])
    instrumentation.stop()
  }

  @MainActor
  func testStartingAfterStopDoesNothing() {
    let recorder = Recorder()
    let reads = Counter()
    let names = self.names
    let instrumentation = AppLifecycleInstrumentation(
      notificationCenter: center,
      notifications: { names },
      readState: {
        reads.increment()
        return .active
      },
      emit: { state, _ in recorder.append(state) }
    )

    instrumentation.start()
    instrumentation.stop()
    instrumentation.start()
    post(.inactive)

    XCTAssertEqual(reads.count, 1)
    XCTAssertEqual(recorder.states, [.active])
  }

  #if os(iOS) && !targetEnvironment(macCatalyst)
    /// An app without scenes reads `.inactive` at launch, until it first becomes active. That isn't the
    /// `inactive` that `willResignActive` means, so it gives no starting state.
    func testOnlyActiveAndBackgroundAreStartingStates() {
      XCTAssertEqual(AppLifecycleInstrumentation.startingState(for: .active), .active)
      XCTAssertEqual(AppLifecycleInstrumentation.startingState(for: .background), .background)
      XCTAssertNil(AppLifecycleInstrumentation.startingState(for: .inactive))
    }
  #endif
}
