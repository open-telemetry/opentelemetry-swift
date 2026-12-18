/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import InstrumentationSemanticConventions
import OpenTelemetryApi
@testable import OpenTelemetrySdk
@testable import Vitals
import XCTest

final class PeriodicVitalsTests: XCTestCase {
  private let utilizationKey = FederatedSemanticConventions.Process.cpuUtilization.rawValue
  private let usedKey = FederatedSemanticConventions.Process.cpuUsedTime.rawValue
  private let availableKey = FederatedSemanticConventions.Process.cpuAvailableTime.rawValue
  private let countKey = FederatedSemanticConventions.Process.cpuCount.rawValue
  private let memoryKey = FederatedSemanticConventions.Process.memoryUsage.rawValue
  private let basisKey = FederatedSemanticConventions.Process.memoryBasis.rawValue

  private var process: FakeProcessReader!
  private var scheduler: FakeScheduler!
  private var visibility: FakeVisibility!
  private var events: EmittedEvents!

  override func setUp() {
    super.setUp()
    process = FakeProcessReader(processors: 4)
    process.memory = 2_048
    scheduler = FakeScheduler(process)
    visibility = FakeVisibility()
    events = EmittedEvents()
  }

  private func makeManager(_ configuration: VitalsConfig = VitalsConfig(battery: false, periodicEvents: true)) -> VitalsManager {
    let manager = VitalsManager(process, scheduler: scheduler, visibility: visibility, events: events, configuration: configuration)
    scheduler.drain()
    return manager
  }

  private var memoryOnly: [String: AttributeValue] {
    [memoryKey: .int(2_048), basisKey: .string("phys_footprint")]
  }

  /// A window of `seconds` on four CPUs in which the process used `share` of one.
  private func window(seconds: Double, share: Double, memory: Int? = 2_048) -> [String: AttributeValue] {
    var attributes: [String: AttributeValue] = [
      utilizationKey: .double(seconds * share / (seconds * 4)),
      usedKey: .double(seconds * share),
      availableKey: .double(seconds * 4),
      countKey: .int(4)
    ]
    if let memory {
      attributes[memoryKey] = .int(memory)
      attributes[basisKey] = .string("phys_footprint")
    }
    return attributes
  }

  // MARK: - Opting in

  func testNoEventsByDefault() {
    let manager = makeManager(VitalsConfig(battery: false))
    scheduler.advance(120 * second, cpuShare: 1)

    XCTAssertFalse(visibility.isStarted)
    XCTAssertEqual(scheduler.pendingTimers, 0)
    XCTAssertTrue(events.all.isEmpty)
    withExtendedLifetime(manager) {}
  }

  func testNoEventsWithBothReadingsOff() {
    let manager = makeManager(VitalsConfig(cpu: false, memory: false, battery: false, periodicEvents: true))
    scheduler.advance(120 * second)

    XCTAssertFalse(visibility.isStarted)
    XCTAssertTrue(events.all.isEmpty)
    withExtendedLifetime(manager) {}
  }

  // MARK: - Cadence

  func testMemoryIsReadTwoSecondsAfterStartingInAVisibleApp() {
    let manager = makeManager()

    scheduler.advance(2 * second - 1)
    XCTAssertTrue(events.all.isEmpty)

    scheduler.advance(1)
    XCTAssertEqual(events.all, [memoryOnly])
    withExtendedLifetime(manager) {}
  }

  func testEachWindowCarriesItsCPUUseAndTheMemoryAtItsEnd() {
    let manager = makeManager()

    scheduler.advance(30 * second, cpuShare: 0.4)

    XCTAssertEqual(events.all, [memoryOnly, window(seconds: 30, share: 0.4)])
    XCTAssertEqual(events.all.last?[utilizationKey], .double(0.1))
    withExtendedLifetime(manager) {}
  }

  func testAnIdleWindowReportsZero() {
    let manager = makeManager()

    scheduler.advance(30 * second)

    XCTAssertEqual(events.all.last, window(seconds: 30, share: 0))
    withExtendedLifetime(manager) {}
  }

  func testWindowsFollowOneAnotherEveryInterval() {
    let manager = makeManager()

    scheduler.advance(90 * second, cpuShare: 1)

    XCTAssertEqual(events.all, [memoryOnly] + Array(repeating: window(seconds: 30, share: 1), count: 3))
    withExtendedLifetime(manager) {}
  }

  func testTheIntervalIsConfigurableWithASecondAtLeast() {
    let manager = makeManager(VitalsConfig(battery: false, periodicEvents: true, periodicEventInterval: 10))
    scheduler.advance(20 * second)
    XCTAssertEqual(events.all.count(where: { $0[countKey] != nil }), 2)

    let short = EmittedEvents()
    let other = VitalsManager(process, scheduler: scheduler, visibility: FakeVisibility(), events: short,
                              configuration: VitalsConfig(battery: false, periodicEvents: true, periodicEventInterval: 0.01))
    scheduler.advance(3 * second)
    XCTAssertEqual(short.all.filter { $0[countKey] != nil }, Array(repeating: window(seconds: 1, share: 0), count: 3))
    withExtendedLifetime((manager, other)) {}
  }

  func testAnUndefinedIntervalCountsAsASecond() {
    let manager = makeManager(VitalsConfig(battery: false, periodicEvents: true, periodicEventInterval: .nan))

    scheduler.advance(second)

    XCTAssertEqual(events.all, [window(seconds: 1, share: 0)])
    withExtendedLifetime(manager) {}
  }

  // MARK: - Visibility

  func testHidingDropsTheWindowAndThePendingMemoryReading() {
    let manager = makeManager()
    scheduler.advance(second, cpuShare: 1)

    visibility.set(false)
    scheduler.advance(60 * second, cpuShare: 1)

    XCTAssertTrue(events.all.isEmpty)
    XCTAssertEqual(scheduler.pendingTimers, 0)
    withExtendedLifetime(manager) {}
  }

  func testBecomingVisibleStartsAFreshWindowAndReadsMemoryTwoSecondsLater() {
    let manager = makeManager()
    scheduler.advance(10 * second, cpuShare: 1)
    visibility.set(false)
    scheduler.advance(100 * second, cpuShare: 1)

    visibility.set(true)
    scheduler.advance(2 * second, cpuShare: 0.4)
    XCTAssertEqual(events.all, [memoryOnly, memoryOnly])

    scheduler.advance(28 * second, cpuShare: 0.4)
    XCTAssertEqual(events.all.last, window(seconds: 30, share: 0.4))
    withExtendedLifetime(manager) {}
  }

  func testAppStartingHiddenEmitsNothingUntilItIsVisible() {
    visibility = FakeVisibility(false)
    let manager = makeManager()
    scheduler.advance(60 * second)
    XCTAssertTrue(events.all.isEmpty)

    visibility.set(true)
    scheduler.advance(30 * second)
    XCTAssertEqual(events.all, [memoryOnly, window(seconds: 30, share: 0)])
    withExtendedLifetime(manager) {}
  }

  func testUnknownVisibilityEmitsNothing() {
    visibility = FakeVisibility(nil)
    let manager = makeManager()

    scheduler.advance(120 * second)

    XCTAssertTrue(events.all.isEmpty)
    XCTAssertEqual(scheduler.pendingTimers, 0)
    withExtendedLifetime(manager) {}
  }

  func testBecomingVisibleAgainWhileVisibleLeavesTheWindowAlone() {
    let manager = makeManager()
    scheduler.advance(10 * second, cpuShare: 1)

    visibility.set(true)
    scheduler.advance(20 * second, cpuShare: 1)

    XCTAssertEqual(events.all, [memoryOnly, window(seconds: 30, share: 1)])
    withExtendedLifetime(manager) {}
  }

  func testAWindowDueAsTheAppIsHiddenIsNeitherReadNorEmitted() {
    let manager = makeManager()
    scheduler.advance(30 * second - 1)
    let before = events.all.count
    let reads = (process.cpuReads, process.memoryReads)

    // The app is hidden on the main thread just as the window ends on the queue, before the
    // queue has heard of it.
    process.advance(1)
    visibility.set(false)
    scheduler.fireDueTimers()
    scheduler.drain()

    XCTAssertEqual(events.all.count, before)
    XCTAssertEqual(process.cpuReads, reads.0)
    XCTAssertEqual(process.memoryReads, reads.1)
    withExtendedLifetime(manager) {}
  }

  func testAMemoryReadingDueAsTheAppIsHiddenIsNeitherReadNorEmitted() {
    let manager = makeManager()
    let reads = process.memoryReads
    process.advance(2 * second)
    visibility.set(false)
    scheduler.fireDueTimers()
    scheduler.drain()

    XCTAssertTrue(events.all.isEmpty)
    XCTAssertEqual(process.memoryReads, reads)
    withExtendedLifetime(manager) {}
  }

  func testAWindowTheAppIsHiddenDuringIsDropped() throws {
    let manager = makeManager()
    scheduler.advance(29 * second)
    let before = events.all.count
    let visibility = try XCTUnwrap(visibility)
    process.onMemoryRead = { MainActor.assumeIsolated { visibility.set(false) } }

    scheduler.advance(second)

    XCTAssertEqual(process.memoryReads, 2)
    XCTAssertEqual(events.all.count, before)
    withExtendedLifetime(manager) {}
  }

  func testTimeSpentEmittingCountsTowardsTheNextWindow() throws {
    let manager = makeManager()
    scheduler.advance(29 * second)
    let process = try XCTUnwrap(process)
    events.onEmit = { process.advance(second, cpuTime: second) }

    scheduler.advance(31 * second)

    XCTAssertEqual(events.all.suffix(2), [window(seconds: 30, share: 0), window(seconds: 30, share: 1.0 / 30)])
    withExtendedLifetime(manager) {}
  }

  // MARK: - Late windows

  func testAWindowOverTwiceTheIntervalCarriesMemoryOnlyAndTheNextStartsFresh() {
    let manager = makeManager()
    scheduler.advance(2 * second)

    // The timer is held up, as while the process is suspended without being hidden.
    process.advance(59 * second, cpuTime: 10 * second)
    scheduler.fireDueTimers()
    XCTAssertEqual(events.all, [memoryOnly, memoryOnly])

    scheduler.advance(30 * second, cpuShare: 0.5)
    XCTAssertEqual(events.all.last, window(seconds: 30, share: 0.5))
    withExtendedLifetime(manager) {}
  }

  func testAWindowOfExactlyTwiceTheIntervalIsMeasured() {
    let manager = makeManager()
    scheduler.advance(2 * second)

    process.advance(58 * second, cpuTime: 6 * second)
    scheduler.fireDueTimers()

    XCTAssertEqual(events.all.last, window(seconds: 60, share: 0.1))
    withExtendedLifetime(manager) {}
  }

  // MARK: - Missing readings

  func testMissingCPUTimeLeavesTheCPUAttributesOffAndKeepsTheCadence() {
    process.cpu = nil
    let manager = makeManager()
    scheduler.advance(60 * second)
    XCTAssertEqual(events.all, [memoryOnly, memoryOnly, memoryOnly])

    process.cpu = 0
    scheduler.advance(60 * second)
    XCTAssertEqual(events.all.suffix(2), [memoryOnly, window(seconds: 30, share: 0)])
    withExtendedLifetime(manager) {}
  }

  func testMissingMemoryIsLeftOff() {
    process.memory = nil
    let manager = makeManager()

    scheduler.advance(30 * second)

    XCTAssertEqual(events.all, [window(seconds: 30, share: 0, memory: nil)])
    withExtendedLifetime(manager) {}
  }

  func testCPUTimeGoingBackwardsLeavesTheCPUAttributesOff() {
    process.cpu = 10 * second
    let manager = makeManager()
    scheduler.advance(10 * second)
    process.cpu = 0

    scheduler.advance(20 * second)

    XCTAssertEqual(events.all, [memoryOnly, memoryOnly])
    withExtendedLifetime(manager) {}
  }

  func testCPUOffSendsMemoryOnlyOnTheSameCadence() {
    let manager = makeManager(VitalsConfig(cpu: false, battery: false, periodicEvents: true))

    scheduler.advance(60 * second, cpuShare: 1)

    XCTAssertEqual(events.all, [memoryOnly, memoryOnly, memoryOnly])
    XCTAssertEqual(process.cpuReads, 0)
    withExtendedLifetime(manager) {}
  }

  func testASlowMemoryReadingDoesNotDelayTheNextWindowWithCPUOff() throws {
    let manager = makeManager(VitalsConfig(cpu: false, battery: false, periodicEvents: true))
    let process = try XCTUnwrap(process)
    process.onMemoryRead = { process.advance(second) }

    scheduler.advance(60 * second)

    XCTAssertEqual(events.all, [memoryOnly, memoryOnly, memoryOnly])
    withExtendedLifetime(manager) {}
  }

  func testMemoryOffSendsCPUOnlyAndNoEventAfterBecomingVisible() {
    let manager = makeManager(VitalsConfig(memory: false, battery: false, periodicEvents: true))

    scheduler.advance(30 * second, cpuShare: 1)

    XCTAssertEqual(events.all, [window(seconds: 30, share: 1, memory: nil)])
    XCTAssertEqual(process.memoryReads, 0)
    withExtendedLifetime(manager) {}
  }

  // MARK: - Independence from stamping

  func testStampingDoesNotShortenTheWindow() {
    let manager = makeManager()
    for _ in 0 ..< 30 {
      scheduler.advance(second, cpuShare: 1)
      _ = manager.attributes()
    }

    XCTAssertEqual(events.all.last, window(seconds: 30, share: 1))
    withExtendedLifetime(manager) {}
  }

  // MARK: - Teardown

  func testReleasingTheManagerStopsTheEvents() {
    var manager: VitalsManager? = makeManager()
    scheduler.advance(10 * second)
    XCTAssertNotNil(manager)

    manager = nil
    scheduler.advance(60 * second)

    XCTAssertEqual(visibility.stops, 1)
    XCTAssertEqual(scheduler.pendingTimers, 0)
    XCTAssertEqual(events.all, [memoryOnly])
  }

  func testAReadingInFlightWhenTheManagerIsReleasedIsNotEmitted() {
    final class Holder: @unchecked Sendable {
      var manager: VitalsManager?
    }
    let holder = Holder()
    holder.manager = makeManager()
    process.onMemoryRead = { holder.manager = nil }

    scheduler.advance(2 * second)

    XCTAssertNil(holder.manager)
    XCTAssertEqual(visibility.stops, 1)
    XCTAssertTrue(events.all.isEmpty)
  }

  // MARK: - Emission

  func testEventsAreEmittedThroughTheRegisteredLoggerProvider() throws {
    let exporter = InMemoryLogRecordExporter()
    OpenTelemetry.registerLoggerProvider(loggerProvider: LoggerProviderBuilder()
      .with(processors: [VitalsLogRecordProcessor(nextProcessor: SimpleLogRecordProcessor(logRecordExporter: exporter),
                                                  vitalsManager: VitalsManager(process, battery: FakeBattery()))])
      .build())
    defer { OpenTelemetry.registerLoggerProvider(loggerProvider: DefaultLoggerProvider.instance) }
    let time = Date(timeIntervalSince1970: 1_000)

    VitalsManager.emitEvent(window(seconds: 30, share: 1), at: time)

    let record = try XCTUnwrap(exporter.getFinishedLogRecords().first)
    XCTAssertEqual(record.eventName, "app.vitals")
    XCTAssertEqual(record.instrumentationScopeInfo.name, "io.opentelemetry.vitals")
    XCTAssertEqual(record.timestamp, time)
    XCTAssertEqual(record.severity, .info)
    // The battery is stamped; CPU and memory are the event's own, and the thread is the SDK's queue, so none.
    XCTAssertEqual(record.attributes.filter { $0.key != "hw.battery.charge" },
                   window(seconds: 30, share: 1))
    XCTAssertEqual(record.attributes["hw.battery.charge"], .double(0.5))
    XCTAssertNil(record.attributes["thread.id"])
    XCTAssertNil(record.attributes["thread.is_main"])
  }

  func testTheEventNameAndCountKey() {
    XCTAssertEqual(PeriodicVitals.eventName, "app.vitals")
    XCTAssertEqual(countKey, "process.cpu.count")
    XCTAssertEqual(basisKey, "process.memory.basis")
  }

  func testTheQueueSchedulerKeepsDelaysPastWhatThirtyTwoBitsHold() {
    let now = DispatchTime(uptimeNanoseconds: 1_000)
    // 30 seconds is over `Int32.max` nanoseconds, so a 32-bit `Int` would cut it short.
    let deadline = QueueScheduler.deadline(after: 30_000_000_000, from: now)
    XCTAssertEqual(deadline.uptimeNanoseconds, 30_000_001_000)
    XCTAssertEqual(QueueScheduler.deadline(after: .max, from: now), .distantFuture)
  }
}
