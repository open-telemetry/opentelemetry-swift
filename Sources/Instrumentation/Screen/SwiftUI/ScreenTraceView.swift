/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

#if canImport(SwiftUI)
  import Combine
  import Foundation
  import InstrumentationCommon
  import OpenTelemetryApi
  import SwiftUI
  #if canImport(UIKit) && !os(watchOS)
    import UIKit
  #endif

  /// What the instrumentation remembers about one SwiftUI view identity, and what it does when
  /// that view appears.
  ///
  /// A class, so `onAppear` can start the first draw without invalidating the view the way a
  /// mutated value in `@State` would. It also holds the reporting itself, which lets the tests
  /// exercise it without rendering anything.
  final class ScreenTraceState: @unchecked Sendable {
    /// How long after an `onDisappear` to look for freed states. A main-loop turn is not enough:
    /// the state can outlive the callback by a few milliseconds.
    static let removalCheckDelay: TimeInterval = 0.1

    /// How long a returning screen waits for the screen above it to leave before the tracker
    /// checks again whether that screen is gone. SwiftUI reports the returning screen about half a
    /// second before the one above it disappears. The check only drops a screen whose state was
    /// freed without an `onDisappear`; an interactive pop the user is still dragging, or has
    /// cancelled, leaves the current screen in place, however long it takes.
    static let revealFallbackDelay: TimeInterval = 1.0

    /// Runs `block` on the main queue after `delay`.
    static func scheduleOnMainQueue(_ delay: TimeInterval, _ block: @escaping @Sendable () -> Void) {
      DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: block)
    }

    /// When the `ScreenTraceView` value SwiftUI kept for this identity was built, which starts the
    /// time to first draw. `@State` builds a new instance with every view value, and SwiftUI keeps
    /// the one from the value it inserts, so later rebuilds do not move this.
    let loadTime: Date
    private var hasAppeared = false
    private var didStartFirstDraw = false
    private var pendingDraw: FirstFrameRead?

    init(loadTime: Date = Date()) {
      self.loadTime = loadTime
    }

    /// SwiftUI can free a removed view's state without calling `onDisappear`. A display link
    /// pauses in the background, so a read left running would hold its completion until the app
    /// came back.
    deinit {
      pendingDraw?.cancel()
    }

    /// The reader that ends the span, or `nil` where no display link exists, which ends it at
    /// `onAppear` instead.
    static var defaultFirstFrameReader: FirstFrameReader? {
      #if canImport(UIKit) && !os(watchOS)
        DisplayLinkFirstFrameReader()
      #else
        nil
      #endif
    }

    /// Reports the screen to the tracker's stack, then waits for its first draw.
    ///
    /// SwiftUI can call `onAppear` again for the same identity, so the span is reported once
    /// while the screen change is not: coming back to a screen is a navigation. A returning screen
    /// waits behind the SwiftUI screens above it until they leave. `onAppear` completes before
    /// the first rendered frame, so the span ends at the next frame displayed.
    func reportAppearance(screen: String,
                          attributes: [String: AttributeValue],
                          now: Date = Date(),
                          screenTracker: ScreenTracker? = nil,
                          firstFrameReader: FirstFrameReader? = ScreenTraceState.defaultFirstFrameReader,
                          schedule: (TimeInterval, @escaping @Sendable () -> Void) -> Void = ScreenTraceState.scheduleOnMainQueue) {
      let tracker = screenTracker ?? ScreenTrackerProvider.getInstance()
      let loadTime = tracker.firstDrawStart(loadTime: loadTime, shownTime: now)
      // The tracker labels the first screen of the process `initial`.
      let isNew = !hasAppeared && tracker.currentScreen != nil
      let isWaiting = tracker.appear(self,
                                     screen: screen,
                                     type: .swiftui,
                                     navigation: isNew ? .push : nil,
                                     attributes: attributes,
                                     waitsForCoveringScreens: true,
                                     timestamp: now)
      hasAppeared = true
      if isWaiting {
        schedule(Self.revealFallbackDelay) { tracker.resolve(timestamp: now) }
      }

      guard tracker.recordsTimeToFirstDraw, !didStartFirstDraw else { return }
      didStartFirstDraw = true

      guard let firstFrameReader else {
        tracker.recordTimeToFirstDraw(screen: screen,
                                      type: .swiftui,
                                      loadTime: loadTime,
                                      drawTime: now,
                                      attributes: attributes)
        return
      }

      var isDone = false
      let read = firstFrameReader.readFirstFrame { [weak self] drawTime in
        isDone = true
        // SwiftUI can free a removed view's state without calling `onDisappear`, and the frame
        // no longer shows that screen.
        guard let self else { return }
        pendingDraw = nil
        tracker.recordTimeToFirstDraw(screen: screen,
                                      type: .swiftui,
                                      loadTime: loadTime,
                                      drawTime: drawTime,
                                      attributes: attributes)
      }
      if !isDone {
        pendingDraw = read
      }
    }

    /// Reports to the tracker that the view disappeared, then checks shortly after whether it was
    /// removed or only covered, which may reveal the screen beneath it.
    ///
    /// A covered view keeps its `@State`, so this state stays alive; a removed view's state is
    /// freed in the same moment as its `onDisappear`. The number of screens freed tells a pop
    /// from a pop to an earlier screen.
    ///
    /// A read still waiting for a frame is dropped for good: the frame it would end at no longer
    /// shows this screen, so the screen records no span.
    func reportDisappearance(now: Date = Date(),
                             screenTracker: ScreenTracker? = nil,
                             schedule: (TimeInterval, @escaping @Sendable () -> Void) -> Void = ScreenTraceState.scheduleOnMainQueue) {
      pendingDraw?.cancel()
      pendingDraw = nil
      let tracker = screenTracker ?? ScreenTrackerProvider.getInstance()
      tracker.disappear(self, removed: false, settles: false, timestamp: now)
      schedule(Self.removalCheckDelay) { tracker.resolve(timestamp: now) }
    }

    /// Drops a read still waiting for a frame, for good. A display link pauses in the background,
    /// so a read left running would end at a frame drawn after the user came back, and a read
    /// restarted at the screen's next appearance would count the time in between. The screen
    /// records no span.
    func cancelPendingDraw() {
      pendingDraw?.cancel()
      pendingDraw = nil
    }
  }

  /// Reports its content as a screen: an `app.navigation.complete` event when it becomes the
  /// current screen, and one `app.screen.time_to_first_draw` span measuring from the view's
  /// creation to the first frame that displayed it. Its disappearance can make the screen beneath
  /// it current again, such as when a sheet is dismissed.
  ///
  /// Use the `otelScreen(_:attributes:)` modifier instead unless you need the wrapper form.
  ///
  /// Apply it to a screen, not to a row or a label. Every appearance sets the current screen, so
  /// a view that appears while another screen is on top will take the name over.
  @available(iOS 13, macOS 10.15, tvOS 13, watchOS 6, *)
  public struct ScreenTraceView<Content: SwiftUI.View>: SwiftUI.View {
    @State private var state = ScreenTraceState()

    private let screenName: String
    private let attributes: [String: AttributeValue]
    private let content: () -> Content

    /// - Parameters:
    ///   - screenName: A stable name for the screen, such as `"Settings"`.
    ///   - attributes: Extra attributes for the event and the span.
    ///   - content: The screen.
    public init(_ screenName: String,
                attributes: [String: AttributeValue] = [:],
                @SwiftUI.ViewBuilder content: @escaping () -> Content) {
      self.screenName = screenName
      self.attributes = attributes
      self.content = content
    }

    public var body: some SwiftUI.View {
      content()
        .onAppear {
          state.reportAppearance(screen: screenName, attributes: attributes)
        }
        .onDisappear {
          state.reportDisappearance()
        }
      #if canImport(UIKit) && !os(watchOS)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
          state.cancelPendingDraw()
        }
      #endif
    }
  }
#endif
