/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

// Every launch Scripts/run-integration-tests.sh makes, by its `--integrationLaunch` tag. The one
// list of them: the demo app builds this file to pick its scenario, the assertions build it to find
// each launch's output, and LaunchCoverageTests fails when the runner skipped one.
public enum IntegrationLaunch: String, CaseIterable, Sendable {
  // Fresh install. Exercises spans, logs, network and session expiry.
  case main
  // Same scenario as `main`, but with stable HTTP semantic conventions so the
  // 200/404/500 requests can be asserted with stable keys and error.type.
  case mainStable = "main-stable"
  // Continuous activity with a short max lifetime: the session must roll
  // over even though it never goes idle.
  case maxLifetime = "max-lifetime"
  // Two launches with restorePersistedSession = true: the second must keep
  // the first one's session id.
  case restoreFirst = "restore-first"
  case restoreSecond = "restore-second"
  // restorePersistedSession = false: a new session starts and the persisted
  // one becomes its previous session.
  case noRestore = "no-restore"
  // Records its session in a probe span, then crashes. KSCrash stores the
  // report together with that session id.
  case crash
  // Next launch, in a new session (restorePersistedSession = false). Reports
  // the stored crash, which must keep the crashed launch's session id.
  case crashReport = "crash-report"
  case logLimits = "log-limits"
  // The runner moves the app to the background after its first frame and back again, so it
  // records a warm launch and then a resume.
  case appStartResume = "app-start-resume"
  // MincoreLaunchInstrumentation is installed after the app first became active, so the launch isn't
  // recorded. The runner moves the app to the background while the second activation blocks the
  // main thread, so that one ends before its first frame. The third activation is a resume.
  case appStartLateInstall = "app-start-late-install"
  // Launched in the background by a silent push, where the system connects its scene, then
  // brought to the foreground by the runner.
  case appStartBackground = "app-start-background"
  // First launch after the runner installed the app with a new build number, so it's cold.
  case appStartUpdate = "app-start-update"
  case appStartReinstall = "app-start-reinstall"
  // The simulator shares the Mac's page cache, so the type isn't predictable, but it must agree
  // with the span's sampled pages.
  case appStartMincore = "app-start-mincore"
  // Drives a UIKit flow presented over the SwiftUI Settings tab, then a SwiftUI navigation stack
  // presented over it, through every navigation type each front end detects. See
  // ScreenNavigationScenario for the steps.
  case screenNavigation = "screen-navigation"
  // Goes through the real Hacker News screens against the status server's fixtures.
  case hnBrowse = "hn-browse"
  // URLSession call shapes the instrumentation already had bugs in.
  case networkShapes = "network-shapes"
  // Logs, then the runner moves the app to the background, where it flushes as apps do, and kills
  // it right after: only flushed logs can reach the collector.
  case backgroundFlush = "background-flush"
  // Starts while the collector is down. The runner starts it once the app's first export failed, and
  // what was exported meanwhile must still arrive.
  case collectorDown = "collector-down"
  // A sheet that blocks the main thread, then CPU and memory load.
  case hangAndPressure = "hang-and-pressure"
  // Started by the HackerNewsDemoUITests target, which drives the gestures code can't: an
  // interactive pop, one cancelled halfway, and a sheet swiped down. It completes once the test
  // sends the app to the background.
  case gestures
}
