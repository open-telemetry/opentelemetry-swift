/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

import MincoreLaunchInstrumentation
import Crash
import Foundation
import KSCrashFilters
import notify
import OpenTelemetryApi
import OpenTelemetryProtocolExporterHttp
import OpenTelemetrySdk
import ScreenInstrumentation
import Sessions
import SwiftUI
import UIKit
import URLSessionInstrumentation

// Driven by Scripts/run-integration-tests.sh. When the app is launched with
// `--integrationTestMode` it produces a fixed set of telemetry against the local
// mock collector so Tests/IntegrationTests can assert on what was exported.
//
// The runner launches the app several times, each with `--integrationLaunch
// <tag>` and a session config passed as launch arguments, because SessionConfig
// is only read when the SessionManager is created. Keep the names in sync with
// the assertions.
enum IntegrationTestScenario {
  static let launchArgument = "--integrationTestMode"
  static let launchTagArgument = "--integrationLaunch"
  // A launch the system starts in the background gets no launch arguments, so the runner passes
  // its tag in the environment instead.
  static let launchTagEnvironmentVariable = "INTEGRATION_LAUNCH"
  static let sessionTimeoutArgument = "--sessionTimeout"
  static let maxLifetimeArgument = "--maxLifetime"
  static let restorePersistedSessionArgument = "--restorePersistedSession"
  // Optional: which HTTP semantic conventions URLSession instrumentation emits.
  // One of `old` (the instrumentation default), `stable` or `httpDup`.
  static let httpSemanticConventionArgument = "--httpSemanticConvention"
  // Optional for the crash launch: one of `CrashType`'s raw values. Without it the launch calls
  // fatalError with a fixed message.
  static let crashTypeArgument = "--crashType"
  // Optional for the crash-report launch: the KSCrash report style used to format the stored crash.
  // One of `reportStyles`' keys; without it the default style is used.
  static let reportStyleArgument = "--reportStyle"
  static let reportStyles: [String: AppleReportStyle] = [
    "unsymbolicated": .unsymbolicated,
    "partially-symbolicated": .partiallySymbolicated,
    "symbolicated-side-by-side": .symbolicatedSideBySide,
    "symbolicated": .symbolicated,
  ]

  static let scope = "HackerNewsDemo.IntegrationTest"

  static let rootSpanName = "integration.test.root"
  static let childSpanName = "integration.test.child"
  static let completionSpanName = "integration.test.complete"
  static let logBody = "integration test log"
  static let logEventName = "integration.test.event"
  static let attributeKey = "integration.test.attribute"
  static let attributeValue = "hello"
  static let launchAttributeKey = "integration.test.launch"
  static let statusCodes = [200, 404, 500]
  static let secondSessionSpanName = "integration.test.second-session"
  static let heartbeatSpanName = "integration.test.heartbeat"
  static let probeSpanName = "integration.test.probe"
  static let logLimitsScope = "HackerNewsDemo.IntegrationTest.LogLimits"
  static let sessionCreatedAttributeKey = "integration.test.session-created"
  // Exported when a scripted launch stops early, with the reason, so the assertions can say why.
  static let scenarioFailedSpanName = "integration.test.scenario-failed"
  static let failureReasonAttributeKey = "integration.test.failure-reason"
  // Lifecycle markers for the AppStart assertions. Each is a zero-length span at the time of the
  // event: process start, and every scene connection, `willEnterForeground`, `didBecomeActive`
  // and `didEnterBackground`.
  static let processStartSpanName = "integration.test.process-start"
  static let sceneConnectSpanName = "integration.test.scene-will-connect"
  static let foregroundSpanName = "integration.test.will-enter-foreground"
  static let activeSpanName = "integration.test.did-become-active"
  static let backgroundSpanName = "integration.test.did-enter-background"
  // On the process start marker: the role the system gave the process (`task_role_t`), read in
  // `didFinishLaunching`.
  static let taskRoleAttributeKey = "integration.test.task-role"
  // Exported when the runner can drive the app's next step: after an activation's first frame is
  // displayed, while an interrupted activation blocks the main thread, or, for a background launch,
  // once it has started. Numbered by the activations before it, so each is waited for separately.
  static func readySpanName(activations: Int) -> String {
    "integration.test.ready-\(activations)"
  }
  // Long enough for the first frame after an activation to be displayed and its `app.start` span to
  // end.
  static let firstFrameWait: TimeInterval = 2
  // Posted by the runner once it has moved the app to the background, to end an interrupted
  // activation's block of the main thread before its first frame is displayed. Keep in sync with
  // Scripts/run-integration-tests.sh.
  static let interruptionEndNotification = "io.opentelemetry.HackerNewsDemo.interruption-end"
  // How long to block if the runner never posts it.
  static let interruptionLimit: TimeInterval = 60
  // Posted by the runner once it has started the collector in the collector-down launch. Keep in sync
  // with Scripts/run-integration-tests.sh.
  static let collectorUpNotification = "io.opentelemetry.HackerNewsDemo.collector-up"
  // Requested by the collector-down launch once its first export has failed, which the runner
  // watches for in the status server's request log.
  static let exportFailedTarget = "/status/200?step=export-failed"
  static let foregroundLogBody = "integration test foreground log"
  static let backgroundLogBody = "integration test background log"
  static let foregroundLogCount = 3
  static let offlineSpanName = "integration.test.offline"
  static let offlineSpanCount = 3

  // The launches are listed in Tests/IntegrationTests/Shared, which the assertions build too.
  typealias Launch = IntegrationLaunch

  // Default session timeout for the main launch: short enough that the
  // scenario can let the first session expire and observe session.end /
  // session.start with session.previous_id.
  static let sessionTimeout: TimeInterval = 2

  private static let arguments = ProcessInfo.processInfo.arguments

  // Where every request of the scenarios goes. The runner's status server, passed
  // as SIMCTL_CHILD_INTEGRATION_STATUS_BASE_URL; falls back to the collector.
  static var statusBaseURL: URL {
    if let value = ProcessInfo.processInfo.environment["INTEGRATION_STATUS_BASE_URL"],
       let url = URL(string: value) {
      return url
    }
    return TelemetryConfig.collectorBaseURL
  }

  // Where the Hacker News screens load from in integration test mode: the status server's fixtures.
  static var hackerNewsBaseURL: URL? {
    isEnabled ? URL(string: IntegrationRoutes.hackerNewsPrefix, relativeTo: statusBaseURL)?.absoluteURL : nil
  }

  private static let environmentLaunchTag = ProcessInfo.processInfo.environment[launchTagEnvironmentVariable]

  static var isEnabled: Bool {
    arguments.contains(launchArgument) || environmentLaunchTag != nil
  }

  static var launch: Launch {
    (value(after: launchTagArgument) ?? environmentLaunchTag).flatMap(Launch.init(rawValue:)) ?? .main
  }

  // Outside integration test mode, and in the launches that go through the Hacker News screens.
  static var showsHackerNews: Bool {
    !isEnabled || launch == .hnBrowse || launch == .gestures
  }

  // Telemetry skips installing MincoreLaunchInstrumentation, and the scenario installs it after the
  // app first became active.
  static var installsAppLaunchLate: Bool {
    isEnabled && launch == .appStartLateInstall
  }

  static var httpSemanticConvention: HTTPSemanticConvention {
    switch value(after: httpSemanticConventionArgument) {
    case "stable": return .stable
    case "httpDup", "http-dup": return .httpDup
    default: return .old
    }
  }

  static var sessionConfig: SessionConfig {
    let builder = SessionConfig.builder()
      .with(sessionTimeout: value(after: sessionTimeoutArgument).flatMap(TimeInterval.init) ?? sessionTimeout)
      .with(maxLifetime: value(after: maxLifetimeArgument).flatMap(TimeInterval.init))
    if let restore = value(after: restorePersistedSessionArgument).map({ $0 == "true" }) {
      builder.with(restorePersistedSession: restore)
    }
    return builder.build()
  }

  // KSCrash's default monitors, minus Termination and Watchdog. The runner kills the app at the end
  // of every launch, which KSCrash reports on the next launch as a `termination` crash, or as a
  // watchdog hang when the main thread was briefly blocked at the time. No assertion covers those,
  // and they make it look like a launch reported a crash.
  static var crashConfig: KSCrashInstrumentationConfig {
    let config = KSCrashInstrumentationConfig()
    config.monitors.remove(.termination)
    config.monitors.remove(.watchdog)
    if let style = value(after: reportStyleArgument).flatMap({ reportStyles[$0] }) {
      config.reportStyle = style
    }
    return config
  }

  private static func value(after argument: String) -> String? {
    guard let index = arguments.firstIndex(of: argument), index + 1 < arguments.endIndex else { return nil }
    return arguments[index + 1]
  }

  static func run() {
    let tracer = OpenTelemetry.instance.tracerProvider.get(instrumentationName: scope)
    recordLifecycle(tracer: tracer)
    switch launch {
    case .main, .mainStable:
      runMain(tracer: tracer)
    case .maxLifetime:
      DispatchQueue.global().async {
        // Emit spans faster than any timeout so only maxLifetime can end the session.
        for _ in 0 ..< 12 {
          span(tracer, heartbeatSpanName).end()
          Thread.sleep(forTimeInterval: 0.5)
        }
        complete(tracer: tracer)
      }
    case .restoreFirst, .restoreSecond, .noRestore:
      DispatchQueue.global().async {
        span(tracer, probeSpanName).end()
        complete(tracer: tracer)
      }
    case .crash:
      DispatchQueue.global().async {
        span(tracer, probeSpanName).end()
        complete(tracer: tracer)
        // Crash context is cached asynchronously when the session starts, and
        // the runner needs the completion marker exported before the app dies.
        Thread.sleep(forTimeInterval: 2)
        if let crashType = value(after: crashTypeArgument).flatMap(CrashType.init(rawValue:)) {
          crashType.trigger()
        }
        fatalError("integration test crash")
      }
    case .crashReport:
      DispatchQueue.global().async {
        span(tracer, probeSpanName).end()
        // The stored crash is reported asynchronously on install; give its log
        // record time to reach the batch processor before signalling completion.
        Thread.sleep(forTimeInterval: 2)
        complete(tracer: tracer)
      }
    case .logLimits:
      DispatchQueue.global().async {
        runLogLimits(tracer: tracer)
        complete(tracer: tracer)
      }
    case .hnBrowse:
      runScripted(HackerNewsBrowseScenario.run)
    case .networkShapes:
      runScripted { await NetworkShapesScenario.run(statusBaseURL: statusBaseURL) }
    case .hangAndPressure:
      runScripted(HangAndPressureScenario.run)
    case .backgroundFlush:
      runBackgroundFlush()
    case .gestures:
      completeInBackground()
    case .collectorDown:
      DispatchQueue.global().async {
        runCollectorDown(tracer: tracer)
      }
    case .appStartBackground:
      signalReady(tracer: tracer, activations: 0)
    case .screenNavigation:
      DispatchQueue.main.asyncAfter(deadline: .now() + firstFrameWait) {
        ScreenNavigationScenario.run { complete(tracer: tracer) }
      }
    case .appStartResume, .appStartLateInstall, .appStartUpdate, .appStartReinstall, .appStartMincore:
      // Completed from `recordLifecycle` once the expected activations have been displayed.
      break
    }
  }

  // How many activations each app-start launch waits for before it completes.
  private static let appStartActivations: [Launch: Int] = [
    .appStartResume: 2, .appStartLateInstall: 3, .appStartBackground: 1, .appStartUpdate: 1, .appStartReinstall: 1, .appStartMincore: 1,
  ]
  // The activation the runner interrupts by moving the app to the background before its first
  // frame is displayed.
  private static let interruptedActivation: [Launch: Int] = [.appStartLateInstall: 2]

  // Records the markers the AppStart assertions compare the spans' timestamps with. Called from
  // `didFinishLaunching`, before the app first becomes active.
  private static func recordLifecycle(tracer: Tracer) {
    if let processStart = processStartTime() {
      let builder = markerBuilder(tracer, processStartSpanName, at: processStart)
      if let role = taskRole() {
        builder.setAttribute(key: taskRoleAttributeKey, value: role)
      }
      builder.startSpan().end(time: processStart)
    }
    let center = NotificationCenter.default
    center.addObserver(forName: UIScene.willConnectNotification, object: nil, queue: nil) { _ in
      marker(tracer, sceneConnectSpanName, at: Date())
    }
    center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { _ in
      marker(tracer, foregroundSpanName, at: Date())
    }
    var activations = 0
    center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in
      marker(tracer, backgroundSpanName, at: Date())
    }
    center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in
      marker(tracer, activeSpanName, at: Date())
      activations += 1
      if installsAppLaunchLate, activations == 1 {
        MincoreLaunchInstrumentation.install()
      }
      guard let expectedActivations = appStartActivations[launch], activations <= expectedActivations else { return }
      let current = activations
      if interruptedActivation[launch] == current {
        blockUntilInterrupted { signalReady(tracer: tracer, activations: current) }
        return
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + firstFrameWait) {
        if current == expectedActivations {
          complete(tracer: tracer)
        } else {
          signalReady(tracer: tracer, activations: current)
        }
      }
    }
  }

  // Listens before `ready` runs, so the runner's post can't be missed.
  private static func blockUntilInterrupted(ready: @escaping () -> Void) {
    let ended = DispatchSemaphore(value: 0)
    var token: Int32 = NOTIFY_TOKEN_INVALID
    notify_register_dispatch(interruptionEndNotification, &token, .global()) { _ in ended.signal() }
    DispatchQueue.global().async(execute: ready)
    _ = ended.wait(timeout: .now() + interruptionLimit)
    notify_cancel(token)
  }

  private static func signalReady(tracer: Tracer, activations: Int) {
    marker(tracer, readySpanName(activations: activations), at: Date())
    (OpenTelemetry.instance.tracerProvider as? TracerProviderSdk)?.forceFlush()
  }

  private static func marker(_ tracer: Tracer, _ name: String, at time: Date) {
    markerBuilder(tracer, name, at: time).startSpan().end(time: time)
  }

  private static func markerBuilder(_ tracer: Tracer, _ name: String, at time: Date) -> SpanBuilder {
    let builder = tracer.spanBuilder(spanName: name).setStartTime(time: time)
    builder.setAttribute(key: launchAttributeKey, value: launch.rawValue)
    return builder
  }

  private static func taskRole() -> Int? {
    var policy = task_category_policy_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_category_policy_data_t>.size / MemoryLayout<integer_t>.size)
    var getDefault: boolean_t = 0
    let result = withUnsafeMutablePointer(to: &policy) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_policy_get(mach_task_self_, task_policy_flavor_t(TASK_CATEGORY_POLICY), $0, &count, &getDefault)
      }
    }
    guard result == KERN_SUCCESS, getDefault == 0 else { return nil }
    return Int(policy.role.rawValue)
  }

  // Read independently of the app launch libraries, so the assertions don't take its word for it.
  private static func processStartTime() -> Date? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0 else { return nil }
    let start = info.kp_proc.p_starttime
    return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
  }

  private static func runMain(tracer: Tracer) {
    let logger = OpenTelemetry.instance.loggerProvider.get(instrumentationScopeName: scope)

    let root = tracer.spanBuilder(spanName: rootSpanName)
      .setSpanKind(spanKind: .client)
      .startSpan()
    root.setAttribute(key: attributeKey, value: attributeValue)
    root.setAttribute(key: launchAttributeKey, value: launch.rawValue)

    let child = span(tracer, childSpanName, parent: root)
    child.addEvent(name: "child.event")
    child.end()
    root.end()

    logger.logRecordBuilder()
      .setEventName(logEventName)
      .setBody(.string(logBody))
      .setSeverity(.info)
      .setAttributes([attributeKey: .string(attributeValue)])
      .emit()

    let group = DispatchGroup()
    for code in statusCodes {
      group.enter()
      let url = statusBaseURL.appendingPathComponent("status/\(code)")
      URLSession.shared.dataTask(with: url) { _, _, _ in
        group.leave()
      }.resume()
    }

    group.notify(queue: .global()) {
      // The URLSession spans end asynchronously after the completion handler
      // runs, so give them a moment before the completion marker is emitted.
      Thread.sleep(forTimeInterval: 1)

      // Let the first session expire, then start a span in a fresh one.
      Thread.sleep(forTimeInterval: sessionTimeout + 1)
      span(tracer, secondSessionSpanName).end()

      complete(tracer: tracer)
    }
  }

  // Runs a scenario that drives the app, then completes. A scenario that stops early is recorded
  // with its reason, so the assertions can say why.
  private static func runScripted(_ scenario: @escaping @MainActor () async throws -> Void) {
    Task { @MainActor in
      let tracer = scenarioTracer()
      do {
        try await scenario()
      } catch {
        let failure = span(tracer, scenarioFailedSpanName)
        failure.setAttribute(key: failureReasonAttributeKey, value: String(describing: error))
        failure.end()
      }
      // The URLSession spans end asynchronously after the completion handler runs.
      try? await Task.sleep(nanoseconds: 1_000_000_000)
      complete(tracer: tracer)
    }
  }

  // Logs once the app is active, then waits for the runner to move it to the background, where it
  // logs once more and flushes. The launch runs once, so the observer stays.
  private static func runBackgroundFlush() {
    NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
      for _ in 0 ..< foregroundLogCount {
        scenarioLogger().logRecordBuilder().setBody(.string(foregroundLogBody)).emit()
      }
      signalReady(tracer: scenarioTracer(), activations: 0)
    }
    completeInBackground {
      scenarioLogger().logRecordBuilder().setBody(.string(backgroundLogBody)).emit()
    }
  }

  // Once the app is in the background, runs `beforeFlush`, flushes and completes inside a
  // background task, as apps flush before they may be suspended.
  private static func completeInBackground(beforeFlush: @escaping @Sendable () -> Void = {}) {
    NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated {
        let task = UIApplication.shared.beginBackgroundTask(expirationHandler: nil)
        beforeFlush()
        Telemetry.flush()
        complete(tracer: scenarioTracer())
        UIApplication.shared.endBackgroundTask(task)
      }
    }
  }

  private static func scenarioTracer() -> Tracer {
    OpenTelemetry.instance.tracerProvider.get(instrumentationName: scope)
  }

  private static func scenarioLogger() -> Logger {
    OpenTelemetry.instance.loggerProvider.get(instrumentationScopeName: scope)
  }

  // Exports while the collector is down, tells the runner through the status server, and once the
  // runner has started the collector, completes. The first export is kept and sent again.
  private static func runCollectorDown(tracer: Tracer) {
    for _ in 0 ..< offlineSpanCount {
      span(tracer, offlineSpanName).end()
    }
    Telemetry.flush()
    let collectorUp = DispatchSemaphore(value: 0)
    var token: Int32 = NOTIFY_TOKEN_INVALID
    notify_register_dispatch(collectorUpNotification, &token, .global()) { _ in collectorUp.signal() }
    if let url = URL(string: exportFailedTarget, relativeTo: statusBaseURL) {
      URLSession.shared.dataTask(with: url).resume()
    }
    _ = collectorUp.wait(timeout: .now() + interruptionLimit)
    notify_cancel(token)
    complete(tracer: tracer)
  }

  private static func complete(tracer: Tracer) {
    span(tracer, completionSpanName).end()
    (OpenTelemetry.instance.tracerProvider as? TracerProviderSdk)?.forceFlush()
  }

  private static func runLogLimits(tracer: Tracer) {
    // A manager of its own, because any span the app starts meanwhile, such as a lifecycle marker,
    // starts a session in the shared one.
    let persistence = UserDefaultsSessionPersistence(userDefaults: .standard, namespace: logLimitsScope)
    guard let sessions = try? SessionManager(configuration: sessionConfig, persistence: persistence) else { return }
    let original = sessions.getSession()
    let processor = SessionSamplingLogRecordProcessor(
      nextProcessor: SimpleLogRecordProcessor(logRecordExporter: OtlpHttpLogExporter(endpoint: TelemetryConfig.logsEndpoint)),
      sessionManager: sessions
    )
    defer { _ = processor.shutdown() }
    let limitedLogger = LoggerProviderBuilder().with(logLimits: LogLimits(maxAttributeCount: 1))
      .with(processors: [processor]).build().get(instrumentationScopeName: logLimitsScope)
    for decision in [SessionSamplingDecision.sampled.rawValue, SessionSamplingDecision.notSampled.rawValue, "invalid"] {
      limitedLogger.logRecordBuilder()
        .setBody(.string(decision))
        .setAttributes([SessionConstants.sessionSamplingDecision: .string(decision)])
        .setAttributes([SemanticConventions.Session.id.rawValue: .string(original.id)])
        .emit()
    }

    sessions.endSession()
    let zeroAttributeLogger = LoggerProviderBuilder().with(logLimits: LogLimits(maxAttributeCount: 0))
      .with(processors: [processor]).build().get(instrumentationScopeName: logLimitsScope)
    for name in [SessionConstants.sessionStartEvent, SessionConstants.sessionEndEvent] {
      zeroAttributeLogger.logRecordBuilder().setEventName(name)
        .setAttributes(original.samplingAttributes).emit()
    }
    let sessionCreated = sessions.peekSession() != nil
    let probe = span(tracer, probeSpanName)
    probe.setAttribute(key: sessionCreatedAttributeKey, value: sessionCreated)
    probe.end()
    _ = processor.forceFlush()
  }

  private static func span(_ tracer: Tracer, _ name: String, parent: Span? = nil) -> Span {
    let builder = tracer.spanBuilder(spanName: name)
    if let parent {
      builder.setParent(parent)
    }
    let span = builder.startSpan()
    span.setAttribute(key: launchAttributeKey, value: launch.rawValue)
    return span
  }
}

// Drives one navigation of each type, one step at a time, far enough apart for the SwiftUI front
// end to decide each pop. Keep the steps in sync with
// Tests/IntegrationTests/Assertions/ScreenNavigationTests.swift.
enum ScreenNavigationScenario {
  static let stepInterval: TimeInterval = 1.5
  static let swiftUIStep = Notification.Name("HackerNewsDemo.ScreenNavigationStep")

  @MainActor
  static func run(completion: @escaping @MainActor () -> Void) {
    guard let root = UIApplication.shared.connectedScenes
      .compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController }).first else {
      completion()
      return
    }

    let list = NavProbeListViewController()
    let flow = UINavigationController(rootViewController: list)
    flow.modalPresentationStyle = .pageSheet
    let swiftUISteps: [NavProbeView.Step] = [
      .path([.detail]), .path([.detail, .author]), .path([]), .path([.detail]), .path([]),
      .path([.detail]), .path([.author]), .path([.author, .detail]), .path([.login]),
      .sheet(true), .sheet(false),
    ]
    let steps: [@MainActor () -> Void] = [
      // UIKit, presented over the SwiftUI Settings tab.
      { root.present(flow, animated: false) },
      { flow.pushViewController(NavProbeDetailViewController(), animated: false) },
      { flow.pushViewController(NavProbeAuthorViewController(), animated: false) },
      { flow.popToRootViewController(animated: false) },
      { flow.pushViewController(NavProbeDetailViewController(), animated: false) },
      { flow.popViewController(animated: false) },
      { flow.pushViewController(NavProbeDetailViewController(), animated: false) },
      { flow.setViewControllers([list, NavProbeAuthorViewController()], animated: false) },
      { flow.setViewControllers([NavProbeLoginViewController()], animated: false) },
      { flow.dismiss(animated: false) },
      // SwiftUI, presented over Settings again.
      { root.present(UIHostingController(rootView: NavProbeView()), animated: false) },
    ] + swiftUISteps.map { step in
      { NotificationCenter.default.post(name: swiftUIStep, object: step) }
    }

    run(steps[...] + [{}], after: 0, completion: completion)
  }

  /// Runs each step `stepInterval` after the main thread finished the one before it, so a main
  /// thread that stalls past the interval delays the steps after it instead of running two in
  /// one update. A step's navigation runs in the update after it, and a stall there would make
  /// the next step overdue, so the interval starts on the main queue's next turn.
  @MainActor
  private static func run(_ steps: ArraySlice<@MainActor () -> Void>, after delay: TimeInterval, completion: @escaping @MainActor () -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
      guard let step = steps.first else {
        completion()
        return
      }
      step()
      DispatchQueue.main.async {
        run(steps.dropFirst(), after: stepInterval, completion: completion)
      }
    }
  }
}

final class NavProbeListViewController: UIViewController {}
final class NavProbeDetailViewController: UIViewController {}
final class NavProbeAuthorViewController: UIViewController {}
final class NavProbeLoginViewController: UIViewController {}

struct NavProbeView: SwiftUI.View {
  enum Route: String, Hashable {
    case detail = "Probe Detail"
    case author = "Probe Author"
    case login = "Probe Login"
  }

  enum Step {
    case path([Route])
    case sheet(Bool)
  }

  @State private var path: [Route] = []
  @State private var showsSheet = false

  var body: some SwiftUI.View {
    NavigationStack(path: $path) {
      Text("Probe List")
        .otelScreen("Probe List")
        .navigationDestination(for: Route.self) { route in
          Text(route.rawValue)
            .otelScreen(route.rawValue)
            .id(route)
        }
    }
    .otelNavigationPath(path)
    .sheet(isPresented: $showsSheet) {
      Text("Probe Sheet").otelScreen("Probe Sheet")
    }
    .otelModal(showsSheet)
    .onReceive(NotificationCenter.default.publisher(for: ScreenNavigationScenario.swiftUIStep)) { notification in
      switch notification.object as? Step {
      case let .path(newPath): path = newPath
      case let .sheet(isPresented): showsSheet = isPresented
      case nil: break
      }
    }
  }
}
