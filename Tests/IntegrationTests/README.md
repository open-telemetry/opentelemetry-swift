# Integration tests

End-to-end check that the SDK, instrumentations and OTLP/HTTP exporters in this
repo work together inside a real iOS app. The flow is:

1. `Examples/HackerNewsDemo` is built and installed in the iOS simulator.
2. The app is launched several times with `--integrationTestMode` and an
   `--integrationLaunch <tag>`. For each launch the OpenTelemetry Collector
   dumps everything it receives to `Tests/IntegrationTests/out/<tag>/{traces,logs}.pb`,
   and the runner waits for the `integration.test.complete` marker span.
   `IntegrationTestScenario` in the app decides what each launch emits:
   - `main`: custom spans and a log record, three `URLSession` requests
     against the status server's `/status/{200,404,500}` endpoints, and a session
     expiry via a 2s session timeout, plus whatever the `Sessions` and
     `ResourceExtension` instrumentations add.
   - `main-stable`: the `main` scenario again with
     `--httpSemanticConvention stable`, so `NetworkSpanTests` can assert the
     stable HTTP attributes and `error.type` for 404/500 against the old-mode
     `main` launch.
   - `max-lifetime`: continuous spans with `maxLifetime: 3`, so the session
     must roll over without ever going idle.
   - `restore-first` / `restore-second`: `restorePersistedSession: true`, so
     the second launch must resume the first one's session.
   - `no-restore`: `restorePersistedSession: false`, so a new session starts
     with the persisted one as its previous session.
   - `crash` / `crash-report`: `crash` records its session in a probe span and
     then calls `fatalError`; KSCrash stores the report. `crash-report` runs in
     a new session and reports it as a `device.crash` log, which must keep the
     crashed session's id and the crash time, be an Apple-format report left
     unsymbolicated and within `maxStackTraceBytes` (the defaults), and have an
     `exception.message` that matches the report's crashed frame.
   - `symbolicated/crash` / `symbolicated/crash-report`: the same crash again,
     reported with `--reportStyle symbolicated`, so the crashed thread's frames
     must carry demangled on-device symbol names.
   - `log-limits`: opt-in session log filtering with zero and one attribute
     limits. Retained decisions control historical logs, unknown decisions are
     preserved, and stripped lifecycle records must not start another session.
   - `app-start-resume`: a warm launch. Once its first frame is displayed, the
     runner opens Settings and then launches the app again, which brings the
     running process back to the foreground for a `resume`.
   - `app-start-late-install`: installs `MincoreLaunchInstrumentation` after the
     app first became active, so the launch must not be recorded. The second
     activation blocks the main thread until the runner has opened Settings, so
     the app is in the background before its first frame, and that activation must
     not produce a resume that completed: it's either dropped or recorded with
     `app.resume.outcome` of `abandoned`. The third must be a completed `hot`
     `resume`.
   - `app-start-background`: the runner sends a silent push, so the system
     launches the app in the background (as for a background fetch) and
     connects its scene there, then brings it to the foreground. The first
     activation must be a `resume` from `willEnterForeground`. A process the
     system starts gets no launch arguments, so the runner passes the
     collector endpoint and launch tag with `launchctl setenv` in the
     simulator.
   - `app-start-update`: the runner first reinstalls the app with its build
     number bumped, as an app update does, which is a cause the launch history
     calls `cold`.
   - `app-start-reinstall`: the runner installs that same build again, so only
     the install directory differs, which the launch history also calls `cold`.
     Neither launch is asserted to be `cold` outright: the simulator shares the
     Mac's page cache, so these launches are usually classified by page
     sampling instead, and the assertion checks the rule that actually applied
     — the type follows the ratio under `page_sampling`, and is `cold` under
     `launch_history`.
   - `app-start-mincore`: the simulator shares the Mac's page cache, so the
     launch type isn't predictable, but it must agree with the sampled pages on
     the span. The launch has a library inserted, as Xcode does, so the app
     isn't the first image in dyld's list.
   - `hn-browse`: goes through the real Hacker News screens against the status
     server's fixtures: the list and its next page, a story's comments with
     their carousel and SwiftUI info sheet, its article in a web view, its
     author, another feed and a refresh. Every request the server logged must
     have exactly one span, matched by its `traceparent`, and the navigation
     events must follow the walk, with no event for the carousel's pages. The
     article's own requests have no spans: web views load in other processes.
   - `network-shapes`: one request per `NetworkShape` in `Shared/`: a delegate
     with only the metrics callback, async/await, a WebSocket handshake resumed
     outside Swift concurrency, a redirect, a refused connection and a timeout.
     Each must have exactly one span, and the WebSocket handshake and the
     redirect must carry that span's traceparent.
   - `background-flush`: logs, then the runner moves the app to the background,
     where it flushes, and kills it as soon as it completes, so the log written
     in the background arrives only through the flush.
   - `collector-down`: starts with the collector stopped. Once its first export
     failed, the runner starts the collector, and what was exported meanwhile
     must arrive.
   - `hang-and-pressure`: a sheet that blocks the main thread on a slow request,
     then the CPU and memory load tests. Only checks that each ran, until hang
     and pressure instrumentation exist.
   - `gestures`: run last, through the `HackerNewsDemoUITests` target, because
     code can't make these gestures: an interactive pop, one let go halfway,
     and a sheet swiped down. The cancelled pop must report no navigation.
     The target is only in the `HackerNewsDemoIntegration` scheme, since it
     needs the runner's servers.
   The launches are listed in `Shared/IntegrationLaunch.swift`, which the app
   and the assertions both build, and `LaunchCoverageTests` fails when the
   runner skipped one.
   Every launch also records its process start (with the process's task role)
   and each scene connection, `willEnterForeground`, `didBecomeActive` and
   `didEnterBackground` as zero-length marker spans. The app records `app.start`,
   so `AppStartTests` checks the whole span tree of the `app-start-mincore`
   launch, the task roles, and the spans each launch above is for: the resume
   after `app-start-resume`, the absent launch and single completed resume of
   `app-start-late-install`, the `background_launched` resume of
   `app-start-background`, and the one launch `app-start-update` and
   `app-start-reinstall` each record.
   They compare each span's timestamps with the markers, following the span definition
   in `Sources/Instrumentation/SemanticConventions/model/swift/spans.yaml`.
   Attribute keys and values come from `FederatedSemanticConventions`, which is
   generated from that registry, so a span with a key that isn't in the
   registry fails.
   `main` is the first launch after installation, so it's `cold`,
   and the launches after it are `warm`. Prewarming isn't covered: setting
   `ActivePrewarm` makes the system hold the process before `main()` until a
   real launch resumes it. Focus loss isn't covered, because only UI automation
   can dismiss a system alert, and neither is a new scene connecting as the app
   resumes, because an iPhone app can't destroy its only scene.
   Session config is passed as launch arguments because `SessionConfig` is
   only read when a `SessionManager` is created. The app stays installed
   between launches so persisted session state and stored crash reports carry
   over.
3. The assertions in `Assertions/` are run with `swift test` against the
   dumped files. `OTLPOutput.main` is the main launch and
   `OTLPOutput.launch(...)` selects the others.

This is a standalone SwiftPM package so the root `swift test` never runs it.

## Running locally

```shell
make integ-tests-ios
# or, with options
Scripts/run-integration-tests.sh --simulator <udid> --port 4318 --status-port 4319
```

### Crash examples

```shell
Scripts/run-integration-tests.sh --crash-examples
```

Instead of the launches above, crashes the demo app once per `CrashType` in
`Examples/HackerNewsDemo/HackerNewsDemo/CrashType.swift` (Swift traps, an
uncaught NSException, a bad memory access, a stack overflow) and reports each
crash on the following launch. Each one is saved in
`out/crash-examples/<type>/`: KSCrash's raw JSON report in `kscrash/`, and the
exported telemetry, including the `device.crash` log, in `report/`. Only
`CrashExamplesTests` runs, which checks every crash was reported with its kind,
a description and the session it happened in, and prints a Markdown table of
`exception.type` and `exception.message` per crash. The examples in
`Sources/Instrumentation/Crash/README.md` come from this table. The normal run
also keeps the `crash` launch's raw report in `out/crash/kscrash/`.

`make integ-build-ios` builds the demo app on its own and
`make integ-tests-without-building-ios` runs the rest against that build, which
is how CI splits the job so the app's DerivedData can be cached.

Requirements: Xcode with an iOS simulator, and `jq` (used to resolve the
simulator). `xcbeautify` is optional. Run `Scripts/run-integration-tests.sh --help`
for the full list of flags. The collected files stay in `out/` after a run,
so the assertions can be re-run on their own:

```shell
swift test --package-path Tests/IntegrationTests
```

## Local endpoint

Telemetry goes to the real thing: the OpenTelemetry Collector, `otelcol`
core distribution, pinned by version and sha256 in
`Scripts/run-integration-tests.sh`. The runner downloads the ~30 MB macOS
binary once into `.collector/` (cached in CI) and starts it per launch with
`collector.yaml`: an `otlp` receiver on port 4318 and `file` exporters in
`proto` format, a stream of length-prefixed `Export<Signal>ServiceRequest`
messages. No Docker needed, so the same flow runs on GitHub's
macOS runners. Bump `COLLECTOR_VERSION` and both checksums together.

`StatusServer/` is a tiny swift-nio server on port 4319. It answers
`GET /status/<code>`, `/redirect/<n>`, `/delay/<ms>` and `/health`, serves
made-up Hacker News data under `/hn/v0/` and a page per story under
`/article/<id>`. The app's integration scenarios send their requests there,
so the network spans are deterministic without the public internet. It logs
every request with its `traceparent` to `requests.jsonl`, which the runner
moves into each launch's output. It carries no OTLP code.

The assertions decode those files with the generated `Opentelemetry_Proto_*`
structs from this repo's `OpenTelemetryProtocolExporterCommon`, the same
types the exporters serialize, so there is no hand-written wire model. JSON
was ruled out because OTLP/JSON hex-encodes ids, which SwiftProtobuf's JSON
decoder rejects.

## GitHub Actions

`.github/workflows/IntegrationTests.yml` runs the same `make` target on
pull requests that touch `Sources/`, the demo app, or these tests, on every
push to `main`, nightly at 00:00 UTC, and on manual dispatch. Pull request runs
are bound to the `integration-tests` environment: add required reviewers to
that environment in the repository settings and every PR run has to be
approved by a maintainer before it starts. Runs on `main`, the nightly and
manual runs use the unprotected `integration-tests-main` environment instead.
The collected telemetry is uploaded as a workflow artifact for debugging.
