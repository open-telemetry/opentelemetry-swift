/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

@testable import Vitals
import XCTest

final class VitalsManagerTests: XCTestCase {
  // MARK: - CPU

  func testCPUUtilizationIsTheShareOfAllProcessorsOverTheWindow() {
    let process = FakeProcessReader(processors: 4)
    let manager = VitalsManager(process)

    process.advance(second, cpuTime: second)
    XCTAssertEqual(manager.cpuUtilization, 0.25)

    process.advance(2 * second, cpuTime: 8 * second)
    XCTAssertEqual(manager.cpuUtilization, 1)
  }

  func testCPUUtilizationIsZeroWhenTheProcessIsIdle() {
    let process = FakeProcessReader()
    let manager = VitalsManager(process)

    process.advance(second)

    XCTAssertEqual(manager.cpuUtilization, 0)
  }

  func testCPUUtilizationIsUnavailableUntilASecondHasPassed() {
    let process = FakeProcessReader(processors: 1)
    let manager = VitalsManager(process)

    process.advance(second / 2, cpuTime: second / 2)
    XCTAssertNil(manager.cpuUtilization)

    process.advance(second, cpuTime: second / 4)
    XCTAssertEqual(manager.cpuUtilization, 0.5)
  }

  func testCPUUtilizationIsUnavailableAfterAMinuteUnreadThenMeasuresAFreshWindow() {
    let process = FakeProcessReader(processors: 1)
    let manager = VitalsManager(process)
    process.advance(second, cpuTime: second)
    XCTAssertEqual(manager.cpuUtilization, 1)

    process.advance(60 * second + 1)
    XCTAssertNil(manager.cpuUtilization)

    process.advance(second, cpuTime: second / 2)
    XCTAssertEqual(manager.cpuUtilization, 0.5)
  }

  func testCPUUtilizationIsReportedForAWindowOfExactlyAMinute() {
    let process = FakeProcessReader(processors: 1)
    let manager = VitalsManager(process)

    process.advance(60 * second, cpuTime: 30 * second)

    XCTAssertEqual(manager.cpuUtilization, 0.5)
  }

  func testCPUUtilizationIsUnavailableWhenCPUTimeCannotBeReadAndRecovers() {
    let process = FakeProcessReader(processors: 1)
    let manager = VitalsManager(process)
    process.advance(second, cpuTime: second)
    XCTAssertEqual(manager.cpuUtilization, 1)

    process.cpu = nil
    process.advance(second)
    XCTAssertNil(manager.cpuUtilization)

    process.cpu = 0
    process.advance(second)
    XCTAssertNil(manager.cpuUtilization)

    process.advance(second, cpuTime: second / 2)
    XCTAssertEqual(manager.cpuUtilization, 0.5)
  }

  func testCPUTimeGoingBackwardsIsUnavailableRatherThanATrap() {
    let process = FakeProcessReader()
    process.cpu = 10 * second
    let manager = VitalsManager(process)

    process.cpu = second
    process.advance(second)

    XCTAssertNil(manager.cpuUtilization)
  }

  func testACPUReadingCarriesItsNumeratorAndDenominator() {
    let process = FakeProcessReader(processors: 4)
    let manager = VitalsManager(process)
    process.advance(2 * second, cpuTime: 3 * second)

    XCTAssertEqual(manager.cpu, CPUReading(usedTime: 3, availableTime: 8))
    XCTAssertEqual(manager.cpu?.utilization, 0.375)
  }

  // MARK: - Expiration

  func testEachReadingExpiresOnItsOwn() {
    let process = FakeProcessReader(processors: 1)
    let manager = VitalsManager(process, configuration: VitalsConfig(cpuExpiration: 2, memoryExpiration: 5))
    process.advance(second, cpuTime: second)
    XCTAssertEqual(manager.cpuUtilization, 1)
    XCTAssertEqual(process.memoryReads, 1)

    process.memory = 2
    process.advance(2 * second - 1)
    XCTAssertEqual(manager.cpuUtilization, 1)
    process.advance(1)
    XCTAssertEqual(manager.cpuUtilization, 0)
    XCTAssertEqual(manager.memoryUsage, 1)

    process.advance(3 * second - 1)
    XCTAssertEqual(manager.memoryUsage, 1)
    process.advance(1)
    XCTAssertEqual(manager.memoryUsage, 2)
    XCTAssertEqual(process.memoryReads, 2)
  }

  @MainActor
  func testABatteryReadingIsReusedUntilItExpires() {
    let process = FakeProcessReader()
    let battery = FakeBattery(level: 0.5)
    let manager = VitalsManager(process, battery: battery, configuration: VitalsConfig(batteryExpiration: 300))
    XCTAssertEqual(manager.batteryCharge, 0.5)

    battery.level = 0.25
    process.advance(300 * second - 1)
    XCTAssertEqual(manager.batteryCharge, 0.5)
    XCTAssertEqual(battery.levelReads, 1)
    process.advance(1)
    XCTAssertEqual(manager.batteryCharge, 0.25)
  }

  func testALongCPUExpirationDelaysNeitherTheFirstReadingNorLaterOnes() {
    let process = FakeProcessReader(processors: 1)
    let manager = VitalsManager(process, configuration: VitalsConfig(cpuExpiration: 120))
    process.advance(second, cpuTime: second)
    XCTAssertEqual(manager.cpuUtilization, 1)

    process.advance(120 * second, cpuTime: 60 * second)
    XCTAssertEqual(manager.cpuUtilization, 0.5)

    process.advance(240 * second + 1)
    XCTAssertNil(manager.cpuUtilization)
    process.advance(second, cpuTime: second)
    XCTAssertEqual(manager.cpuUtilization, 1)
  }

  func testAnExpirationOfZeroReadsEveryTimeButKeepsAMeasurableCPUWindow() {
    let process = FakeProcessReader(processors: 1)
    let manager = VitalsManager(process, configuration: VitalsConfig(cpuExpiration: 0, memoryExpiration: 0))
    process.advance(second / 10 - 1, cpuTime: second / 10 - 1)
    XCTAssertNil(manager.cpuUtilization)
    process.advance(1, cpuTime: 1)
    XCTAssertEqual(manager.cpuUtilization, 1)
    XCTAssertEqual(process.memoryReads, 2)
    _ = manager.memoryUsage
    XCTAssertEqual(process.memoryReads, 3)
  }

  func testOddExpirationsAreAccepted() {
    for expiration in [-1, .nan, -.infinity] as [TimeInterval] {
      let process = FakeProcessReader()
      let manager = VitalsManager(process, configuration: VitalsConfig(memoryExpiration: expiration))
      _ = manager.memoryUsage
      _ = manager.memoryUsage
      XCTAssertEqual(process.memoryReads, 2, "\(expiration)")
    }
    for expiration in [.infinity, .greatestFiniteMagnitude] as [TimeInterval] {
      let process = FakeProcessReader(processors: 1)
      let manager = VitalsManager(process, battery: FakeBattery(),
                                  configuration: VitalsConfig(cpuExpiration: expiration, memoryExpiration: expiration,
                                                              batteryExpiration: expiration))
      process.advance(second, cpuTime: second)
      _ = manager.readings()
      process.memory = 2
      process.advance(1_000_000 * second)

      XCTAssertEqual(manager.readings(),
                     VitalsManager.Readings(cpu: CPUReading(usedTime: 1, availableTime: 1), memoryUsage: 1, batteryCharge: 0.5))
    }
  }

  // MARK: - Memory

  func testMemoryUsageIsTheFootprintInBytes() {
    let process = FakeProcessReader()
    process.memory = 123_456_789

    XCTAssertEqual(VitalsManager(process).memoryUsage, 123_456_789)
  }

  func testMemoryUsageIsUnavailableWhenItCannotBeRead() {
    let process = FakeProcessReader()
    let manager = VitalsManager(process)
    XCTAssertEqual(manager.memoryUsage, 1)

    process.memory = nil
    process.advance(second)

    XCTAssertNil(manager.memoryUsage)
  }

  func testAFootprintTooBigForAnIntIsClamped() {
    let process = FakeProcessReader()
    process.memory = .max

    XCTAssertEqual(VitalsManager(process).memoryUsage, .max)
  }

  // MARK: - Caching

  func testReadingsAreTakenOnceASecond() {
    let process = FakeProcessReader()
    let manager = VitalsManager(process)
    XCTAssertEqual(manager.memoryUsage, 1)

    process.memory = 2
    process.advance(second - 1)
    XCTAssertEqual(manager.memoryUsage, 1)
    XCTAssertEqual(process.memoryReads, 1)

    process.advance(1)
    XCTAssertEqual(manager.memoryUsage, 2)
    XCTAssertEqual(process.memoryReads, 2)
  }

  func testConcurrentReadersShareOneReading() {
    let process = FakeProcessReader()
    let manager = VitalsManager(process)
    let values = Collected<Int?>()

    DispatchQueue.concurrentPerform(iterations: 200) { _ in
      values.append(manager.memoryUsage)
    }

    XCTAssertEqual(values.all, Array(repeating: 1, count: 200))
    XCTAssertEqual(process.memoryReads, 1)
  }

  // MARK: - Battery

  @MainActor
  func testBatteryChargeIsReadAtOnceOnTheMainThread() {
    XCTAssertEqual(VitalsManager(FakeProcessReader(), battery: FakeBattery(level: 0.85)).batteryCharge, 0.85)
  }

  @MainActor
  func testBatteryChargeIsReadAtOnceOnTheMainThreadInsideAnotherQueue() {
    let manager = VitalsManager(FakeProcessReader(), battery: FakeBattery(level: 0.85))

    XCTAssertEqual(DispatchQueue(label: "test").sync { manager.batteryCharge }, 0.85)
  }

  func testAFullAndAnEmptyBatteryAreReadings() {
    XCTAssertEqual(VitalsManager(FakeProcessReader(), battery: FakeBattery(level: 1)).batteryCharge, 1)
    XCTAssertEqual(VitalsManager(FakeProcessReader(), battery: FakeBattery(level: 0)).batteryCharge, 0)
  }

  func testAnUnknownLevelIsUnavailable() {
    XCTAssertNil(VitalsManager(FakeProcessReader(), battery: FakeBattery(level: -1)).batteryCharge)
  }

  func testADeviceWithoutABatteryIsUnavailable() {
    XCTAssertNil(VitalsManager(FakeProcessReader()).batteryCharge)
  }

  /// The main thread is blocked here, so a reading that waited for it would never return.
  @MainActor
  func testABackgroundThreadNeverWaitsForTheMainThread() {
    let process = FakeProcessReader()
    let manager = VitalsManager(process, battery: FakeBattery(level: 0.4))
    let values = Collected<Double?>()
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      values.append(manager.batteryCharge)
      done.signal()
    }
    XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
    XCTAssertEqual(values.all, [nil])

    drainMainQueue()
    XCTAssertEqual(manager.batteryCharge, 0.4)
  }

  @MainActor
  func testABatteryReadingOlderThanAMinuteIsUnavailable() {
    let process = FakeProcessReader()
    let battery = FakeBattery(level: 0.4)
    let manager = VitalsManager(process, battery: battery)
    XCTAssertEqual(manager.batteryCharge, 0.4)
    process.advance(60 * second + 1)

    let values = Collected<Double?>()
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      values.append(manager.batteryCharge)
      done.signal()
    }
    XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
    XCTAssertEqual(values.all, [nil])
  }

  /// The main thread is blocked here, so every background reader finds the first refresh pending.
  @MainActor
  func testBackgroundReadersShareOnePendingBatteryRefresh() {
    let battery = FakeBattery(level: 0.4)
    let manager = VitalsManager(FakeProcessReader(), battery: battery, configuration: VitalsConfig(batteryExpiration: 0))
    let readFromBackground = {
      let done = DispatchSemaphore(value: 0)
      DispatchQueue.global().async {
        DispatchQueue.concurrentPerform(iterations: 100) { _ in _ = manager.batteryCharge }
        done.signal()
      }
      XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
      self.drainMainQueue()
    }

    readFromBackground()
    XCTAssertEqual(battery.levelReads, 1)

    readFromBackground()
    XCTAssertEqual(battery.levelReads, 2)
    XCTAssertEqual(manager.batteryCharge, 0.4)
    XCTAssertEqual(battery.levelReads, 3)
  }

  @MainActor
  func testTheChargeIsRoundedToThousandths() {
    let battery = FakeBattery(level: 0.8500001)

    XCTAssertEqual(VitalsManager(FakeProcessReader(), battery: battery).batteryCharge, 0.85)
  }

  @MainActor
  func testABatteryInAnUnknownStateIsUnavailable() {
    let battery = FakeBattery(level: 0.5)
    battery.isBatteryStateKnown = false

    XCTAssertNil(VitalsManager(FakeProcessReader(), battery: battery).batteryCharge)
  }

  // MARK: - Battery monitoring

  @MainActor
  func testMonitoringIsTurnedOnOnceWhenItIsOff() {
    let process = FakeProcessReader()
    let battery = FakeBattery(level: 0.4, monitoring: false)
    let manager = VitalsManager(process, battery: battery)

    XCTAssertEqual(manager.batteryCharge, 0.4)
    process.advance(second)
    XCTAssertEqual(manager.batteryCharge, 0.4)

    XCTAssertEqual(battery.monitoringWrites, [true])
  }

  @MainActor
  func testMonitoringTheAppTurnedOnIsLeftAlone() {
    let battery = FakeBattery(monitoring: true)

    XCTAssertEqual(VitalsManager(FakeProcessReader(), battery: battery).batteryCharge, 0.5)
    XCTAssertEqual(battery.monitoringWrites, [])
  }

  @MainActor
  func testMonitoringTheAppTurnsOffStaysOff() {
    let process = FakeProcessReader()
    let battery = FakeBattery(monitoring: false)
    let manager = VitalsManager(process, battery: battery)
    XCTAssertEqual(manager.batteryCharge, 0.5)

    battery.appSetsMonitoring(false)
    process.advance(second)

    XCTAssertNil(manager.batteryCharge)
    XCTAssertEqual(battery.monitoringWrites, [true])
  }

  @MainActor
  func testMonitoringIsNeverTurnedOnWhenTheConfigurationSaysNotTo() {
    let process = FakeProcessReader()
    let battery = FakeBattery(monitoring: false)
    let manager = VitalsManager(process, battery: battery, configuration: VitalsConfig(enablesBatteryMonitoring: false))
    XCTAssertNil(manager.batteryCharge)

    battery.appSetsMonitoring(true)
    process.advance(second)

    XCTAssertEqual(manager.batteryCharge, 0.5)
    XCTAssertEqual(battery.monitoringWrites, [])
  }

  @MainActor
  func testAnObserverOfTheMonitoringChangeCanReadTheVitals() {
    let process = FakeProcessReader()
    let battery = FakeBattery(monitoring: false)
    let manager = VitalsManager(process, battery: battery)
    var observed: [Int?] = []
    battery.onMonitoringChange = { observed.append(manager.memoryUsage) }

    XCTAssertEqual(manager.memoryUsage, 1)
    XCTAssertEqual(observed, [1])
  }

  // MARK: - Opting out

  @MainActor
  func testAReadingThatIsOptedOutOfIsNeverTaken() {
    let process = FakeProcessReader()
    let battery = FakeBattery(monitoring: false)
    let manager = VitalsManager(process, battery: battery,
                                configuration: VitalsConfig(cpu: false, memory: false, battery: false))
    process.advance(second, cpuTime: second)

    XCTAssertEqual(manager.readings(), VitalsManager.Readings())
    XCTAssertEqual(process.cpuReads, 0)
    XCTAssertEqual(process.memoryReads, 0)
    XCTAssertEqual(battery.levelReads, 0)
    XCTAssertEqual(battery.monitoringWrites, [])
  }

  // MARK: - Provider

  func testTheProviderReturnsTheRegisteredManagerAndKeepsIt() {
    let previous = VitalsManagerProvider.getInstance()
    defer { VitalsManagerProvider.register(vitalsManager: previous) }
    let manager = VitalsManager(FakeProcessReader())

    VitalsManagerProvider.register(vitalsManager: manager)

    XCTAssertTrue(VitalsManagerProvider.getInstance() === manager)
    XCTAssertTrue(VitalsManagerProvider.getInstance() === manager)
  }

  @MainActor
  private func drainMainQueue() {
    let drained = expectation(description: "main queue drained")
    DispatchQueue.main.async { drained.fulfill() }
    wait(for: [drained], timeout: 10)
  }
}

private final class Collected<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [Value] = []

  var all: [Value] { lock.withLock { values } }

  func append(_ value: Value) {
    lock.withLock { values.append(value) }
  }
}
