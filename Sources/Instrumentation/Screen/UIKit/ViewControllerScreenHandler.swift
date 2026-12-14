/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

#if canImport(UIKit) && !os(watchOS)
  import Foundation
  import InstrumentationCommon
  import OpenTelemetryApi
  import UIKit

  /// What the instrumentation remembers about one view controller instance.
  ///
  /// Per instance, not per class: two windows showing the same screen each measure their own
  /// first draw.
  final class ScreenTrackingState {
    /// When `viewDidLoad` ran, which starts the time to first draw.
    let loadTime: Date
    var didStartFirstDraw = false
    /// The read waiting for this instance's first frame, which its disappearance cancels.
    fileprivate var pendingDraw: PendingDraw?

    init(loadTime: Date) {
      self.loadTime = loadTime
    }
  }

  /// SwiftUI's `UIHostingController` is generic and public API offers no non-generic base to
  /// test against, so a hosting controller is recognised by its class name.
  private let hostingControllerClassName = "UIHostingController"

  /// A first-draw read that has not reported yet.
  private final class PendingDraw {
    var read: FirstFrameRead?
    var isDone = false
  }

  /// A container call waiting for the screen it leads to.
  ///
  /// The call states the kind of navigation, but the screen change it causes arrives later, in
  /// `viewDidAppear(_:)`. Matching by target keeps a call on a container this front end does not
  /// track, such as SwiftUI's, from labelling an unrelated screen.
  final class PendingNavigation {
    let type: NavigationType
    weak var target: UIViewController?

    init(type: NavigationType, target: UIViewController) {
      self.type = type
      self.target = target
    }
  }

  /// A view controller this front end saw presented, held weakly so it keeps nothing alive.
  private final class Presentation {
    weak var viewController: UIViewController?
    /// Whether a disappearance saw it dismissed. Kept until it is shown again, since the screens
    /// it holds may disappear after it does.
    var isDismissed = false

    init(_ viewController: UIViewController) {
      self.viewController = viewController
    }
  }

  /// Turns view controller lifecycle calls into reports to the screen tracker's stack and
  /// `app.screen.time_to_first_draw` spans.
  ///
  /// The swizzled methods do nothing but call in here, so the whole decision — whether to track
  /// the screen, what to call it, what to record — is testable without swizzling anything.
  @MainActor
  final class ViewControllerScreenHandler {
    private let options: ScreenInstrumentationConfiguration.UIKitOptions
    private let screenTracker: ScreenTracker
    private let firstFrameReader: FirstFrameReader
    private var pendingDraws: [ObjectIdentifier: PendingDraw] = [:]
    private var backgroundObserver: NSObjectProtocol?
    private var pendingNavigations: [PendingNavigation] = []
    /// Live presentations, so a dismissal that finished before `viewDidDisappear(_:)` is still
    /// seen as one.
    private var presentations: [Presentation] = []
    /// Whether each class counts as a screen, for classes that do not adopt
    /// `ScreenTrackingCustomization`. The bundle lookup and superclass walk run once per class.
    private var tracksClass: [ObjectIdentifier: Bool] = [:]
    /// Pending calls kept at once. A call whose screen never appears, such as a push onto a
    /// container that is torn down, would otherwise stay forever.
    private static let maxPendingNavigations = 8

    /// - Parameters:
    ///   - firstFrameReader: Reports the frame that first displays a screen.
    ///   - notificationCenter: Where to observe the app entering the background, which cancels
    ///     reads still waiting for a frame.
    init(options: ScreenInstrumentationConfiguration.UIKitOptions,
         screenTracker: ScreenTracker,
         firstFrameReader: FirstFrameReader = DisplayLinkFirstFrameReader(),
         notificationCenter: NotificationCenter = .default) {
      self.options = options
      self.screenTracker = screenTracker
      self.firstFrameReader = firstFrameReader
      backgroundObserver = notificationCenter.addObserver(
        forName: UIApplication.didEnterBackgroundNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.cancelPendingDraws() }
      }
    }

    var recordsTimeToFirstDraw: Bool {
      screenTracker.recordsTimeToFirstDraw
    }

    var recordsNavigation: Bool {
      screenTracker.recordsNavigation
    }

    /// Records when the screen was created, which starts the time to first draw.
    ///
    /// The current screen is not changed here. A view controller can load long before it
    /// appears, and loads without ever appearing, so loading is not evidence that the user is
    /// looking at it.
    func onViewDidLoad(_ viewController: UIViewController, now: Date = Date()) {
      guard recordsTimeToFirstDraw, tracksScreen(viewController) else { return }

      viewController.screenTrackingState = ScreenTrackingState(loadTime: now)
    }

    /// Starts waiting for the frame that first displays the screen.
    ///
    /// UIKit calls `viewWillAppear(_:)` before it configures the transition's animations, in the
    /// same transaction as the first layout, so the next frame displayed is the screen's first.
    func onViewWillAppear(_ viewController: UIViewController, now: Date = Date()) {
      // A view controller that loaded before install() has no state, so it has no load time and
      // no measurable first draw.
      guard recordsTimeToFirstDraw,
            tracksScreen(viewController),
            let state = viewController.screenTrackingState,
            !state.didStartFirstDraw else { return }
      state.didStartFirstDraw = true

      let screen = screenName(viewController)
      let tracker = screenTracker
      let loadTime = tracker.firstDrawStart(loadTime: state.loadTime, shownTime: now)
      let pending = PendingDraw()
      let key = ObjectIdentifier(pending)
      let read = firstFrameReader.readFirstFrame { [weak self, weak state] drawTime in
        pending.isDone = true
        MainActor.assumeIsolated {
          _ = self?.pendingDraws.removeValue(forKey: key)
          state?.pendingDraw = nil
        }
        tracker.recordTimeToFirstDraw(screen: screen,
                                      type: .uikit,
                                      loadTime: loadTime,
                                      drawTime: drawTime)
      }
      guard !pending.isDone else { return }
      pending.read = read
      pendingDraws[key] = pending
      state.pendingDraw = pending
    }

    /// Reports the screen to the stack, with the kind of navigation that brought it when known.
    ///
    /// A view controller that is already current reports nothing, which covers a cancelled
    /// interactive pop or swipe-down: UIKit calls `viewDidAppear(_:)` again on the screen the user
    /// never left.
    func onViewDidAppear(_ viewController: UIViewController, now: Date = Date()) {
      let shown = Self.ancestors(of: viewController)
      presentations.removeAll { entry in entry.isDismissed && shown.contains { $0 === entry.viewController } }
      guard tracksScreen(viewController) else { return }
      // With nothing current yet, leave the type to the tracker, which labels the first screen of
      // the process `initial`.
      let navigation = recordsNavigation
        ? consumeNavigation(leadingTo: viewController)
        ?? (screenTracker.currentScreen == nil ? nil : Self.inferredNavigation(for: viewController))
        : nil
      screenTracker.appear(viewController,
                           screen: screenName(viewController),
                           type: .uikit,
                           navigation: navigation,
                           timestamp: now)
    }

    /// Reports that the screen left: removed when it, or a container holding it, is popped or
    /// dismissed, and only covered otherwise.
    ///
    /// UIKit calls `viewDidDisappear(_:)` on the screen that leaves before `viewDidAppear(_:)` on
    /// the one that replaces it, so the stack waits for that appearance rather than briefly making
    /// a screen underneath current. Dismissing a presentation that kept its presenter on screen,
    /// such as a `.pageSheet`, calls no `viewDidAppear(_:)` on the presenter, so that dismissal
    /// makes the presenter current at once, whichever front end reported it.
    ///
    /// A dismissal shows as `isBeingDismissed` on the presented view controller or a parent. An
    /// unanimated one can finish before `viewDidDisappear(_:)`, so a presentation this front end
    /// saw that has lost its presenter counts as dismissed too.
    ///
    /// A hosting controller this front end does not track holds a SwiftUI screen, which reports
    /// its own disappearance; its dismissal labels the screen that disappearance reveals.
    func onViewDidDisappear(_ viewController: UIViewController, now: Date = Date()) {
      cancelPendingDraw(of: viewController)
      let dismissed = dismissedAncestor(of: viewController)
      if let dismissed {
        for entry in presentations where entry.viewController === dismissed {
          entry.isDismissed = true
        }
      }
      if tracksScreen(viewController) {
        let removed = dismissed != nil || Self.ancestors(of: viewController).contains(where: \.isMovingFromParent)
        screenTracker.disappear(viewController,
                                removed: removed,
                                revealing: dismissed == nil ? nil : .dismiss,
                                settles: dismissed.map(Self.keptItsPresenterOnScreen) ?? false,
                                timestamp: now)
      } else if recordsNavigation, dismissed === viewController, Self.isHostingController(type(of: viewController)) {
        screenTracker.expect(.dismiss, labelsNewScreens: false, now: now)
      }
    }

    /// Whether `presented` left its presenter in the window, so the presenter gets no
    /// `viewDidAppear(_:)` when it is dismissed.
    static func keptItsPresenterOnScreen(_ presented: UIViewController) -> Bool {
      switch presented.modalPresentationStyle {
      case .fullScreen, .currentContext: false
      default: true
      }
    }

    /// The outermost of `viewController` and its parents that is being, or has been, dismissed.
    private func dismissedAncestor(of viewController: UIViewController) -> UIViewController? {
      let chain = Self.ancestors(of: viewController)
      if let dismissing = chain.last(where: \.isBeingDismissed) {
        return dismissing
      }
      return chain.last { candidate in
        candidate.presentingViewController == nil && candidate.parent == nil
          && presentations.contains { $0.viewController === candidate }
      }
    }

    /// Remembers that `presented` went up, and labels the screen it leads to `modal`.
    ///
    /// A hosting controller this front end does not track holds a SwiftUI screen, which reports
    /// itself, so the label waits for the next new screen instead.
    func recordPresentation(of presented: UIViewController, by presenter: UIViewController) {
      presentations.removeAll { $0.viewController == nil || $0.viewController === presented }
      presentations.append(Presentation(presented))
      guard recordsNavigation else { return }
      if !tracksScreen(presented), Self.isHostingController(type(of: presented)) {
        screenTracker.expect(.modal)
      } else {
        recordNavigation(.modal, target: presented, in: presenter)
      }
    }

    // MARK: - Container calls

    /// Remembers that a container call will lead to `target`, unless navigation tracking is off
    /// or the container is not on screen. A container builds its first stack before it is in a
    /// window, and those calls are set-up, not navigation.
    ///
    /// A tab that shows a hosting controller this front end does not track holds a SwiftUI screen,
    /// which reports itself, so a switch to it labels the next screen to change instead.
    @discardableResult
    func recordNavigation(_ type: NavigationType?,
                          target: UIViewController?,
                          in container: UIViewController?) -> PendingNavigation? {
      guard recordsNavigation, let type, let target else { return nil }
      if let container, container.viewIfLoaded?.window == nil { return nil }
      let shown = Self.shownViewController(of: target)
      if type == .switch, !tracksScreen(shown), Self.isHostingController(Swift.type(of: shown)) {
        screenTracker.expect(.switch)
        return nil
      }

      pendingNavigations.removeAll { $0.target == nil }
      if pendingNavigations.count >= Self.maxPendingNavigations {
        pendingNavigations.removeFirst()
      }
      let pending = PendingNavigation(type: type, target: target)
      pendingNavigations.append(pending)
      return pending
    }

    /// Drops `pending` if its transition is cancelled. An interactive pop or swipe-down calls the
    /// container method as the gesture starts, before the user commits.
    func discardIfCancelled(_ pending: PendingNavigation?, coordinator: UIViewControllerTransitionCoordinator?) {
      guard let pending, let coordinator else { return }
      coordinator.animate(alongsideTransition: nil) { [weak self] context in
        guard context.isCancelled else { return }
        MainActor.assumeIsolated { self?.discard(pending) }
      }
    }

    func discard(_ pending: PendingNavigation) {
      pendingNavigations.removeAll { $0 === pending }
    }

    /// Takes the latest pending call whose target is `viewController` or contains it.
    private func consumeNavigation(leadingTo viewController: UIViewController) -> NavigationType? {
      guard let index = pendingNavigations.lastIndex(where: { pending in
        guard let target = pending.target else { return false }
        return Self.ancestors(of: viewController).contains { $0 === target }
      }) else { return nil }
      return pendingNavigations.remove(at: index).type
    }

    // MARK: - Classification

    /// The kind of navigation a screen's own flags show when no container call was seen: a
    /// presentation or a push. A revealed screen carries neither flag, so it gets no type.
    static func inferredNavigation(for viewController: UIViewController) -> NavigationType? {
      let chain = ancestors(of: viewController)
      if chain.contains(where: \.isBeingPresented) { return .modal }
      if chain.contains(where: \.isMovingToParent) { return .push }
      return nil
    }

    /// The kind of navigation `setViewControllers(_:animated:)` makes, from the stack before and
    /// after. `nil` when the top does not change.
    static func navigation(replacing old: [UIViewController], with new: [UIViewController]) -> NavigationType? {
      guard let newTop = new.last, old.last !== newTop else { return nil }
      if new.count > old.count, zip(old, new).allSatisfy({ $0 === $1 }) {
        return .push
      }
      if new.count < old.count, zip(new, old).allSatisfy({ $0 === $1 }) {
        return old.count - new.count == 1 ? .pop : .popTo
      }
      if new.count == old.count, zip(old.dropLast(), new.dropLast()).allSatisfy({ $0 === $1 }) {
        return .replace
      }
      return .reset
    }

    /// The kind of navigation a pop of `levels` screens makes.
    static func navigation(poppingLevels levels: Int) -> NavigationType? {
      switch levels {
      case ..<1: nil
      case 1: .pop
      default: .popTo
      }
    }

    /// The view controller `viewController` shows: the top of a navigation stack or the selected
    /// tab, followed down.
    static func shownViewController(of viewController: UIViewController) -> UIViewController {
      if let navigation = viewController as? UINavigationController, let top = navigation.topViewController {
        return shownViewController(of: top)
      }
      if let tabs = viewController as? UITabBarController, let selected = tabs.selectedViewController {
        return shownViewController(of: selected)
      }
      return viewController
    }

    /// `viewController` and its parents, innermost first.
    static func ancestors(of viewController: UIViewController) -> [UIViewController] {
      var chain: [UIViewController] = []
      var current: UIViewController? = viewController
      while let candidate = current {
        chain.append(candidate)
        current = candidate.parent
      }
      return chain
    }

    /// Drops a read still waiting for `viewController`'s first frame, for good: the frame it
    /// would end at no longer shows that screen, so the screen records no span.
    private func cancelPendingDraw(of viewController: UIViewController) {
      guard let state = viewController.screenTrackingState, let pending = state.pendingDraw else { return }
      state.pendingDraw = nil
      pendingDraws.removeValue(forKey: ObjectIdentifier(pending))
      pending.read?.cancel()
    }

    /// Drops every read still waiting for a frame, for good. A display link pauses in the
    /// background, so a read left running would end at a frame drawn after the user came back,
    /// and a read restarted at the screen's next appearance would count the time in between.
    /// The screen records no span.
    func cancelPendingDraws() {
      let draws = pendingDraws.values
      pendingDraws.removeAll()
      for draw in draws {
        draw.read?.cancel()
      }
    }

    /// Whether to report `viewController` at all.
    ///
    /// A view controller that adopts `ScreenTrackingCustomization` decides for itself. Otherwise
    /// it must be a screen of the app's own:
    /// - Its class comes from the configured bundle itself, not a framework embedded in it, which
    ///   keeps the frameworks' plumbing out of the data.
    /// - It is not a navigation, tab, split or page view controller, including the app's own
    ///   subclasses. The screens inside them are reported instead.
    /// - It is not a SwiftUI hosting controller, unless `tracksHostingControllers` is on, because
    ///   the `.otelScreen` modifier already names what it hosts.
    /// - It is not part of another screen. A child counts only when a container shows it as one of
    ///   its screens. A pane, or the pages of a page view controller placed directly inside a
    ///   screen, such as a carousel, are part of the screen around them. A container's own parent
    ///   does not matter otherwise, so the screens under an app's root container or a SwiftUI root
    ///   still count. A tab bar controller lists every child as a tab, so its children all count.
    ///   A child that is leaving its container still counts, so the stack sees it go.
    /// - It is not in a window above `.normal`, such as a toast or an alert.
    func tracksScreen(_ viewController: UIViewController) -> Bool {
      if let customized = viewController as? ScreenTrackingCustomization {
        return customized.tracksScreen
      }
      guard tracksScreenClass(type(of: viewController)) else { return false }
      if let parent = viewController.parent {
        let isEmbeddedPages = parent is UIPageViewController && parent.parent.map { !Self.isContainer($0) } ?? false
        guard Self.isContainer(parent), !isEmbeddedPages,
              Self.screens(of: parent).contains(viewController) || viewController.isMovingFromParent
        else { return false }
      }
      if let window = viewController.viewIfLoaded?.window, window.windowLevel > .normal {
        return false
      }
      return true
    }

    private func tracksScreenClass(_ viewControllerClass: AnyClass) -> Bool {
      let key = ObjectIdentifier(viewControllerClass)
      if let tracks = tracksClass[key] {
        return tracks
      }
      // A hosting controller's class can live in SwiftUI.framework, such as a plain
      // `UIHostingController<Text>`, so the bundle check would always reject it.
      let isHosting = Self.isHostingController(viewControllerClass)
      let tracks = !(viewControllerClass is UINavigationController.Type)
        && !(viewControllerClass is UITabBarController.Type)
        && !(viewControllerClass is UISplitViewController.Type)
        && !(viewControllerClass is UIPageViewController.Type)
        && (isHosting
          ? options.tracksHostingControllers
          : Bundle(for: viewControllerClass).bundlePath == options.bundle.bundlePath)
      tracksClass[key] = tracks
      return tracks
    }

    /// The view controllers `container` shows as its screens. This can leave out a child the app
    /// added with `addChild(_:)`, such as an overlay on a page view controller.
    static func screens(of container: UIViewController) -> [UIViewController] {
      switch container {
      case let navigation as UINavigationController: navigation.viewControllers
      case let tabs as UITabBarController: tabs.viewControllers ?? []
      case let split as UISplitViewController: split.viewControllers
      case let pages as UIPageViewController: pages.viewControllers ?? []
      default: []
      }
    }

    /// Whether `viewController` holds other screens rather than showing one.
    static func isContainer(_ viewController: UIViewController) -> Bool {
      viewController is UINavigationController
        || viewController is UITabBarController
        || viewController is UISplitViewController
        || viewController is UIPageViewController
    }

    /// The name to report for `viewController`.
    func screenName(_ viewController: UIViewController) -> String {
      if let customized = viewController as? ScreenTrackingCustomization,
         let customName = customized.customScreenName {
        return customName
      }
      return Self.screenName(for: type(of: viewController))
    }

    /// The class name with its module prefix and generic arguments removed.
    ///
    /// `String(describing:)` on a specialized generic gives
    /// `UIHostingController<SettingsView>`, and `NSStringFromClass` gives the mangled
    /// `_TtGC7SwiftUI19UIHostingController...`. Neither reads well on a dashboard, so take the
    /// base name.
    static func screenName(for viewControllerClass: AnyClass) -> String {
      let described = String(describing: viewControllerClass)
      let base = described.prefix { $0 != "<" }
      return base.split(separator: ".").last.map(String.init) ?? String(base)
    }

    /// Whether any class in the chain is a SwiftUI hosting controller.
    static func isHostingController(_ viewControllerClass: AnyClass) -> Bool {
      var current: AnyClass? = viewControllerClass
      while let candidate = current {
        if String(describing: candidate).hasPrefix(hostingControllerClassName) {
          return true
        }
        current = class_getSuperclass(candidate)
      }
      return false
    }
  }
#endif
