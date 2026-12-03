/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

#if canImport(UIKit) && !os(watchOS)
  import UIKit

  /// Lets a view controller name itself, or stay out of the telemetry.
  ///
  /// Without it, a view controller in the configured bundle is tracked under its class name.
  ///
  /// ```swift
  /// final class LoginViewController: UIViewController, ScreenTrackingCustomization {
  ///   var customScreenName: String? { "Login" }
  ///   var tracksScreen: Bool { true }
  /// }
  ///
  /// final class DebugViewController: UIViewController, ScreenTrackingCustomization {
  ///   var customScreenName: String? { nil }
  ///   var tracksScreen: Bool { false }
  /// }
  /// ```
  @MainActor
  public protocol ScreenTrackingCustomization {
    /// The name to report instead of the class name, or `nil` to use the class name.
    ///
    /// It has no default, for the reason `tracksScreen` gives: a subclass's own name would
    /// never be read.
    var customScreenName: String? { get }

    /// Whether to report this view controller at all. Return `false` for a screen that shows
    /// sensitive content, or one that exists only to pass the user along.
    ///
    /// It has no default. A default from a protocol extension is the witness for the class that
    /// adopts the protocol, so a subclass's own `tracksScreen` would never be read and its
    /// opt-out would be lost. Declared on the class, a subclass must `override` it.
    var tracksScreen: Bool { get }
  }
#endif
