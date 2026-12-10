/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation

/// What `ScreenInstrumentation` records. Pass it to `install(configuration:)`; the defaults
/// record every signal and track UIKit screens. Only the first `install` call takes effect.
///
/// The settings stop the instrumentation itself, not only its output: with a signal off, no
/// method is swizzled and no frame is read for it. Calls the app makes itself, to
/// `ScreenTracker.setCurrent(screen:)` and `ScreenTracker.recordTimeToFirstDraw`, always record.
public struct ScreenInstrumentationConfiguration: Sendable {
  /// How UIKit view controllers are tracked.
  public struct UIKitOptions: Sendable {
    /// The bundle a view controller's class must come from to be tracked. Defaults to the main
    /// bundle, which keeps the frameworks' own view controllers out of the data.
    public var bundle: Bundle

    /// Whether to report SwiftUI hosting controllers as UIKit screens. Off by default: the
    /// `.otelScreen` modifier names what a hosting controller hosts, and reporting both gives
    /// one view two screens. Turn it on to see SwiftUI screens without touching the views,
    /// accepting the hosting controller's class name as the screen name.
    ///
    /// Known limit with it off: a UIKit container call that leads to a hosting controller, such
    /// as `setViewControllers(_:animated:)`, a new window root, or presenting or dismissing a
    /// hosting controller inside another container, has no tracked screen to label. The SwiftUI
    /// screen still becomes current, but its `app.navigation.type` can be missing or wrong.
    public var tracksHostingControllers: Bool

    public init(bundle: Bundle = .main, tracksHostingControllers: Bool = false) {
      self.bundle = bundle
      self.tracksHostingControllers = tracksHostingControllers
    }
  }

  /// Whether the UIKit and SwiftUI front ends emit `app.navigation.complete` events. Defaults to
  /// `true`. Off, they still follow the screens, so spans and log records still carry
  /// `app.screen.name`, and UIKit swizzles none of the container methods that only label a
  /// navigation.
  public var recordsNavigation: Bool

  /// Whether the UIKit and SwiftUI front ends record `app.screen.time_to_first_draw` spans.
  /// Defaults to `true`. Off, UIKit swizzles neither `viewDidLoad` nor `viewWillAppear(_:)`, and
  /// neither front end reads a frame.
  public var recordsTimeToFirstDraw: Bool

  /// How UIKit screens are tracked, or `nil` to swizzle nothing. SwiftUI screens and calls to
  /// `ScreenTracker.setCurrent(screen:)` still report. Ignored where UIKit is unavailable.
  public var uiKit: UIKitOptions?

  public init(recordsNavigation: Bool = true,
              recordsTimeToFirstDraw: Bool = true,
              uiKit: UIKitOptions? = UIKitOptions()) {
    self.recordsNavigation = recordsNavigation
    self.recordsTimeToFirstDraw = recordsTimeToFirstDraw
    self.uiKit = uiKit
  }
}
