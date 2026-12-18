/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import OpenTelemetryApi
import XCTest

// Checks the `device.app.lifecycle` events AppLifecycleInstrumentation emits in the demo app. The app
// records its process start, scene connections, `willEnterForeground`, `didBecomeActive` and
// `didEnterBackground` as marker spans from observers of its own, so each event is compared with
// them. The state values come from the semantic conventions generated in OpenTelemetryApi.
//
// The demo uses scenes, so `applicationState` is `.background` when it finishes launching, even for a
// launch into the foreground: every launch starts with `background`. `main` is the cold start,
// `app-start-resume` goes to the background and back, and `app-start-background` is launched in the
// background by a silent push, then brought to the foreground.
final class AppLifecycleTests: XCTestCase {
  private typealias State = SemanticConventions.Ios.AppStateValues
  // Spelled out rather than read from the instrumentation, so a change to its constants fails here.
  private static let scope = "io.opentelemetry.app_lifecycle"
  private static let eventName = "device.app.lifecycle"
  private static let stateKey = SemanticConventions.Ios.appState.rawValue
  private static let states = Set([State.active, .inactive, .foreground, .background, .terminate].map(\.description))
  // Timestamps two observers of the same notification read, one after the other on the main thread.
  // Like AppStartTests' tolerance, it absorbs scheduling on a loaded CI simulator.
  private static let notificationTolerance: UInt64 = 1_000_000_000 / 10

  // Every launch whose output is complete. `crash` dies right after its completion marker.
  private static let launches: [Scenario.Launch] = [
    .main, .mainStable, .maxLifetime, .restoreFirst, .restoreSecond, .noRestore, .crashReport, .logLimits,
    .screenNavigation, .appStartResume, .appStartLateInstall, .appStartBackground, .appStartUpdate,
    .appStartReinstall, .appStartMincore
  ]

  private func events(in launch: Scenario.Launch) -> [ProtoLogRecord] {
    OTLPOutput.launch(launch).logs
      .filter { $0.scope.name == Self.scope }
      .map(\.record)
      .sorted { $0.timeUnixNano < $1.timeUnixNano }
  }

  private func states(in launch: Scenario.Launch) -> [String] {
    events(in: launch).map { $0.attributes.string(Self.stateKey) ?? "" }
  }

  private func markers(_ name: String, in launch: Scenario.Launch) -> [UInt64] {
    OTLPOutput.launch(launch).spans
      .filter { $0.scope.name == Scenario.scope && $0.span.name == name }
      .map(\.span.startTimeUnixNano)
      .sorted()
  }

  private func assertDiffer(_ actual: UInt64, from expected: UInt64, byAtMost tolerance: UInt64, _ message: String,
                            file: StaticString = #filePath, line: UInt = #line) {
    let difference = actual > expected ? actual - expected : expected - actual
    XCTAssertLessThanOrEqual(difference, tolerance, message, file: file, line: line)
  }

  func testEveryEventHasTheEventNameAndOneValidState() {
    for launch in Self.launches {
      let events = events(in: launch)
      XCTAssertFalse(events.isEmpty, "\(launch): no \(Self.eventName) events")
      for event in events {
        XCTAssertEqual(event.eventName, Self.eventName, "\(launch)")
        let state = event.attributes.string(Self.stateKey)
        XCTAssertTrue(state.map(Self.states.contains) ?? false, "\(launch): unexpected \(Self.stateKey) \(state ?? "nil")")
        // The Collector writes an empty body back out, so the check is that it holds no value.
        XCTAssertNil(event.body.value, "\(launch): the event has no body")
        XCTAssertGreaterThan(event.timeUnixNano, 0, "\(launch)")
      }
    }
  }

  func testAStateIsNeverSentTwiceInARow() {
    for launch in Self.launches {
      let states = states(in: launch)
      for (state, next) in zip(states, states.dropFirst()) {
        XCTAssertNotEqual(state, next, "\(launch): \(states)")
      }
    }
  }

  // The starting state is read when the instrumentation is installed in `didFinishLaunching`, after the
  // process started and before its scene connects.
  func testEveryLaunchStartsWithBackgroundBeforeTheSceneConnects() {
    for launch in Self.launches {
      // Each launch is checked even when an earlier one has no output.
      guard let first = events(in: launch).first,
            let processStart = markers(Scenario.processStartSpanName, in: launch).first,
            let sceneConnect = markers(Scenario.sceneConnectSpanName, in: launch).first else {
        XCTFail("\(launch): no events, process start or scene connection")
        continue
      }
      XCTAssertEqual(first.attributes.string(Self.stateKey), State.background.description,
                     "\(launch): a scene-based app is in the background when it finishes launching")
      XCTAssertGreaterThanOrEqual(first.timeUnixNano, processStart, "\(launch)")
      XCTAssertLessThanOrEqual(first.timeUnixNano, sceneConnect, "\(launch)")
    }
  }

  // Every `foreground`, `active` and `background` after the starting state is the notification the
  // app's own marker observed, one for one and at the same time. Only changes up to the completion
  // marker are compared: the runner ends a launch a few seconds after it, and spans and logs are
  // exported in separate batches, so a later change can arrive as a marker without its event, as
  // when a slow launch connects its scene after a short scenario has completed.
  func testEachChangeIsSentWhenItsNotificationIsPosted() {
    let pairs: [(State, String)] = [
      (.foreground, Scenario.foregroundSpanName),
      (.active, Scenario.activeSpanName),
      (.background, Scenario.backgroundSpanName)
    ]
    for launch in Self.launches {
      guard let completion = markers(Scenario.completionSpanName, in: launch).first else {
        XCTFail("\(launch): no completion marker")
        continue
      }
      let changes = events(in: launch).dropFirst().filter { $0.timeUnixNano <= completion }
      for (state, marker) in pairs {
        let sent = changes.filter { $0.attributes.string(Self.stateKey) == state.description }.map(\.timeUnixNano)
        let observed = markers(marker, in: launch).filter { $0 <= completion }
        XCTAssertEqual(sent.count, observed.count, "\(launch): \(state) events and \(marker) markers")
        for (time, markerTime) in zip(sent, observed) {
          assertDiffer(time, from: markerTime, byAtMost: Self.notificationTolerance,
                       "\(launch): \(state) is sent when its notification is posted")
        }
      }
    }
  }

  // `main`: the cold start. The scene connects in the background, then the app enters the foreground
  // and becomes active.
  func testColdStartSendsBackgroundForegroundActive() {
    XCTAssertEqual(states(in: .main), [State.background, .foreground, .active].map(\.description))
  }

  // `app-start-resume`: once the first frame is displayed, the runner opens Settings, then launches
  // the app again, which brings the running process back.
  func testRoundTripThroughTheBackgroundSendsEachChange() throws {
    let launch = Scenario.Launch.appStartResume
    XCTAssertEqual(states(in: launch),
                   [State.background, .foreground, .active, .inactive, .background, .foreground, .active].map(\.description))
    // `willResignActive` has no marker; it comes between the first activation and the background.
    let inactive = try XCTUnwrap(events(in: launch).first { $0.attributes.string(Self.stateKey) == State.inactive.description })
    let firstActive = try XCTUnwrap(markers(Scenario.activeSpanName, in: launch).first)
    let background = try XCTUnwrap(markers(Scenario.backgroundSpanName, in: launch).first)
    XCTAssertGreaterThan(inactive.timeUnixNano, firstActive)
    XCTAssertLessThan(inactive.timeUnixNano, background)
  }

  // `app-start-background`: the system launches the app in the background for a silent push, and the
  // runner brings it to the foreground once the app has said it is ready.
  func testBackgroundLaunchStartsInTheBackgroundUntilBroughtForward() throws {
    let launch = Scenario.Launch.appStartBackground
    XCTAssertEqual(states(in: launch), [State.background, .foreground, .active].map(\.description))
    let ready = try XCTUnwrap(markers(Scenario.readySpanName(activations: 0), in: launch).first, "no ready marker")
    let events = events(in: launch)
    let start = try XCTUnwrap(events.first)
    let foreground = try XCTUnwrap(events.dropFirst().first)
    XCTAssertLessThanOrEqual(start.timeUnixNano, ready, "the starting state is sent while the app is in the background")
    XCTAssertGreaterThan(foreground.timeUnixNano, ready, "the app enters the foreground only when the runner brings it")
  }
}
