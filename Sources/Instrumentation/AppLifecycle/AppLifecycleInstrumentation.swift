/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import OpenTelemetryApi
#if os(iOS) && !targetEnvironment(macCatalyst)
  import UIKit
#endif

/// Emits the OpenTelemetry `device.app.lifecycle` event with `ios.app.state` as the app moves
/// through its UIKit lifecycle: once for the state the app is in when the instrumentation starts,
/// if it is active or in the background, then once for each change.
///
/// The states follow the app-level `UIApplication` notifications, which sum up the app's scenes.
/// A notification that repeats the last state this instance emitted sends nothing. Each event is at least 1 ms after the
/// previous one, so changes posted in the same millisecond, as when the device locks, keep their
/// order. Nothing is emitted in an app
/// extension, or on platforms other than iOS and iPadOS.
///
/// ```swift
/// AppLifecycleInstrumentation.install()
/// ```
public final class AppLifecycleInstrumentation: @unchecked Sendable {
  /// The instrumentation scope of the emitted log records.
  public static let instrumentationScopeName = "io.opentelemetry.app_lifecycle"

  /// The OpenTelemetry event name.
  public static let eventName = "device.app.lifecycle"

  /// The attribute that carries the state.
  public static let stateAttribute = SemanticConventions.Ios.appState.rawValue

  /// An `ios.app.state` value.
  public enum State: String, CaseIterable, Sendable {
    case active
    case inactive
    case foreground
    case background
    case terminate
  }

  nonisolated(unsafe) private static var shared: AppLifecycleInstrumentation?
  private static let sharedLock = NSLock()

  private let notificationCenter: NotificationCenter
  private let notifications: @MainActor @Sendable () -> [(Notification.Name, State)]
  private let launchNotification: @MainActor @Sendable () -> Notification.Name?
  private let readState: @MainActor @Sendable () -> State?
  private let emit: @Sendable (State, Date) -> Void
  private let now: @Sendable () -> Date
  /// Recursive, because each event is emitted with it held: `stop()` then waits for an emission in
  /// progress, and an exporter that calls back into this instrumentation doesn't deadlock.
  private let lock = NSRecursiveLock()
  private var observers: [NSObjectProtocol] = []
  private var isStarting = false
  private var lastState: State?
  private var lastTimestamp: Date?
  private var isStopped = false

  /// Creates an instrumentation that emits through the logger provider registered when each event
  /// is emitted. Call `start()` to begin. An instance starts once: after `stop()`, create a new one.
  /// For the shared instance, call `uninstall()`, then `install()`. A new instance emits its starting
  /// state again, even if it repeats the last state the previous one emitted.
  public convenience init() {
    self.init(
      notificationCenter: .default,
      notifications: { Self.isAppExtension ? [] : Self.notifications },
      launchNotification: { Self.isAppExtension ? nil : Self.launchNotification },
      readState: { Self.readApplicationState() },
      emit: { state, time in Self.emitEvent(state, at: time) }
    )
  }

  init(notificationCenter: NotificationCenter,
       notifications: @escaping @MainActor @Sendable () -> [(Notification.Name, State)],
       launchNotification: @escaping @MainActor @Sendable () -> Notification.Name? = { nil },
       readState: @escaping @MainActor @Sendable () -> State?,
       emit: @escaping @Sendable (State, Date) -> Void,
       now: @escaping @Sendable () -> Date = { Date() }) {
    self.notificationCenter = notificationCenter
    self.notifications = notifications
    self.launchNotification = launchNotification
    self.readState = readState
    self.emit = emit
    self.now = now
  }

  deinit {
    stop()
  }

  /// Starts a shared instrumentation for the process. Calling it again does nothing.
  public static func install() {
    let instrumentation: AppLifecycleInstrumentation? = sharedLock.withLock {
      guard shared == nil else { return nil }
      let created = AppLifecycleInstrumentation()
      shared = created
      return created
    }
    instrumentation?.start()
  }

  /// Stops the shared instrumentation, if one was installed.
  public static func uninstall() {
    let instrumentation = sharedLock.withLock {
      defer { shared = nil }
      return shared
    }
    instrumentation?.stop()
  }

  /// Observes the lifecycle notifications and emits the starting state. The observers are added
  /// and the state is read in one step on the main thread, where UIKit posts the notifications, so
  /// no change falls between them. Calling it again, including after `stop()`, does nothing.
  public func start() {
    let isFirstStart: Bool = lock.withLock {
      defer { isStarting = true }
      return !isStarting
    }
    guard isFirstStart else { return }
    if Thread.isMainThread {
      MainActor.assumeIsolated { observe() }
    } else {
      DispatchQueue.main.async { [weak self] in self?.observe() }
    }
  }

  /// Removes the observers. Nothing is emitted once it returns: an event being emitted on another
  /// thread finishes first. The instance can't be started again.
  public func stop() {
    let removed: [NSObjectProtocol] = lock.withLock {
      isStopped = true
      defer { observers = [] }
      return observers
    }
    removed.forEach(notificationCenter.removeObserver)
  }

  /// An app can start the instrumentation before `UIApplication.shared` exists, for example in a
  /// SwiftUI `App` initializer. The starting state is then read once the app has finished launching.
  @MainActor
  private func observe() {
    let changes = notifications()
    guard !changes.isEmpty else { return }
    var added = changes.map { name, state in
      notificationCenter.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
        guard let self else { return }
        self.record(state, at: self.now())
      }
    }
    if let launch = launchNotification() {
      added.append(notificationCenter.addObserver(forName: launch, object: nil, queue: nil) { [weak self] _ in
        guard let self else { return }
        MainActor.assumeIsolated {
          if let state = self.readState() { self.recordStartingState(state, at: self.now()) }
        }
      })
    }
    let wasStopped = lock.withLock {
      if !isStopped { observers += added }
      return isStopped
    }
    if wasStopped {
      added.forEach(notificationCenter.removeObserver)
      return
    }
    if let initial = readState() { recordStartingState(initial, at: now()) }
  }

  /// Emits the starting state, unless a change has already been emitted.
  private func recordStartingState(_ state: State, at time: Date) {
    lock.withLock {
      guard !isStopped, lastState == nil else { return }
      lastState = state
      emit(state, nextTimestamp(time))
    }
  }

  /// Emits `state` unless it repeats the last state this instance emitted.
  func record(_ state: State, at time: Date) {
    lock.withLock {
      guard !isStopped, state != lastState else { return }
      lastState = state
      emit(state, nextTimestamp(time))
    }
  }

  /// `time`, or 1 ms after the previous event if that is later. Called with `lock` held.
  private func nextTimestamp(_ time: Date) -> Date {
    var timestamp = time
    if let last = lastTimestamp, timestamp < last.addingTimeInterval(0.001) {
      timestamp = last.addingTimeInterval(0.001)
    }
    lastTimestamp = timestamp
    return timestamp
  }

  /// An app extension has no app lifecycle of its own, so nothing is observed in one.
  static var isAppExtension: Bool {
    Bundle.main.bundleURL.pathExtension == "appex"
  }

  /// Emits one `device.app.lifecycle` event through the logger provider registered at this moment.
  static func emitEvent(_ state: State, at timestamp: Date) {
    OpenTelemetry.instance.loggerProvider
      .get(instrumentationScopeName: instrumentationScopeName)
      .logRecordBuilder()
      .setEventName(eventName)
      .setTimestamp(timestamp)
      .setAttributes([stateAttribute: .string(state.rawValue)])
      .emit()
  }

  #if os(iOS) && !targetEnvironment(macCatalyst)
    /// The five notifications OpenTelemetry associates with `ios.app.state`.
    @MainActor static let notifications: [(Notification.Name, State)] = [
      (UIApplication.didBecomeActiveNotification, .active),
      (UIApplication.willResignActiveNotification, .inactive),
      (UIApplication.willEnterForegroundNotification, .foreground),
      (UIApplication.didEnterBackgroundNotification, .background),
      (UIApplication.willTerminateNotification, .terminate)
    ]

    @MainActor static let launchNotification: Notification.Name? = UIApplication.didFinishLaunchingNotification

    /// The starting state from `applicationState`, or nil before the app exists or in an app
    /// extension. `UIApplication.shared` is unavailable in extensions, so it is looked up
    /// dynamically.
    @MainActor
    static func readApplicationState() -> State? {
      guard !isAppExtension,
            let application = UIApplication.value(forKeyPath: #keyPath(UIApplication.shared)) as? UIApplication else {
        return nil
      }
      return startingState(for: application.applicationState)
    }

    /// `.inactive` gives none: `inactive` is the `willResignActive` value, and an app without scenes
    /// is inactive at launch until it first becomes active. Its first event is then the next change,
    /// usually `active`. A scene-based app, including every SwiftUI app, reads `.background` at launch.
    static func startingState(for applicationState: UIApplication.State) -> State? {
      switch applicationState {
      case .active: return .active
      case .background: return .background
      case .inactive: return nil
      @unknown default: return nil
      }
    }
  #else
    @MainActor static let notifications: [(Notification.Name, State)] = []
    @MainActor static let launchNotification: Notification.Name? = nil

    @MainActor
    static func readApplicationState() -> State? {
      nil
    }
  #endif
}
