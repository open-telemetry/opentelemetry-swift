/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

#if canImport(SwiftUI)
  import InstrumentationSemanticConventions
import OpenTelemetryApi
  @testable import OpenTelemetrySdk
  @testable import ScreenInstrumentation
  import InstrumentationCommon
  import XCTest

  /// Covers what the SwiftUI modifier does when a view appears. The reporting lives on
  /// `ScreenTraceState` so these run without rendering a view hierarchy.
  final class ScreenTraceStateTests: XCTestCase {
    private var tracker: ScreenTracker!
    private var logs: RecordingLogRecordProcessor!
    private var spans: RecordingSpanProcessor!
    private var frames: FakeFirstFrameReader!

    override func setUp() {
      super.setUp()
      let providers = ScreenTestFixtures.registerRecordingProviders()
      spans = providers.spans
      logs = providers.logs
      tracker = ScreenTestFixtures.makeTracker()
      frames = FakeFirstFrameReader()
    }

    func testFirstAppearanceReportsTheScreenAndItsFirstDraw() {
      let loaded = Date(timeIntervalSince1970: 1_700_000_000)
      let state = ScreenTraceState(loadTime: loaded)

      state.reportAppearance(screen: "Settings",
                             attributes: [:],
                             now: loaded.addingTimeInterval(0.1),
                             screenTracker: tracker,
                             firstFrameReader: frames)

      XCTAssertEqual(tracker.currentScreen, "Settings")
      XCTAssertEqual(navigationEvents().count, 1)
      XCTAssertTrue(timeToFirstDrawSpans().isEmpty, "the span waits for the frame")

      frames.fire(at: loaded.addingTimeInterval(0.13))

      let span = timeToFirstDrawSpans().first
      guard let span else { return XCTFail("expected a time_to_first_draw span") }
      XCTAssertEqual(span.startTime, loaded)
      XCTAssertEqual(span.endTime, loaded.addingTimeInterval(0.13))
      XCTAssertEqual(ScreenTestFixtures.string(span.attributes[FederatedSemanticConventions.App.screenType.rawValue]), "swiftui")
    }

    func testAScreenBuiltBeforeTheCurrentScreenTimesFromItsAppearance() {
      let launch = Date(timeIntervalSince1970: 1_700_000_000)
      let settingsTab = ScreenTraceState(loadTime: launch)
      tracker.setCurrent(screen: "Stories", type: .swiftui, timestamp: launch.addingTimeInterval(0.5))

      settingsTab.reportAppearance(screen: "Settings",
                                   attributes: [:],
                                   now: launch.addingTimeInterval(9),
                                   screenTracker: tracker,
                                   firstFrameReader: frames)
      frames.fire(at: launch.addingTimeInterval(9.1))

      XCTAssertEqual(timeToFirstDrawSpans().first?.startTime, launch.addingTimeInterval(9))
    }

    func testSecondAppearanceReportsNoSecondSpan() {
      let state = ScreenTraceState()

      state.reportAppearance(screen: "Settings", attributes: [:], screenTracker: tracker, firstFrameReader: frames)
      frames.fire(at: Date())
      state.reportAppearance(screen: "Settings", attributes: [:], screenTracker: tracker, firstFrameReader: frames)
      frames.fire(at: Date())

      XCTAssertEqual(timeToFirstDrawSpans().count, 1)
    }

    func testComingBackToAScreenReportsTheNavigationAgain() {
      let settings = ScreenTraceState()
      settings.reportAppearance(screen: "Settings", attributes: [:], screenTracker: tracker, firstFrameReader: frames)
      frames.fire(at: Date())
      tracker.setCurrent(screen: "Stories", type: .uikit)
      settings.reportAppearance(screen: "Settings", attributes: [:], screenTracker: tracker, firstFrameReader: frames)
      frames.fire(at: Date())

      XCTAssertEqual(navigationEvents().count, 3)
      XCTAssertEqual(timeToFirstDrawSpans().count, 1)
    }

    func testAttributesReachBothSignals() {
      let state = ScreenTraceState()

      state.reportAppearance(screen: "Settings",
                             attributes: ["tab": .string("settings")],
                             screenTracker: tracker,
                             firstFrameReader: frames)
      frames.fire(at: Date())

      XCTAssertEqual(ScreenTestFixtures.string(navigationEvents().first?.attributes["tab"]), "settings")
      XCTAssertEqual(ScreenTestFixtures.string(timeToFirstDrawSpans().first?.attributes["tab"]), "settings")
    }

    func testWithoutAFrameReaderTheSpanEndsAtAppearance() {
      let loaded = Date(timeIntervalSince1970: 1_700_000_000)
      let state = ScreenTraceState(loadTime: loaded)

      state.reportAppearance(screen: "Settings",
                             attributes: [:],
                             now: loaded.addingTimeInterval(0.1),
                             screenTracker: tracker,
                             firstFrameReader: nil)

      XCTAssertEqual(timeToFirstDrawSpans().first?.endTime, loaded.addingTimeInterval(0.1))
    }

    func testCancellingAPendingDrawRecordsNoSpan() {
      let state = ScreenTraceState()

      state.reportAppearance(screen: "Settings", attributes: [:], screenTracker: tracker, firstFrameReader: frames)
      state.cancelPendingDraw()
      frames.fire(at: Date())

      XCTAssertEqual(frames.cancelledCount, 1)
      XCTAssertTrue(timeToFirstDrawSpans().isEmpty)
      XCTAssertEqual(tracker.currentScreen, "Settings")
    }

    func testAScreenBackgroundedBeforeItsFirstDrawRecordsNoSpan() {
      let loaded = Date(timeIntervalSince1970: 1_700_000_000)
      let state = ScreenTraceState(loadTime: loaded)

      state.reportAppearance(screen: "Settings", attributes: [:], screenTracker: tracker, firstFrameReader: frames)
      state.cancelPendingDraw()
      state.reportAppearance(screen: "Settings", attributes: [:], screenTracker: tracker, firstFrameReader: frames)
      frames.fire(at: loaded.addingTimeInterval(300))

      XCTAssertEqual(frames.cancelledCount, 1)
      XCTAssertEqual(frames.pendingCount, 0)
      XCTAssertTrue(timeToFirstDrawSpans().isEmpty)
    }

    func testAScreenThatDisappearsBeforeItsFirstDrawRecordsNoSpan() {
      let state = ScreenTraceState()

      state.reportAppearance(screen: "Settings", attributes: [:], screenTracker: tracker, firstFrameReader: frames)
      state.reportDisappearance(screenTracker: tracker)
      frames.fire(at: Date())
      state.reportAppearance(screen: "Settings", attributes: [:], screenTracker: tracker, firstFrameReader: frames)
      frames.fire(at: Date())

      XCTAssertEqual(frames.cancelledCount, 1)
      XCTAssertTrue(timeToFirstDrawSpans().isEmpty)
    }

    func testAScreenFreedBeforeItsFirstDrawRecordsNoSpan() {
      var state: ScreenTraceState? = ScreenTraceState()

      state?.reportAppearance(screen: "Settings", attributes: [:], screenTracker: tracker, firstFrameReader: frames)
      state = nil
      XCTAssertEqual(frames.pendingCount, 0, "a read left pending keeps its display link and completion alive")
      XCTAssertEqual(frames.cancelledCount, 1)
      frames.fire(at: Date())

      XCTAssertTrue(timeToFirstDrawSpans().isEmpty)
    }

    func testBackgroundingAfterTheFirstDrawReportsNoSecondSpan() {
      let state = ScreenTraceState()

      state.reportAppearance(screen: "Settings", attributes: [:], screenTracker: tracker, firstFrameReader: frames)
      frames.fire(at: Date())
      state.cancelPendingDraw()
      state.reportAppearance(screen: "Settings", attributes: [:], screenTracker: tracker, firstFrameReader: frames)
      frames.fire(at: Date())

      XCTAssertEqual(timeToFirstDrawSpans().count, 1)
    }

    func testTurningTimingOffReadsNoFrameButKeepsTheScreen() {
      tracker = ScreenTestFixtures.makeTracker(configuration: .init(recordsTimeToFirstDraw: false))
      let state = ScreenTraceState()

      state.reportAppearance(screen: "Settings", attributes: [:], screenTracker: tracker, firstFrameReader: frames)

      XCTAssertEqual(frames.pendingCount, 0)
      frames.fire(at: Date())
      XCTAssertTrue(timeToFirstDrawSpans().isEmpty)
      XCTAssertEqual(navigationEvents().count, 1)
    }

    func testTurningTimingOffRecordsNoSpanEvenWithoutAFrameReader() {
      tracker = ScreenTestFixtures.makeTracker(configuration: .init(recordsTimeToFirstDraw: false))

      ScreenTraceState().reportAppearance(screen: "Settings", attributes: [:], screenTracker: tracker, firstFrameReader: nil)

      XCTAssertTrue(timeToFirstDrawSpans().isEmpty)
    }

    private func navigationEvents() -> [ReadableLogRecord] {
      logs.records.filter { $0.eventName == FederatedSemanticConventions.EventName.appNavigationComplete.rawValue }
    }

    private func timeToFirstDrawSpans() -> [SpanData] {
      spans.spans.filter { $0.name == FederatedSemanticConventions.SpanName.appScreenTimeToFirstDraw.rawValue }
    }
  }
#endif
