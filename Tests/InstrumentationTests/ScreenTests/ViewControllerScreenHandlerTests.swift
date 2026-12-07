/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

#if canImport(UIKit) && !os(watchOS)
  import InstrumentationSemanticConventions
import OpenTelemetryApi
  @testable import OpenTelemetrySdk
  @testable import ScreenInstrumentation
  import InstrumentationCommon
  import SwiftUI
  import UIKit
  import XCTest

  private final class StoriesViewController: UIViewController {}

  private final class CommentsViewController: UIViewController {}

  private final class NamedViewController: UIViewController, ScreenTrackingCustomization {
    var customScreenName: String? { "Login" }
    var tracksScreen: Bool { true }
  }

  private class CustomizedBaseViewController: UIViewController, ScreenTrackingCustomization {
    var customScreenName: String? { nil }
    var tracksScreen: Bool { true }
  }

  private final class PaymentViewController: CustomizedBaseViewController {
    override var tracksScreen: Bool { false }
  }

  private final class CheckoutViewController: CustomizedBaseViewController {
    override var customScreenName: String? { "Checkout" }
  }

  private final class SilentViewController: UIViewController, ScreenTrackingCustomization {
    var customScreenName: String? { nil }
    var tracksScreen: Bool { false }
  }

  private final class DemoHostingController: UIHostingControllerStub {}

  /// Stands in for `UIHostingController`, which cannot be subclassed here without SwiftUI
  /// content. The handler recognises a hosting controller by the class name, so a class with
  /// that name exercises the same branch.
  private class UIHostingControllerStub: UIViewController {}

  private final class AppNavigationController: UINavigationController {}

  private final class AppTabBarController: UITabBarController {}

  private final class RootViewController: UIViewController {}

  final class ViewControllerScreenHandlerTests: XCTestCase {
    private var tracker: ScreenTracker!
    private var logs: RecordingLogRecordProcessor!
    private var spans: RecordingSpanProcessor!
    private var frames: FakeFirstFrameReader!
    private var notificationCenter: NotificationCenter!
    private var scheduled: [@Sendable () -> Void] = []

    override func setUp() {
      super.setUp()
      let providers = ScreenTestFixtures.registerRecordingProviders()
      spans = providers.spans
      logs = providers.logs
      tracker = ScreenTestFixtures.makeTracker()
      frames = FakeFirstFrameReader()
      notificationCenter = NotificationCenter()
      scheduled = []
    }

    /// The test bundle, not the app bundle: that is where these view controllers live.
    @MainActor
    private func makeHandler(_ options: ScreenInstrumentationConfiguration.UIKitOptions? = nil) -> ViewControllerScreenHandler {
      ViewControllerScreenHandler(
        options: options ?? .init(bundle: Bundle(for: ViewControllerScreenHandlerTests.self)),
        screenTracker: tracker,
        firstFrameReader: frames,
        notificationCenter: notificationCenter
      )
    }

    // MARK: - Swizzling

    @MainActor
    func testAViewLoadedOffTheMainThreadLoadsUntracked() {
      let handler = makeHandler()
      UIViewController.installScreenTracking(handler: handler)
      // Exchanging again puts the original implementations back for the other tests.
      defer { UIViewController.installScreenTracking(handler: handler) }
      let viewController = StoriesViewController()

      let loaded = expectation(description: "viewDidLoad off the main thread")
      DispatchQueue.global().async {
        viewController.perform(#selector(UIViewController.loadViewIfNeeded))
        loaded.fulfill()
      }
      wait(for: [loaded], timeout: 10)

      XCTAssertTrue(viewController.isViewLoaded)
      XCTAssertNil(viewController.screenTrackingState)
    }

    // MARK: - Naming

    @MainActor
    func testUsesTheClassName() {
      let handler = makeHandler()
      XCTAssertEqual(handler.screenName(StoriesViewController()), "StoriesViewController")
    }

    @MainActor
    func testUsesACustomName() {
      let handler = makeHandler()
      XCTAssertEqual(handler.screenName(NamedViewController()), "Login")
    }

    @MainActor
    func testUsesASubclassesNameOverItsParentsCustomization() {
      let handler = makeHandler()
      XCTAssertEqual(handler.screenName(CustomizedBaseViewController()), "CustomizedBaseViewController")
      XCTAssertEqual(handler.screenName(CheckoutViewController()), "Checkout")
    }

    @MainActor
    func testDropsTheModulePrefixAndGenericArguments() {
      XCTAssertEqual(ViewControllerScreenHandler.screenName(for: UIViewController.self), "UIViewController")
      XCTAssertEqual(ViewControllerScreenHandler.screenName(for: StoriesViewController.self),
                     "StoriesViewController")
    }

    // MARK: - What to track

    @MainActor
    func testTracksAViewControllerFromTheConfiguredBundle() {
      let handler = makeHandler()
      XCTAssertTrue(handler.tracksScreen(StoriesViewController()))
    }

    @MainActor
    func testSkipsAFrameworkViewController() {
      let handler = makeHandler()
      XCTAssertFalse(handler.tracksScreen(UINavigationController()))
    }

    @MainActor
    func testSkipsAViewControllerFromABundleNestedInTheConfiguredOne() throws {
      // The test bundle sits inside its parent directory the way App.app/Frameworks/X.framework
      // sits inside App.app.
      let testBundlePath = Bundle(for: ViewControllerScreenHandlerTests.self).bundlePath
      let parentPath = (testBundlePath as NSString).deletingLastPathComponent
      let parent = try XCTUnwrap(Bundle(path: parentPath))
      let handler = makeHandler(.init(bundle: parent))

      XCTAssertFalse(handler.tracksScreen(StoriesViewController()))
    }

    @MainActor
    func testSkipsAViewControllerThatOptsOut() {
      let handler = makeHandler()
      XCTAssertFalse(handler.tracksScreen(SilentViewController()))
    }

    @MainActor
    func testSkipsASubclassThatOptsOutOfItsParentsCustomization() {
      let handler = makeHandler()
      XCTAssertTrue(handler.tracksScreen(CustomizedBaseViewController()))
      XCTAssertFalse(handler.tracksScreen(PaymentViewController()))
    }

    @MainActor
    func testSkipsAHostingControllerByDefault() {
      let handler = makeHandler()
      XCTAssertFalse(handler.tracksScreen(DemoHostingController()))
    }

    @MainActor
    func testTracksAHostingControllerWhenConfiguredTo() {
      let handler = makeHandler(.init(
        bundle: Bundle(for: ViewControllerScreenHandlerTests.self),
        tracksHostingControllers: true
      ))

      XCTAssertTrue(handler.tracksScreen(DemoHostingController()))
    }

    @MainActor
    func testTracksAPlainHostingControllerWhenConfiguredTo() {
      let handler = makeHandler(.init(
        bundle: Bundle(for: ViewControllerScreenHandlerTests.self),
        tracksHostingControllers: true
      ))

      XCTAssertTrue(handler.tracksScreen(UIHostingController(rootView: Text("Settings"))))
    }

    // MARK: - Lifecycle

    @MainActor
    func testSkipsTheAppsOwnContainersButNotTheScreensInside() {
      let handler = makeHandler()
      let stories = StoriesViewController()
      let navigation = AppNavigationController(rootViewController: stories)
      let tabs = AppTabBarController()
      tabs.viewControllers = [navigation]

      XCTAssertFalse(handler.tracksScreen(navigation))
      XCTAssertFalse(handler.tracksScreen(tabs))
      XCTAssertTrue(handler.tracksScreen(stories))
    }

    @MainActor
    func testSkipsAChildOfAScreenUnlessItOptsIn() {
      let handler = makeHandler()
      let parent = StoriesViewController()
      let pane = CommentsViewController()
      let named = NamedViewController()
      parent.addChild(pane)
      parent.addChild(named)

      XCTAssertTrue(handler.tracksScreen(parent))
      XCTAssertFalse(handler.tracksScreen(pane))
      XCTAssertTrue(handler.tracksScreen(named))
    }

    @MainActor
    func testSkipsAChildAContainerDoesNotListAsAScreen() {
      let handler = makeHandler()
      let welcome = StoriesViewController()
      let pageIndicator = CommentsViewController()
      let onboarding = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
      onboarding.setViewControllers([welcome], direction: .forward, animated: false)
      onboarding.addChild(pageIndicator)

      XCTAssertTrue(handler.tracksScreen(welcome))
      XCTAssertFalse(handler.tracksScreen(pageIndicator))
    }

    @MainActor
    func testTracksAChildATabBarControllerListsAsATab() {
      let handler = makeHandler()
      let stories = StoriesViewController()
      let miniPlayer = CommentsViewController()
      let tabs = AppTabBarController()
      tabs.viewControllers = [stories]
      tabs.addChild(miniPlayer)

      XCTAssertEqual(tabs.viewControllers, [stories, miniPlayer])
      XCTAssertTrue(handler.tracksScreen(miniPlayer))
    }

    @MainActor
    func testSkipsThePagesOfACarouselInsideAScreenButNotOfAPagedFlow() {
      let handler = makeHandler()
      let product = StoriesViewController()
      let carousel = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
      let photo = CommentsViewController()
      product.addChild(carousel)
      carousel.setViewControllers([photo], direction: .forward, animated: false)
      let onboarding = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
      let welcome = StoriesViewController()
      onboarding.setViewControllers([welcome], direction: .forward, animated: false)

      XCTAssertTrue(handler.tracksScreen(product))
      XCTAssertFalse(handler.tracksScreen(photo))
      XCTAssertTrue(handler.tracksScreen(welcome))
    }

    @MainActor
    func testTracksAScreenPushedInsideTheAppsOwnRootContainer() {
      let handler = makeHandler()
      let stories = StoriesViewController()
      let detail = CommentsViewController()
      let navigation = UINavigationController(rootViewController: stories)
      let tabs = UITabBarController()
      tabs.viewControllers = [navigation]
      let root = RootViewController()
      root.addChild(tabs)
      navigation.pushViewController(detail, animated: false)

      handler.onViewDidAppear(stories)
      handler.recordNavigation(.push, target: detail, in: nil)
      handler.onViewDidDisappear(stories)
      handler.onViewDidAppear(detail)

      XCTAssertEqual(navigationTypes(), ["initial", "push"])
      XCTAssertEqual(tracker.currentScreen, "CommentsViewController")
      XCTAssertIdentical(tabs.parent, root)
    }

    @MainActor
    func testTracksAScreenPushedInsideASwiftUIRoot() {
      let handler = makeHandler()
      let stories = StoriesViewController()
      let detail = CommentsViewController()
      let navigation = UINavigationController(rootViewController: stories)
      let root = UIHostingController(rootView: Text("Root"))
      root.addChild(navigation)
      navigation.pushViewController(detail, animated: false)

      handler.onViewDidAppear(stories)
      handler.recordNavigation(.push, target: detail, in: nil)
      handler.onViewDidDisappear(stories)
      handler.onViewDidAppear(detail)

      XCTAssertEqual(navigationTypes(), ["initial", "push"])
      XCTAssertEqual(tracker.currentScreen, "CommentsViewController")
      XCTAssertIdentical(navigation.parent, root)
    }

    @MainActor
    func testSkipsAViewControllerInAWindowAboveNormal() {
      let handler = makeHandler()
      let toast = CommentsViewController()
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 80))
      window.windowLevel = .alert
      window.addSubview(toast.view)

      XCTAssertFalse(handler.tracksScreen(toast))

      window.windowLevel = .normal
      XCTAssertTrue(handler.tracksScreen(toast))
    }

    @MainActor
    func testAViewControllerLoadedBeforeTheCurrentScreenTimesFromItsAppearance() {
      let handler = makeHandler()
      let launch = Date(timeIntervalSince1970: 1_700_000_000)
      let home = StoriesViewController()
      let settingsTab = CommentsViewController()
      handler.onViewDidLoad(home, now: launch)
      handler.onViewDidLoad(settingsTab, now: launch)
      handler.onViewDidAppear(home, now: launch.addingTimeInterval(0.5))

      handler.onViewWillAppear(settingsTab, now: launch.addingTimeInterval(9))
      frames.fire(at: launch.addingTimeInterval(9.1))

      let span = timeToFirstDrawSpans().first
      XCTAssertEqual(span?.startTime, launch.addingTimeInterval(9))
      XCTAssertEqual(span?.endTime, launch.addingTimeInterval(9.1))
    }

    @MainActor
    func testAViewControllerLoadedAfterTheCurrentScreenTimesFromItsLoad() {
      let handler = makeHandler()
      let launch = Date(timeIntervalSince1970: 1_700_000_000)
      let home = StoriesViewController()
      let detail = CommentsViewController()
      handler.onViewDidAppear(home, now: launch)

      handler.onViewDidLoad(detail, now: launch.addingTimeInterval(2))
      handler.onViewWillAppear(detail, now: launch.addingTimeInterval(2.2))
      frames.fire(at: launch.addingTimeInterval(2.3))

      XCTAssertEqual(timeToFirstDrawSpans().first?.startTime, launch.addingTimeInterval(2))
    }

    @MainActor
    func testLoadingDoesNotChangeTheCurrentScreen() {
      let handler = makeHandler()
      let viewController = StoriesViewController()

      handler.onViewDidLoad(viewController)

      XCTAssertNil(tracker.currentScreen)
      XCTAssertNotNil(viewController.screenTrackingState)
    }

    @MainActor
    func testAppearingReportsTheScreenAndItsFirstDraw() {
      let handler = makeHandler()
      let loaded = Date(timeIntervalSince1970: 1_700_000_000)
      let viewController = StoriesViewController()

      handler.onViewDidLoad(viewController, now: loaded)
      handler.onViewWillAppear(viewController)
      frames.fire(at: loaded.addingTimeInterval(0.1))
      handler.onViewDidAppear(viewController, now: loaded.addingTimeInterval(0.4))

      XCTAssertEqual(tracker.currentScreen, "StoriesViewController")
      XCTAssertEqual(navigationEvents().count, 1)

      let span = timeToFirstDrawSpans().first
      guard let span else { return XCTFail("expected a time_to_first_draw span") }
      XCTAssertEqual(span.startTime, loaded)
      // The first frame, not viewDidAppear, which waits for the transition animation.
      XCTAssertEqual(span.endTime, loaded.addingTimeInterval(0.1))
      XCTAssertEqual(ScreenTestFixtures.string(span.attributes[SemanticConventions.App.screenName.rawValue]),
                     "StoriesViewController")
      XCTAssertEqual(ScreenTestFixtures.string(span.attributes[FederatedSemanticConventions.App.screenType.rawValue]), "uikit")
    }

    @MainActor
    func testAppearingAgainReportsNoSecondSpan() {
      let handler = makeHandler()
      let viewController = StoriesViewController()
      handler.onViewDidLoad(viewController)
      handler.onViewWillAppear(viewController)
      frames.fire(at: Date())
      handler.onViewDidAppear(viewController)
      tracker.setCurrent(screen: "Comments", type: .uikit)
      handler.onViewWillAppear(viewController)
      frames.fire(at: Date())
      handler.onViewDidAppear(viewController)

      XCTAssertEqual(timeToFirstDrawSpans().count, 1)
      // Going back to the screen is still a navigation.
      XCTAssertEqual(navigationEvents().count, 3)
      XCTAssertEqual(tracker.currentScreen, "StoriesViewController")
    }

    @MainActor
    func testAScreenLoadedBeforeInstallStillReportsTheNavigation() {
      let handler = makeHandler()
      let viewController = StoriesViewController()

      handler.onViewWillAppear(viewController)
      frames.fire(at: Date())
      handler.onViewDidAppear(viewController)

      XCTAssertEqual(tracker.currentScreen, "StoriesViewController")
      XCTAssertEqual(navigationEvents().count, 1)
      XCTAssertTrue(timeToFirstDrawSpans().isEmpty)
    }

    @MainActor
    func testAViewControllerThatOptsOutReportsNothing() {
      let handler = makeHandler()
      let viewController = SilentViewController()

      handler.onViewDidLoad(viewController)
      handler.onViewWillAppear(viewController)
      frames.fire(at: Date())
      handler.onViewDidAppear(viewController)

      XCTAssertNil(tracker.currentScreen)
      XCTAssertTrue(navigationEvents().isEmpty)
      XCTAssertTrue(timeToFirstDrawSpans().isEmpty)
    }

    @MainActor
    func testTimingCanBeTurnedOffWithoutLosingTheScreen() {
      // The tracker owns this, so turning it off reaches SwiftUI screens too.
      tracker = ScreenTestFixtures.makeTracker(configuration: .init(recordsTimeToFirstDraw: false))
      let handler = makeHandler()
      let viewController = StoriesViewController()

      handler.onViewDidLoad(viewController)
      handler.onViewWillAppear(viewController)
      XCTAssertEqual(frames.pendingCount, 0)
      frames.fire(at: Date())
      handler.onViewDidAppear(viewController)

      XCTAssertEqual(tracker.currentScreen, "StoriesViewController")
      XCTAssertNil(viewController.screenTrackingState)
      XCTAssertTrue(timeToFirstDrawSpans().isEmpty)
    }

    @MainActor
    func testNoSpanUntilTheFirstFrameIsDisplayed() {
      let handler = makeHandler()
      let viewController = StoriesViewController()

      handler.onViewDidLoad(viewController)
      handler.onViewWillAppear(viewController)

      XCTAssertTrue(timeToFirstDrawSpans().isEmpty)
      XCTAssertEqual(frames.pendingCount, 1)
    }

    @MainActor
    func testAppearingTwiceBeforeTheFrameStartsOneRead() {
      let handler = makeHandler()
      let viewController = StoriesViewController()

      handler.onViewDidLoad(viewController)
      handler.onViewWillAppear(viewController)
      handler.onViewWillAppear(viewController)

      XCTAssertEqual(frames.pendingCount, 1)
    }

    @MainActor
    func testEnteringTheBackgroundCancelsAPendingDraw() {
      let handler = makeHandler()
      let viewController = StoriesViewController()

      handler.onViewDidLoad(viewController)
      handler.onViewWillAppear(viewController)
      notificationCenter.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
      frames.fire(at: Date())

      XCTAssertEqual(frames.cancelledCount, 1)
      XCTAssertTrue(timeToFirstDrawSpans().isEmpty)
    }

    @MainActor
    func testAScreenThatDisappearsBeforeItsFirstDrawRecordsNoSpan() {
      let handler = makeHandler()
      let viewController = StoriesViewController()

      handler.onViewDidLoad(viewController)
      handler.onViewWillAppear(viewController)
      handler.onViewDidDisappear(viewController)
      frames.fire(at: Date())

      XCTAssertEqual(frames.cancelledCount, 1)
      XCTAssertTrue(timeToFirstDrawSpans().isEmpty)
    }

    @MainActor
    func testADisappearanceAfterTheFirstDrawCancelsNothing() {
      let handler = makeHandler()
      let viewController = StoriesViewController()

      handler.onViewDidLoad(viewController)
      handler.onViewWillAppear(viewController)
      frames.fire(at: Date())
      handler.onViewDidDisappear(viewController)

      XCTAssertEqual(frames.cancelledCount, 0)
      XCTAssertEqual(timeToFirstDrawSpans().count, 1)
    }

    @MainActor
    func testAScreenBackgroundedBeforeItsFirstDrawRecordsNoSpan() {
      let handler = makeHandler()
      let loaded = Date(timeIntervalSince1970: 1_700_000_000)
      let viewController = StoriesViewController()

      handler.onViewDidLoad(viewController, now: loaded)
      handler.onViewWillAppear(viewController)
      notificationCenter.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
      handler.onViewWillAppear(viewController)
      frames.fire(at: loaded.addingTimeInterval(300))

      XCTAssertEqual(frames.cancelledCount, 1)
      XCTAssertEqual(frames.pendingCount, 0)
      XCTAssertTrue(timeToFirstDrawSpans().isEmpty)
    }

    // MARK: - Navigation type

    @MainActor
    func testAContainerCallLabelsTheScreenItLeadsTo() {
      let handler = makeHandler()
      let comments = CommentsViewController()

      handler.recordNavigation(.push, target: comments, in: nil)
      handler.onViewDidAppear(comments)

      XCTAssertEqual(navigationTypes(), ["push"])
    }

    @MainActor
    func testATargetThatContainsTheScreenLabelsIt() {
      let handler = makeHandler()
      let comments = CommentsViewController()
      let flow = UINavigationController(rootViewController: comments)

      handler.recordNavigation(.modal, target: flow, in: nil)
      handler.onViewDidAppear(comments)

      XCTAssertEqual(navigationTypes(), ["modal"])
    }

    @MainActor
    func testACallForAnotherScreenLeavesThisOneUnlabelled() {
      let handler = makeHandler()
      tracker.setCurrent(screen: "Settings", type: .swiftui)

      handler.recordNavigation(.push, target: CommentsViewController(), in: nil)
      handler.onViewDidAppear(StoriesViewController())

      XCTAssertEqual(navigationTypes(), ["initial", nil])
    }

    @MainActor
    func testACancelledTransitionLeavesNoLabel() throws {
      let handler = makeHandler()
      let stories = StoriesViewController()

      tracker.setCurrent(screen: "Settings", type: .swiftui)
      let pending = handler.recordNavigation(.pop, target: stories, in: nil)
      handler.discard(try XCTUnwrap(pending))
      handler.onViewDidAppear(stories)

      XCTAssertEqual(navigationTypes(), ["initial", nil])
    }

    @MainActor
    func testEachCallLabelsOneAppearance() {
      let handler = makeHandler()
      let stories = StoriesViewController()
      let comments = CommentsViewController()

      handler.recordNavigation(.push, target: comments, in: nil)
      handler.onViewDidAppear(stories)
      handler.onViewDidAppear(comments)
      handler.onViewDidAppear(stories)

      XCTAssertEqual(navigationTypes(), ["initial", "push", nil])
    }

    @MainActor
    func testTheCurrentScreenAppearingAgainReportsNothing() {
      // A cancelled interactive pop or swipe-down calls viewDidAppear again on the screen the user
      // never left.
      let handler = makeHandler()
      let comments = CommentsViewController()

      handler.onViewDidAppear(comments)
      handler.onViewDidAppear(comments)

      XCTAssertEqual(navigationEvents().count, 1)
    }

    @MainActor
    func testASecondInstanceOfTheCurrentScreenIsStillANavigation() {
      let handler = makeHandler()
      let first = CommentsViewController()
      let second = CommentsViewController()

      handler.onViewDidAppear(first)
      handler.recordNavigation(.push, target: second, in: nil)
      handler.onViewDidAppear(second)

      XCTAssertEqual(navigationTypes(), ["initial", "push"])
      XCTAssertEqual(ScreenTestFixtures.string(navigationEvents().last?.attributes[FederatedSemanticConventions.App.screenPreviousName.rawValue]),
                     "CommentsViewController")
    }

    @MainActor
    func testACallOnAContainerOffScreenIsIgnored() {
      // A container builds its first stack before it is in a window; that is set-up, not
      // navigation.
      let handler = makeHandler()

      XCTAssertNil(handler.recordNavigation(.push, target: CommentsViewController(), in: UINavigationController()))
    }

    @MainActor
    func testTurningNavigationOffEmitsNoEventButKeepsTheScreen() {
      tracker = ScreenTestFixtures.makeTracker(configuration: .init(recordsNavigation: false))
      let handler = makeHandler()
      let comments = CommentsViewController()

      XCTAssertNil(handler.recordNavigation(.push, target: comments, in: nil))
      handler.onViewDidAppear(comments)

      XCTAssertTrue(navigationEvents().isEmpty)
      XCTAssertEqual(tracker.currentScreen, "CommentsViewController")
    }

    @MainActor
    func testSettingTheStackClassifiesTheChange() {
      let root = StoriesViewController()
      let middle = CommentsViewController()
      let top = CommentsViewController()
      let other = CommentsViewController()

      XCTAssertEqual(ViewControllerScreenHandler.navigation(replacing: [root], with: [root, middle]), .push)
      XCTAssertEqual(ViewControllerScreenHandler.navigation(replacing: [root, middle], with: [root]), .pop)
      XCTAssertEqual(ViewControllerScreenHandler.navigation(replacing: [root, middle, top], with: [root]), .popTo)
      XCTAssertEqual(ViewControllerScreenHandler.navigation(replacing: [root, middle], with: [root, other]), .replace)
      XCTAssertEqual(ViewControllerScreenHandler.navigation(replacing: [root, middle], with: [other]), .reset)
      XCTAssertNil(ViewControllerScreenHandler.navigation(replacing: [root, middle], with: [other, middle]))
      XCTAssertNil(ViewControllerScreenHandler.navigation(replacing: [root], with: []))
    }

    @MainActor
    func testPoppingLevelsClassifiesTheChange() {
      XCTAssertNil(ViewControllerScreenHandler.navigation(poppingLevels: 0))
      XCTAssertEqual(ViewControllerScreenHandler.navigation(poppingLevels: 1), .pop)
      XCTAssertEqual(ViewControllerScreenHandler.navigation(poppingLevels: 3), .popTo)
    }

    @MainActor
    func testADismissedSheetReturnsToItsPresenterWithoutAnAppearance() {
      // A page sheet leaves its presenter visible, so UIKit calls no viewDidAppear on it.
      let handler = makeHandler()
      let home = StoriesViewController()
      let sheet = CommentsViewController()
      sheet.modalPresentationStyle = .overFullScreen
      handler.onViewDidAppear(home)

      handler.recordPresentation(of: sheet, by: home)
      handler.recordNavigation(.modal, target: sheet, in: nil)
      handler.onViewDidAppear(sheet)
      handler.onViewDidDisappear(sheet)

      XCTAssertEqual(navigationTypes(), ["initial", "modal", "dismiss"])
      XCTAssertEqual(tracker.currentScreen, "StoriesViewController")
    }

    @MainActor
    func testAScreenKeptAliveAfterItsDismissalIsNotDismissedAgain() {
      // A presentation that keeps its presenter on screen, so the dismissal settles at once. The
      // default style is a sheet on iOS and full screen on tvOS.
      let handler = makeHandler()
      let home = StoriesViewController()
      let sheet = CommentsViewController()
      sheet.modalPresentationStyle = .overFullScreen
      handler.onViewDidAppear(home)
      handler.recordPresentation(of: sheet, by: home)
      handler.recordNavigation(.modal, target: sheet, in: nil)
      handler.onViewDidAppear(sheet)
      handler.onViewDidDisappear(sheet)

      // The same instance is shown again without a new presentation, then covered.
      handler.recordNavigation(.push, target: sheet, in: nil)
      handler.onViewDidAppear(sheet)
      handler.onViewDidDisappear(sheet)

      XCTAssertEqual(navigationTypes(), ["initial", "modal", "dismiss", "push"])
      XCTAssertEqual(tracker.currentScreen, "CommentsViewController")
    }

    @MainActor
    func testAScreenKeptAliveInADismissedUntrackedContainerIsNotDismissedAgain() {
      // A navigation controller presented with a SwiftUI screen; neither is a tracked screen.
      // UIKit calls viewDidDisappear on the container before its child.
      let handler = makeHandler()
      let home = StoriesViewController()
      let hosting = DemoHostingController()
      let flow = UINavigationController(rootViewController: hosting)
      flow.modalPresentationStyle = .overFullScreen
      handler.onViewDidAppear(home)
      handler.recordPresentation(of: flow, by: home)
      handler.onViewDidAppear(hosting)
      handler.onViewDidDisappear(flow)
      handler.onViewDidDisappear(hosting)

      // The same container is shown again without a new presentation, a screen is pushed onto
      // it, then covered.
      let comments = CommentsViewController()
      flow.setViewControllers([hosting, comments], animated: false)
      handler.recordNavigation(.push, target: comments, in: nil)
      handler.onViewDidAppear(comments)
      handler.onViewDidDisappear(comments)

      XCTAssertEqual(navigationTypes(), ["initial", "push"])
      XCTAssertEqual(tracker.currentScreen, "CommentsViewController")
    }

    @MainActor
    func testAPushOverAPresentedScreenReportsOnlyThePushedScreen() {
      // UIKit calls viewDidDisappear on the covered screen before viewDidAppear on the pushed one,
      // while the SwiftUI presenter underneath stays visible.
      let handler = makeHandler()
      let settings = ScreenTraceState()
      let list = StoriesViewController()
      let detail = CommentsViewController()
      appear(settings, "Settings")
      handler.recordNavigation(.modal, target: list, in: nil)
      handler.onViewDidAppear(list)

      handler.recordNavigation(.push, target: detail, in: nil)
      handler.onViewDidDisappear(list)
      handler.onViewDidAppear(detail)

      XCTAssertEqual(navigationTypes(), ["initial", "modal", "push"])
      XCTAssertEqual(tracker.currentScreen, "CommentsViewController")
    }

    @MainActor
    func testASwitchToASwiftUITabLabelsItsScreen() {
      let handler = makeHandler()
      let home = StoriesViewController()
      let settingsTab = UINavigationController(rootViewController: DemoHostingController())
      let settings = ScreenTraceState()
      handler.onViewDidAppear(home)

      handler.recordNavigation(.switch, target: settingsTab, in: nil)
      handler.onViewDidDisappear(home)
      appear(settings, "Settings")

      XCTAssertEqual(navigationTypes(), ["initial", "switch"])
      XCTAssertEqual(tracker.currentScreen, "Settings")
    }

    @MainActor
    func testAFullScreenDismissalWaitsForThePresenterToAppear() {
      let handler = makeHandler()
      let home = StoriesViewController()
      let cover = CommentsViewController()
      cover.modalPresentationStyle = .fullScreen
      handler.onViewDidAppear(home)
      handler.recordPresentation(of: cover, by: home)
      handler.recordNavigation(.modal, target: cover, in: nil)
      handler.onViewDidAppear(cover)

      handler.onViewDidDisappear(cover)
      XCTAssertEqual(navigationTypes(), ["initial", "modal"])
      handler.onViewDidAppear(home)

      XCTAssertEqual(navigationTypes(), ["initial", "modal", "dismiss"])
      XCTAssertEqual(tracker.currentScreen, "StoriesViewController")
    }

    @MainActor
    func testADismissedPresentationReturnsToTheScreenBeforeIt() {
      // An unanimated dismissal can finish before viewDidDisappear, and a SwiftUI presenter gets
      // no callback, so the screen recorded at presentation is where the dismissal returns.
      let handler = makeHandler()
      tracker.setCurrent(screen: "Settings", type: .swiftui)
      let login = CommentsViewController()
      let flow = UINavigationController(rootViewController: login)
      flow.modalPresentationStyle = .overFullScreen

      handler.recordPresentation(of: flow, by: UIViewController())
      handler.recordNavigation(.modal, target: flow, in: nil)
      handler.onViewDidAppear(login)
      handler.onViewDidDisappear(login)

      XCTAssertEqual(navigationTypes(), ["initial", "modal", "dismiss"])
      XCTAssertEqual(tracker.currentScreen, "Settings")
      XCTAssertEqual(tracker.currentScreenType, .swiftui)
      XCTAssertEqual(ScreenTestFixtures.string(navigationEvents().last?.attributes[FederatedSemanticConventions.App.screenType.rawValue]),
                     "swiftui")
    }

    @MainActor
    func testADismissedPresentationWhoseContainerDisappearsFirstReturnsToTheScreenBeforeIt() {
      // The same unanimated dismissal, with UIKit's order: the container's viewDidDisappear runs
      // before its child's, and neither still shows the dismissal.
      let handler = makeHandler()
      tracker.setCurrent(screen: "Settings", type: .swiftui)
      let login = CommentsViewController()
      let flow = UINavigationController(rootViewController: login)
      flow.modalPresentationStyle = .overFullScreen

      handler.recordPresentation(of: flow, by: UIViewController())
      handler.recordNavigation(.modal, target: flow, in: nil)
      handler.onViewDidAppear(login)
      handler.onViewDidDisappear(flow)
      handler.onViewDidDisappear(login)

      XCTAssertEqual(navigationTypes(), ["initial", "modal", "dismiss"])
      XCTAssertEqual(tracker.currentScreen, "Settings")
    }

    @MainActor
    func testADismissedPresentationShowingTwoScreensRemovesBoth() {
      // An unanimated dismissal of a container with two screens on the stack, such as a split
      // view's columns.
      let handler = makeHandler()
      tracker.setCurrent(screen: "Settings", type: .swiftui)
      let list = StoriesViewController()
      let detail = CommentsViewController()
      let container = UITabBarController()
      container.viewControllers = [list, detail]
      container.modalPresentationStyle = .overFullScreen

      handler.recordPresentation(of: container, by: UIViewController())
      handler.recordNavigation(.modal, target: container, in: nil)
      handler.onViewDidAppear(list)
      handler.onViewDidAppear(detail)
      handler.onViewDidDisappear(container)
      handler.onViewDidDisappear(list)
      handler.onViewDidDisappear(detail)

      XCTAssertEqual(navigationTypes().filter { $0 == "dismiss" }.count, 1)
      XCTAssertEqual(navigationTypes().last, "dismiss")
      XCTAssertEqual(tracker.currentScreen, "Settings")
    }

    @MainActor
    func testAScreenInADismissedContainerAddedToAnotherIsNotDismissed() {
      let handler = makeHandler()
      let home = StoriesViewController()
      let hosting = DemoHostingController()
      let flow = UINavigationController(rootViewController: hosting)
      flow.modalPresentationStyle = .overFullScreen
      handler.onViewDidAppear(home)
      handler.recordPresentation(of: flow, by: home)
      handler.onViewDidAppear(hosting)
      handler.onViewDidDisappear(flow)
      handler.onViewDidDisappear(hosting)

      // The kept-alive container becomes a child of another, and a screen moves into it, with
      // no appearance callbacks for either.
      let root = RootViewController()
      let login = NamedViewController()
      handler.onViewDidAppear(login)
      root.addChild(flow)
      flow.setViewControllers([login], animated: false)
      handler.onViewDidDisappear(login)

      XCTAssertFalse(navigationTypes().contains("dismiss"))
      XCTAssertEqual(tracker.currentScreen, "Login")
    }

    @MainActor
    func testDismissingASwiftUISheetPresentedByUIKitReturnsToThePresenter() {
      let handler = makeHandler()
      let home = StoriesViewController()
      let sheet = DemoHostingController()
      var promo: ScreenTraceState? = ScreenTraceState()
      handler.onViewDidAppear(home)

      handler.recordPresentation(of: sheet, by: home)
      appear(promo!, "Promo")
      handler.onViewDidDisappear(sheet)
      disappear(promo!)
      promo = nil
      runScheduled()

      XCTAssertEqual(navigationTypes(), ["initial", "modal", "dismiss"])
      XCTAssertEqual(tracker.currentScreen, "StoriesViewController")
      XCTAssertEqual(tracker.currentScreenType, .uikit)
    }

    @MainActor
    func testDismissingASheetSwiftUIPresentedOverItsOwnScreenIsLeftToSwiftUI() {
      // Both front ends see the dismissal; the stack reports it once.
      let handler = makeHandler()
      let settings = ScreenTraceState()
      var sessionConfig: ScreenTraceState? = ScreenTraceState()
      let sheet = DemoHostingController()
      appear(settings, "Settings")

      handler.recordPresentation(of: sheet, by: UIViewController())
      appear(sessionConfig!, "Session Config")
      handler.onViewDidDisappear(sheet)
      disappear(sessionConfig!)
      sessionConfig = nil
      runScheduled()

      XCTAssertEqual(navigationTypes(), ["initial", "modal", "dismiss"])
      XCTAssertEqual(tracker.currentScreen, "Settings")
    }

    @MainActor
    func testDismissingAnUntrackedPresentationThatChangedNothingReportsNothing() {
      let handler = makeHandler()
      let home = StoriesViewController()
      let alert = UIViewController()
      handler.onViewDidAppear(home)

      handler.recordPresentation(of: alert, by: home)
      handler.onViewDidDisappear(alert)

      XCTAssertEqual(navigationEvents().count, 1)
      XCTAssertEqual(tracker.currentScreen, "StoriesViewController")
    }

    @MainActor
    func testAScreenThatDisappearsWithoutADismissalReportsNothing() {
      let handler = makeHandler()
      let comments = CommentsViewController()

      handler.onViewDidAppear(comments)
      handler.onViewDidDisappear(comments)

      XCTAssertEqual(navigationEvents().count, 1)
      XCTAssertEqual(tracker.currentScreen, "CommentsViewController")
    }

    @MainActor
    func testAScreenWithNoFlagsAndNoCallHasNoInferredType() {
      XCTAssertNil(ViewControllerScreenHandler.inferredNavigation(for: StoriesViewController()))
    }

    private func appear(_ state: ScreenTraceState, _ screen: String) {
      state.reportAppearance(screen: screen,
                             attributes: [:],
                             screenTracker: tracker,
                             firstFrameReader: nil,
                             schedule: { [unowned self] _, block in scheduled.append(block) })
    }

    private func disappear(_ state: ScreenTraceState) {
      state.reportDisappearance(screenTracker: tracker,
                                schedule: { [unowned self] _, block in scheduled.append(block) })
    }

    private func runScheduled() {
      let blocks = scheduled
      scheduled = []
      blocks.forEach { $0() }
    }

    private func navigationTypes() -> [String?] {
      navigationEvents().map {
        ScreenTestFixtures.string($0.attributes[FederatedSemanticConventions.App.navigationType.rawValue])
      }
    }

    private func navigationEvents() -> [ReadableLogRecord] {
      logs.records.filter { $0.eventName == FederatedSemanticConventions.EventName.appNavigationComplete.rawValue }
    }

    private func timeToFirstDrawSpans() -> [SpanData] {
      spans.spans.filter { $0.name == FederatedSemanticConventions.SpanName.appScreenTimeToFirstDraw.rawValue }
    }
  }
#endif
