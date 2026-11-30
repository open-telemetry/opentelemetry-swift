/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

@preconcurrency import Darwin
@testable import Vitals
import XCTest
#if os(iOS) || os(visionOS)
  import UIKit
#elseif os(watchOS)
  import WatchKit
#endif

/// Reads the real process, against readings this test takes another way or causes itself.
final class SystemReaderTests: XCTestCase {
  private let reader = SystemProcessReader()

  func testProcessCPUTimeCountsWorkOnThisThread() throws {
    let processBefore = try XCTUnwrap(reader.cpuTime())
    let threadBefore = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    while clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - threadBefore < 200_000_000 {}
    let threadTime = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - threadBefore
    let processTime = try XCTUnwrap(reader.cpuTime()) - processBefore

    // The process clock ticks in microseconds.
    XCTAssertGreaterThanOrEqual(processTime + 1_000, threadTime)
    XCTAssertLessThan(processTime, 200 * second)
  }

  func testProcessCPUTimeCountsThreadsThatHaveEnded() throws {
    let before = try XCTUnwrap(reader.cpuTime())
    let thread = Thread {
      let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
      while clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start < 200_000_000 {}
    }
    thread.start()
    while !thread.isFinished { usleep(1_000) }

    XCTAssertGreaterThanOrEqual(try XCTUnwrap(reader.cpuTime()) - before, 190_000_000)
  }

  func testTheClockAdvancesInNanoseconds() {
    let before = reader.now()
    usleep(100_000)
    let elapsed = reader.now() - before

    XCTAssertGreaterThanOrEqual(elapsed, 100_000_000)
    XCTAssertLessThan(elapsed, 60 * second)
  }

  func testTheFootprintGrowsWithDirtyMemoryAndFallsWhenItIsReturned() throws {
    let size = 64 * 1_024 * 1_024
    let slack = UInt64(8 * 1_024 * 1_024)
    let before = try XCTUnwrap(reader.memoryFootprint())
    let pages = try XCTUnwrap(mmap(nil, size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0))
    XCTAssertNotEqual(pages, MAP_FAILED)
    let untouched = try XCTUnwrap(reader.memoryFootprint())
    memset(pages, 0xA5, size)
    let dirty = try XCTUnwrap(reader.memoryFootprint())
    munmap(pages, size)
    let after = try XCTUnwrap(reader.memoryFootprint())

    XCTAssertLessThan(untouched, before + slack)
    XCTAssertGreaterThan(dirty, untouched + UInt64(size) - slack)
    XCTAssertLessThan(after, dirty - UInt64(size) + slack)
  }

  /// The resident size would count these pages, which the system can discard and read again.
  func testTheFootprintLeavesOutCleanFilePages() throws {
    let size = 64 * 1_024 * 1_024
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("VitalsTests-\(UUID().uuidString)")
    try Data(repeating: 0xA5, count: size).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let descriptor = open(file.path, O_RDONLY)
    XCTAssertGreaterThanOrEqual(descriptor, 0)
    defer { close(descriptor) }
    let before = try XCTUnwrap(reader.memoryFootprint())
    let pages = try XCTUnwrap(mmap(nil, size, PROT_READ, MAP_FILE | MAP_PRIVATE, descriptor, 0))
    XCTAssertNotEqual(pages, MAP_FAILED)
    defer { munmap(pages, size) }
    var sum = 0
    for offset in stride(from: 0, to: size, by: 4_096) {
      sum += Int(pages.load(fromByteOffset: offset, as: UInt8.self))
    }

    XCTAssertEqual(sum, 0xA5 * (size / 4_096))
    XCTAssertLessThan(try XCTUnwrap(reader.memoryFootprint()), before + UInt64(8 * 1_024 * 1_024))
  }

  /// A leaked Mach port right would grow with every reading.
  func testReadingLeaksNoMachPorts() throws {
    _ = reader.memoryFootprint()
    let before = try portReferences()
    for _ in 0 ..< 10_000 {
      _ = reader.memoryFootprint()
      _ = reader.cpuTime()
    }

    XCTAssertEqual(try portReferences(), before)
  }

  #if targetEnvironment(simulator) || os(macOS) || os(tvOS)
    @MainActor
    func testThereIsNoBatteryReadingHere() {
      XCTAssertNil(VitalsManager().batteryCharge)
    }
  #endif

  #if os(iOS) || os(visionOS)
    @MainActor
    func testTheDeviceIsTheSystemOne() {
      XCTAssertTrue(BatteryReader.systemDevice === UIDevice.current)
    }
  #elseif os(watchOS)
    @MainActor
    func testTheDeviceIsTheSystemOne() {
      XCTAssertTrue(BatteryReader.systemDevice === WKInterfaceDevice.current())
    }
  #endif

  private func portReferences() throws -> mach_port_urefs_t {
    var references: mach_port_urefs_t = 0
    let result = mach_port_get_refs(mach_task_self_, mach_task_self_, MACH_PORT_RIGHT_SEND, &references)
    XCTAssertEqual(result, KERN_SUCCESS)
    return references
  }
}
