/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
#if canImport(UIKit) && !os(watchOS)
  import UIKit
#elseif os(watchOS)
  import WatchKit
#elseif canImport(AppKit)
  import AppKit
#endif

/// Whether the app's UI is visible. An app that is visible but inactive or not focused counts as
/// visible.
protocol AppVisibility: Sendable {
  /// Calls `onChange` with the current visibility, then at each change, on the main thread. Nil
  /// means it isn't known, as in an app extension, or before the app has started up on macOS.
  func start(_ onChange: @escaping @MainActor @Sendable (Bool?) -> Void)

  func stop()
}

/// Follows the app's visibility through its platform's notifications: entering the foreground and
/// the background with UIKit and WatchKit, and the occlusion state with AppKit.
final class SystemAppVisibility: AppVisibility, @unchecked Sendable {
  private let lock = NSLock()
  private var observers: [NSObjectProtocol] = []
  private var isStopped = false

  func start(_ onChange: @escaping @MainActor @Sendable (Bool?) -> Void) {
    if Thread.isMainThread {
      MainActor.assumeIsolated { observe(onChange) }
    } else {
      DispatchQueue.main.async { [weak self] in self?.observe(onChange) }
    }
  }

  func stop() {
    let removed: [NSObjectProtocol] = lock.withLock {
      isStopped = true
      defer { observers = [] }
      return observers
    }
    removed.forEach(NotificationCenter.default.removeObserver)
  }

  /// Adds the observers and reads the current visibility in one go on the main thread, where the
  /// notifications are posted, so no change falls between them.
  @MainActor
  private func observe(_ onChange: @escaping @MainActor @Sendable (Bool?) -> Void) {
    let center = NotificationCenter.default
    let added = Self.changes.map { name, visibility in
      center.addObserver(forName: name, object: nil, queue: nil) { _ in
        // Reported at once, so work queued for the visit that ended is dropped before it runs.
        // The system posts these on the main thread; a copy posted on another isn't its.
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated { onChange(visibility ?? Self.readIsVisible()) }
      }
    }
    let wasStopped = lock.withLock {
      if !isStopped { observers += added }
      return isStopped
    }
    if wasStopped {
      added.forEach(center.removeObserver)
      return
    }
    onChange(Self.readIsVisible())
  }

  #if canImport(UIKit) && !os(watchOS)
    /// The app's notifications, which sum up its scenes: it enters the background when its last
    /// scene does. Read again once the app has finished launching: an app without scenes posts no
    /// `willEnterForegroundNotification` on a cold launch, and may start the manager before
    /// `UIApplication.shared` exists.
    @MainActor static let changes: [(Notification.Name, Bool?)] = [
      (UIApplication.willEnterForegroundNotification, true),
      (UIApplication.didEnterBackgroundNotification, false),
      (UIApplication.didFinishLaunchingNotification, nil)
    ]

    @MainActor
    static func readIsVisible() -> Bool? {
      // `UIApplication.shared` is unavailable in app extensions, so look it up dynamically, as
      // AppLaunch does. An extension posts none of these notifications, and its host's state
      // isn't its own.
      guard Bundle.main.bundleURL.pathExtension != "appex",
            let application = UIApplication.value(forKeyPath: #keyPath(UIApplication.shared)) as? UIApplication else {
        return nil
      }
      return application.applicationState != .background
    }

  #elseif os(watchOS)
    /// A single-target watch app and a WatchKit extension post the same notifications, under the
    /// `WKApplication` and the `WKExtension` names.
    @MainActor static let changes: [(Notification.Name, Bool?)] = [
      (WKApplication.willEnterForegroundNotification, true),
      (WKApplication.didEnterBackgroundNotification, false)
    ]

    /// The extension point of a WatchKit extension, the app of a watch app built in two targets.
    private static let watchKitExtensionPoint = "com.apple.watchkit"

    @MainActor
    static func readIsVisible() -> Bool? {
      guard Bundle.main.bundleURL.pathExtension == "appex" else {
        return WKApplication.shared().applicationState != .background
      }
      // Another kind of extension, such as a widget, has no app state of its own.
      let point = (Bundle.main.object(forInfoDictionaryKey: "NSExtension") as? [String: Any])?["NSExtensionPointIdentifier"] as? String
      guard point == watchKitExtensionPoint else { return nil }
      return WKExtension.shared().applicationState != .background
    }

  #elseif canImport(AppKit)
    /// Hidden, minimized and fully covered all count as not visible. Read again once the app has
    /// finished launching, in case the manager started before it existed.
    @MainActor static let changes: [(Notification.Name, Bool?)] = [
      (NSApplication.didFinishLaunchingNotification, nil),
      (NSApplication.didChangeOcclusionStateNotification, nil)
    ]

    @MainActor
    static func readIsVisible() -> Bool? {
      // `NSApp` is nil until the app creates its `NSApplication`, so this doesn't create one.
      let application: NSApplication? = NSApp
      return application?.occlusionState.contains(.visible)
    }

  #else
    @MainActor static let changes: [(Notification.Name, Bool?)] = []

    static func readIsVisible() -> Bool? {
      nil
    }
  #endif
}
