/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

#if canImport(SwiftUI)
  import InstrumentationSemanticConventions
  import OpenTelemetryApi
  @testable import OpenTelemetrySdk
  @testable import ScreenInstrumentation
  import XCTest

  /// Drives the SwiftUI front end with the callback orders a Revyl simulator showed for each
  /// SwiftUI navigation, with a scheduler the test runs by hand.
  final class SwiftUIScreenStackTests: XCTestCase {
    private var tracker: ScreenTracker!
    private var logs: RecordingLogRecordProcessor!
    private var scheduled: [@Sendable () -> Void] = []
    private var expectationChecks: [@Sendable (Date) -> Void] = []

    override func setUp() {
      super.setUp()
      logs = ScreenTestFixtures.registerRecordingProviders().logs
      tracker = ScreenTestFixtures.makeTracker()
      scheduled = []
      expectationChecks = []
    }

    func testTheFirstScreenIsInitialAndANewOneIsAPush() {
      let home = ScreenTraceState()
      let detail = ScreenTraceState()

      appear(home, "Home")
      appear(detail, "Detail")

      XCTAssertEqual(events(), [Event("Home", "initial"), Event("Detail", "push")])
    }

    func testAPopWaitsForTheRemovedScreen() {
      let home = ScreenTraceState()
      var detail: ScreenTraceState? = ScreenTraceState()
      appear(home, "Home")
      appear(detail!, "Detail")

      // The revealed screen appears about half a second before the removed one disappears.
      appear(home, "Home")
      XCTAssertEqual(tracker.currentScreen, "Detail")

      disappear(detail!)
      detail = nil
      runScheduled()

      XCTAssertEqual(events().last, Event("Home", "pop"))
      XCTAssertEqual(tracker.currentScreen, "Home")
    }

    func testAReturningScreenReportsItsLatestAttributes() {
      let home = ScreenTraceState()
      var detail: ScreenTraceState? = ScreenTraceState()
      appear(home, "Home", attributes: ["unread": .int(3)])
      appear(detail!, "Detail")

      appear(home, "Home", attributes: ["unread": .int(0)])
      disappear(detail!)
      detail = nil
      runScheduled()

      guard case let .int(unread)? = navigationRecords().last?.attributes["unread"] else {
        return XCTFail("expected unread on the pop back to Home")
      }
      XCTAssertEqual(unread, 0)
    }

    func testRemovingSeveralScreensIsAPopTo() {
      let root = ScreenTraceState()
      var first: ScreenTraceState? = ScreenTraceState()
      var second: ScreenTraceState? = ScreenTraceState()
      appear(root, "Root")
      appear(first!, "First")
      appear(second!, "Second")

      // The screens in between are freed with no onDisappear.
      first = nil
      appear(root, "Root")
      disappear(second!)
      second = nil
      runScheduled()

      XCTAssertEqual(events().last, Event("Root", "pop_to"))
    }

    func testADismissedSheetMakesItsPresenterCurrentAgain() {
      let settings = ScreenTraceState()
      var sheet: ScreenTraceState? = ScreenTraceState()
      appear(settings, "Settings")
      appear(sheet!, "Session Config")

      // The presenter gets neither onDisappear nor onAppear.
      disappear(sheet!)
      sheet = nil
      runScheduled()

      XCTAssertEqual(events().last, Event("Settings", "pop"))
      XCTAssertEqual(tracker.currentScreen, "Settings")
    }

    func testAnExpectedTypeLabelsTheChange() {
      let settings = ScreenTraceState()
      var sheet: ScreenTraceState? = ScreenTraceState()
      appear(settings, "Settings")
      tracker.expect(.modal)
      appear(sheet!, "Session Config")

      tracker.expect(.dismiss)
      disappear(sheet!)
      sheet = nil
      runScheduled()

      XCTAssertEqual(events(), [Event("Settings", "initial"), Event("Session Config", "modal"), Event("Settings", "dismiss")])
    }

    func testAnExpectationExpires() {
      tracker = trackerWithExpectationChecks()
      let home = ScreenTraceState()
      let detail = ScreenTraceState()
      appear(home, "Home")
      let expected = Date()
      tracker.expect(.modal, now: expected)
      runExpectationChecks(from: expected, count: Int(ScreenTracker.expectationLifetime / ScreenTracker.expectationCheckInterval))
      appear(detail, "Detail")

      XCTAssertEqual(events().last, Event("Detail", "push"))
    }

    func testAHangBeforeTheScreenAppearsKeepsTheExpectation() {
      let settings = ScreenTraceState()
      let sheet = ScreenTraceState()
      appear(settings, "Settings")

      // The sheet's views hold the main thread for 5 s, so no check has run when it appears.
      tracker.expect(.modal, now: Date().addingTimeInterval(-5))
      appear(sheet, "Sheet")

      XCTAssertEqual(events().last, Event("Sheet", "modal"))
    }

    func testAHangThatDelaysTheChecksKeepsTheExpectation() {
      tracker = trackerWithExpectationChecks()
      let settings = ScreenTraceState()
      let sheet = ScreenTraceState()
      appear(settings, "Settings")
      let expected = Date()
      tracker.expect(.modal, now: expected)

      runExpectationChecks(from: expected, count: 1, lateBy: 4.5)
      appear(sheet, "Sheet")

      XCTAssertEqual(events().last, Event("Sheet", "modal"))
    }

    func testATabSwitchBackRemovesNothing() {
      let first = ScreenTraceState()
      let second = ScreenTraceState()
      appear(first, "First")
      appear(second, "Second")

      // A TabView keeps both tabs' state.
      appear(first, "First")
      disappear(second)
      runScheduled()

      XCTAssertEqual(events().last, Event("First", nil))
    }

    func testACancelledInteractivePopReportsNothing() {
      let home = ScreenTraceState()
      let detail = ScreenTraceState()
      appear(home, "Home")
      appear(detail, "Detail")

      // The revealed screen appears as the drag starts and disappears again when it is cancelled.
      appear(home, "Home")
      disappear(home)
      runScheduled()

      XCTAssertEqual(events().count, 2)
      XCTAssertEqual(tracker.currentScreen, "Detail")
    }

    func testAnInteractivePopHeldPastTheFallbackAndCancelledReportsNothing() {
      let home = ScreenTraceState()
      let detail = ScreenTraceState()
      appear(home, "Home")
      appear(detail, "Detail")

      // The drag reveals Home and holds past the fallback, then the user lets go.
      appear(home, "Home")
      runScheduled()
      XCTAssertEqual(tracker.currentScreen, "Detail")
      disappear(home)
      runScheduled()

      XCTAssertEqual(events().count, 2)
      XCTAssertEqual(tracker.currentScreen, "Detail")
    }

    func testTheFallbackRevealsAScreenWhenTheCurrentOneIsFreedWithoutACallback() {
      let home = ScreenTraceState()
      var detail: ScreenTraceState? = ScreenTraceState()
      appear(home, "Home")
      appear(detail!, "Detail")

      appear(home, "Home")
      detail = nil
      runScheduled()

      XCTAssertEqual(events().last, Event("Home", "pop"))
    }

    func testAScreenRevealedAfterAnotherFrontEndTookOverReportsAtOnce() {
      let settings = ScreenTraceState()
      appear(settings, "Settings")
      tracker.setCurrent(screen: "StoriesViewController", type: .uikit)

      appear(settings, "Settings")

      XCTAssertEqual(events().last, Event("Settings", nil))
      XCTAssertTrue(scheduled.isEmpty)
    }

    func testTurningNavigationOffEmitsNoEventButStillFollowsTheStack() {
      tracker = ScreenTestFixtures.makeTracker(configuration: .init(recordsNavigation: false))
      let settings = ScreenTraceState()
      var sheet: ScreenTraceState? = ScreenTraceState()
      appear(settings, "Settings")
      appear(sheet!, "Session Config")
      XCTAssertEqual(tracker.currentScreen, "Session Config")

      disappear(sheet!)
      sheet = nil
      runScheduled()

      XCTAssertEqual(events(), [])
      XCTAssertEqual(tracker.currentScreen, "Settings")
    }

    func testTurningNavigationOffStillReportsManualScreens() {
      tracker = ScreenTestFixtures.makeTracker(configuration: .init(recordsNavigation: false))
      appear(ScreenTraceState(), "Settings")
      tracker.setCurrent(screen: "Checkout", navigation: .push)

      XCTAssertEqual(events(), [Event("Checkout", "push")])
    }

    func testRemovalCountsClassifyTheChange() {
      XCTAssertNil(ScreenTracker.navigation(removing: 0))
      XCTAssertEqual(ScreenTracker.navigation(removing: 1), .pop)
      XCTAssertEqual(ScreenTracker.navigation(removing: 2), .popTo)
    }

    // MARK: - Mixed with UIKit

    func testALateSwiftUIRevealDoesNotReplaceANewerUIKitScreen() {
      let home = ScreenTraceState()
      var detail: ScreenTraceState? = ScreenTraceState()
      let checkout = NSObject()
      appear(home, "Home")
      appear(detail!, "Detail")

      // The pop reveals Home, and a UIKit screen is presented before Detail is removed.
      appear(home, "Home")
      tracker.appear(checkout, screen: "CheckoutViewController", type: .uikit, navigation: .modal)
      disappear(detail!)
      detail = nil
      runScheduled()

      XCTAssertEqual(tracker.currentScreen, "CheckoutViewController")
      XCTAssertEqual(events().last, Event("CheckoutViewController", "modal"))
    }

    func testACancelledPopFromAUIKitScreenToASwiftUIScreenReportsNothing() {
      let settings = ScreenTraceState()
      let story = NSObject()
      appear(settings, "Settings")
      tracker.appear(story, screen: "StoryViewController", type: .uikit, navigation: .push)

      // The drag reveals Settings, then UIKit calls viewDidAppear(_:) again on the screen the
      // user never left.
      appear(settings, "Settings")
      tracker.appear(story, screen: "StoryViewController", type: .uikit, navigation: nil)
      disappear(settings)
      runScheduled()

      XCTAssertEqual(events().count, 2)
      XCTAssertEqual(tracker.currentScreen, "StoryViewController")
    }

    func testACancelledPopHeldPastTheFallbackFromAUIKitScreenReportsNothing() {
      let settings = ScreenTraceState()
      let story = NSObject()
      appear(settings, "Settings")
      tracker.appear(story, screen: "StoryViewController", type: .uikit, navigation: .push)

      appear(settings, "Settings")
      runScheduled()
      tracker.appear(story, screen: "StoryViewController", type: .uikit, navigation: nil)
      disappear(settings)
      runScheduled()

      XCTAssertEqual(events().count, 2)
      XCTAssertEqual(tracker.currentScreen, "StoryViewController")
    }

    func testACommittedPopFromAUIKitScreenRevealsTheSwiftUIScreen() {
      let settings = ScreenTraceState()
      let story = NSObject()
      appear(settings, "Settings")
      tracker.appear(story, screen: "StoryViewController", type: .uikit, navigation: .push)

      appear(settings, "Settings")
      XCTAssertEqual(tracker.currentScreen, "StoryViewController")
      tracker.disappear(story, removed: true, settles: false)

      XCTAssertEqual(tracker.currentScreen, "Settings")
      XCTAssertEqual(events().last, Event("Settings", "pop"))
    }

    func testACommittedPopHeldPastTheFallbackFromAUIKitScreenRevealsTheSwiftUIScreen() {
      let settings = ScreenTraceState()
      let story = NSObject()
      appear(settings, "Settings")
      tracker.appear(story, screen: "StoryViewController", type: .uikit, navigation: .push)

      appear(settings, "Settings")
      runScheduled()
      tracker.disappear(story, removed: true, settles: false)

      XCTAssertEqual(tracker.currentScreen, "Settings")
      XCTAssertEqual(events().last, Event("Settings", "pop"))
    }

    func testSwitchingBackToASwiftUITabFromAUIKitTabReportsTheSwitch() {
      let settings = ScreenTraceState()
      let stories = NSObject()
      appear(settings, "Settings")
      tracker.appear(stories, screen: "StoriesViewController", type: .uikit, navigation: .switch)

      tracker.expect(.switch)
      appear(settings, "Settings")
      tracker.disappear(stories, removed: false, settles: false)

      XCTAssertEqual(tracker.currentScreen, "Settings")
      XCTAssertEqual(events().last, Event("Settings", "switch"))
      XCTAssertEqual(events().count, 3)
    }

    func testDismissingASwiftUISheetPresentedByUIKitReturnsToThePresenter() {
      let presenter = NSObject()
      var promo: ScreenTraceState? = ScreenTraceState()
      tracker.appear(presenter, screen: "HomeViewController", type: .uikit, navigation: nil)
      tracker.expect(.modal)
      appear(promo!, "Promo")

      // A page sheet gives the presenter no viewDidAppear(_:); the hosting controller's
      // dismissal labels the change.
      tracker.expect(.dismiss, labelsNewScreens: false)
      disappear(promo!)
      promo = nil
      runScheduled()

      XCTAssertEqual(tracker.currentScreen, "HomeViewController")
      XCTAssertEqual(events(), [Event("HomeViewController", "initial"), Event("Promo", "modal"), Event("HomeViewController", "dismiss")])
    }

    func testADismissalLabelLeavesANewScreenUnlabelled() {
      let home = ScreenTraceState()
      let detail = ScreenTraceState()
      appear(home, "Home")
      tracker.expect(.dismiss, labelsNewScreens: false)
      appear(detail, "Detail")

      XCTAssertEqual(events().last, Event("Detail", "push"))
    }

    // MARK: - Opt-in bindings

    func testAPathChangeClassifiesTheNavigation() {
      XCTAssertEqual(SwiftUINavigation.navigation(from: [1], to: [1, 2]), .push)
      XCTAssertEqual(SwiftUINavigation.navigation(from: [1, 2], to: [1]), .pop)
      XCTAssertEqual(SwiftUINavigation.navigation(from: [1, 2, 3], to: [1]), .popTo)
      XCTAssertEqual(SwiftUINavigation.navigation(from: [1, 2, 3], to: []), .popTo)
      XCTAssertEqual(SwiftUINavigation.navigation(from: [1, 2], to: [1, 3]), .replace)
      XCTAssertEqual(SwiftUINavigation.navigation(from: [1, 2], to: [4]), .reset)
      XCTAssertNil(SwiftUINavigation.navigation(from: [1, 2], to: [1, 2]))
    }

    func testAnEditBeneathTheSameTopClassifiesNothing() {
      XCTAssertNil(SwiftUINavigation.navigation(from: [1, 2], to: [9, 2]))
      XCTAssertNil(SwiftUINavigation.navigation(from: [1, 2, 3], to: [4, 5, 3]))
      XCTAssertEqual(SwiftUINavigation.navigation(from: [2], to: [2, 2]), .push)
      XCTAssertEqual(SwiftUINavigation.navigation(from: [2, 2], to: [2]), .pop)
    }

    func testAPathObserverLeavesNoLabelForAnEditBeneathTheSameTop() {
      let observer = NavigationChangeObserver(initial: [1, 2], screenTracker: tracker, classify: SwiftUINavigation.navigation(from:to:))
      let home = ScreenTraceState()
      let detail = ScreenTraceState()
      appear(home, "Home")

      observer.observe([9, 2])
      appear(detail, "Detail")

      XCTAssertEqual(events().last, Event("Detail", "push"))
    }

    func testADepthChangeBeneathTheSameTopClassifiesNothing() {
      let cases: [(old: [Int], new: [Int], expected: NavigationType?)] = [
        ([1, 2], [1, 9, 2], nil),
        ([1, 2, 3], [1, 3], nil),
        ([2], [2, 2], .push),
        ([2, 2], [2], .pop),
      ]
      for (old, new, expected) in cases {
        XCTAssertEqual(SwiftUINavigation.navigation(from: old, to: new), expected, "\(old) → \(new)")
      }
    }

    func testAPathObserverLeavesNoLabelForADepthChangeBeneathTheSameTop() {
      let observer = NavigationChangeObserver(initial: [1, 2], screenTracker: tracker, classify: SwiftUINavigation.navigation(from:to:))
      let home = ScreenTraceState()
      let detail = ScreenTraceState()
      appear(home, "Home")

      observer.observe([1, 9, 2])
      appear(detail, "Detail")

      XCTAssertEqual(events().last, Event("Detail", "push"))
    }

    func testAPathObserverLabelsTheNextScreen() {
      let observer = NavigationChangeObserver(initial: [1, 2], screenTracker: tracker, classify: SwiftUINavigation.navigation(from:to:))
      let home = ScreenTraceState()
      let detail = ScreenTraceState()
      appear(home, "Home")

      observer.observe([9])
      appear(detail, "Detail")

      XCTAssertEqual(events().last, Event("Detail", "reset"))
    }

    func testATabObserverLabelsASwitchAndIgnoresTheSameTab() {
      let observer = NavigationChangeObserver(initial: 0, screenTracker: tracker, classify: SwiftUINavigation.navigation(selecting:to:))
      let first = ScreenTraceState()
      let second = ScreenTraceState()
      let third = ScreenTraceState()
      appear(first, "First")

      observer.observe(1)
      appear(second, "Second")
      observer.observe(1)
      appear(third, "Third")

      XCTAssertEqual(events().suffix(2), [Event("Second", "switch"), Event("Third", "push")])
    }

    func testAModalObserverLabelsPresentAndDismiss() {
      let observer = NavigationChangeObserver(initial: false, screenTracker: tracker, classify: SwiftUINavigation.navigation(presenting:to:))
      let settings = ScreenTraceState()
      var sheet: ScreenTraceState? = ScreenTraceState()
      appear(settings, "Settings")

      observer.observe(true)
      appear(sheet!, "Session Config")
      observer.observe(false)
      disappear(sheet!)
      sheet = nil
      runScheduled()

      XCTAssertEqual(events().suffix(2), [Event("Session Config", "modal"), Event("Settings", "dismiss")])
    }

    func testTheObserversClassifyNothingWhenNavigationIsOff() {
      tracker = ScreenTestFixtures.makeTracker(configuration: .init(recordsNavigation: false))
      var classifications = 0
      let observer = NavigationChangeObserver(initial: 0, screenTracker: tracker) { _, _ in
        classifications += 1
        return .switch
      }

      observer.observe(1)
      observer.observe(2)

      XCTAssertEqual(classifications, 0)
    }

    func testPresentationAndSelectionChangesClassify() {
      XCTAssertEqual(SwiftUINavigation.navigation(presenting: false, to: true), .modal)
      XCTAssertEqual(SwiftUINavigation.navigation(presenting: true, to: false), .dismiss)
      XCTAssertNil(SwiftUINavigation.navigation(presenting: true, to: true))
      XCTAssertEqual(SwiftUINavigation.navigation(selecting: "a", to: "b"), .switch)
      XCTAssertNil(SwiftUINavigation.navigation(selecting: "a", to: "a"))
    }

    // MARK: - Helpers

    private struct Event: Equatable {
      let destination: String?
      let type: String?

      init(_ destination: String?, _ type: String?) {
        self.destination = destination
        self.type = type
      }
    }

    private func appear(_ state: ScreenTraceState, _ screen: String, attributes: [String: AttributeValue] = [:]) {
      state.reportAppearance(screen: screen,
                             attributes: attributes,
                             screenTracker: tracker,
                             firstFrameReader: nil,
                             schedule: { [unowned self] _, block in scheduled.append(block) })
    }

    private func disappear(_ state: ScreenTraceState) {
      state.reportDisappearance(screenTracker: tracker,
                                schedule: { [unowned self] _, block in scheduled.append(block) })
    }

    private func trackerWithExpectationChecks() -> ScreenTracker {
      ScreenTestFixtures.makeTracker(schedule: { [unowned self] _, check in expectationChecks.append(check) })
    }

    /// Runs the tracker's expectation checks one after another, each `lateness` after it was due.
    private func runExpectationChecks(from start: Date, count: Int, lateBy lateness: TimeInterval = 0) {
      var now = start
      for _ in 0 ..< count where !expectationChecks.isEmpty {
        now = now.addingTimeInterval(ScreenTracker.expectationCheckInterval + lateness)
        expectationChecks.removeFirst()(now)
      }
    }

    private func runScheduled() {
      let blocks = scheduled
      scheduled = []
      blocks.forEach { $0() }
    }

    private func navigationRecords() -> [ReadableLogRecord] {
      logs.records.filter { $0.eventName == FederatedSemanticConventions.EventName.appNavigationComplete.rawValue }
    }

    private func events() -> [Event] {
      navigationRecords()
        .map {
          Event(ScreenTestFixtures.string($0.attributes[FederatedSemanticConventions.App.navigationDestinationName.rawValue]),
                ScreenTestFixtures.string($0.attributes[FederatedSemanticConventions.App.navigationType.rawValue]))
        }
    }
  }
#endif
