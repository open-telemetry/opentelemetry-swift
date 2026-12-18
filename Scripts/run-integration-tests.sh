#!/bin/bash
set -euo pipefail

# Integration test runner.
#
# 1. Downloads a pinned OpenTelemetry Collector release (the core `otelcol`
#    distribution, ~30 MB) into Tests/IntegrationTests/.collector, verifying
#    its sha256, and builds the small status server from Tests/IntegrationTests.
# 2. Builds Examples/HackerNewsDemo for the iOS simulator and installs it.
# 3. Launches the app once per launch with --integrationTestMode (see
#    Tests/IntegrationTests/Shared/IntegrationLaunch.swift). For each launch the collector is
#    started with Tests/IntegrationTests/collector.yaml, receiving OTLP/HTTP on
#    $PORT and writing length-prefixed OTLP protobuf to Tests/IntegrationTests/out/<launch>/.
#    The status server on $STATUS_PORT answers the app's requests, including
#    the Hacker News screens' in the hn-browse launch, so the URLSession spans
#    have predictable responses, and logs them to <launch>/requests.jsonl.
# 4. Runs the assertions in Tests/IntegrationTests against the dumped files.
#
# Usage: Scripts/run-integration-tests.sh [--simulator <udid>] [--port <port>]
#                                         [--status-port <port>] [--timeout <seconds>]
#                                         [--build-only | --skip-build] [--crash-examples]
#
# --build-only builds the demo app into $DERIVED_DATA and exits; --skip-build
# reuses that build. CI runs them as two steps so the DerivedData can be cached.
#
# --crash-examples replaces the launches above with one crash per demo
# CrashType, each reported on the next launch. Every example lands in
# Tests/IntegrationTests/out/crash-examples/<type>/ with KSCrash's raw JSON
# report and the exported device.crash log, and the CrashExamplesTests
# assertions print a summary table.

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INTEGRATION_DIR="$PROJECT_ROOT/Tests/IntegrationTests"
OUTPUT_DIR="$INTEGRATION_DIR/out"
DERIVED_DATA="${DERIVED_DATA:-$INTEGRATION_DIR/.derivedData}"
APP_PROJECT="$PROJECT_ROOT/Examples/HackerNewsDemo/HackerNewsDemo.xcodeproj"
APP_SCHEME="HackerNewsDemo"
# Drives the gestures launch; see Examples/HackerNewsDemo/HackerNewsDemoUITests.
UI_TEST_TARGET="HackerNewsDemoUITests"
# Builds the app and UI_TEST_TARGET. The UI tests need this runner, so they stay out of
# APP_SCHEME's test action.
INTEGRATION_SCHEME="HackerNewsDemoIntegration"
APP_BUNDLE_ID="io.opentelemetry.HackerNewsDemo"
COMPLETION_MARKER="integration.test.complete"
# Keep in sync with processStartSpanName in IntegrationTestScenario.
PROCESS_START_MARKER="integration.test.process-start"
# How long xcodebuild may take to start the app in the gestures launch. It installs the UI test
# runner and the app first, which has taken over 90 seconds on CI.
UI_TEST_START_TIMEOUT=300
# Where the status server logs the requests it receives. Moved into each
# launch's output directory when the launch ends.
REQUEST_LOG="$OUTPUT_DIR/requests.jsonl"
# Followed by `-<activations>`; see IntegrationTestScenario.readySpanName.
READY_MARKER="integration.test.ready"
# The variables a launch the system starts in the background reads from the
# simulator's launchd environment, since it gets no launch arguments.
BACKGROUND_LAUNCH_ENVIRONMENT="OTEL_EXPORTER_OTLP_ENDPOINT INTEGRATION_STATUS_BASE_URL INTEGRATION_LAUNCH"

# Pinned collector release. Bump the version and both checksums together; the
# checksums are the published <asset>.sha256 files from
# https://github.com/open-telemetry/opentelemetry-collector-releases/releases
COLLECTOR_VERSION="0.160.0"
COLLECTOR_SHA256_ARM64="a56143a40a2c205cdd63da4af0249f2534691785c14cdd2a0c532becb4335521"
COLLECTOR_SHA256_AMD64="480fcb29a9fc3f54da661166f7eb40677d4230198123759220255acc5cf35130"
COLLECTOR_CACHE_DIR="${OTEL_INTEGRATION_COLLECTOR_DIR:-$INTEGRATION_DIR/.collector}"

SIMULATOR_UDID=""
PORT=4318
STATUS_PORT=4319
TIMEOUT=120
# Keep in sync with interruptionEndNotification in IntegrationTestScenario.
INTERRUPTION_END_NOTIFICATION="io.opentelemetry.HackerNewsDemo.interruption-end"
# Keep in sync with collectorUpNotification and exportFailedTarget in IntegrationTestScenario.
COLLECTOR_UP_NOTIFICATION="io.opentelemetry.HackerNewsDemo.collector-up"
EXPORT_FAILED_TARGET="/status/200?step=export-failed"
SKIP_BUILD=false
BUILD_ONLY=false
CRASH_EXAMPLES=false
# Keep in sync with CrashType in Examples/HackerNewsDemo/HackerNewsDemo/CrashType.swift.
CRASH_EXAMPLE_TYPES="fatal-error force-unwrap index-out-of-bounds divide-by-zero stack-overflow ns-exception bad-access"

while [[ $# -gt 0 ]]; do
  case $1 in
    --simulator) SIMULATOR_UDID="$2"; shift 2 ;;
    --port) PORT="$2"; shift 2 ;;
    --status-port) STATUS_PORT="$2"; shift 2 ;;
    --timeout) TIMEOUT="$2"; shift 2 ;;
    --skip-build) SKIP_BUILD=true; shift ;;
    --build-only) BUILD_ONLY=true; shift ;;
    --crash-examples) CRASH_EXAMPLES=true; shift ;;
    -h|--help)
      sed -n '3,30p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) echo "Unknown option $1" >&2; exit 1 ;;
  esac
done

log() { echo "==> $*"; }

pipe_output() {
  if command -v xcbeautify >/dev/null 2>&1; then xcbeautify; else cat; fi
}

clear_background_launch_environment() {
  local name
  for name in $BACKGROUND_LAUNCH_ENVIRONMENT; do
    xcrun simctl spawn "$SIMULATOR_UDID" launchctl unsetenv "$name" >/dev/null 2>&1 || true
  done
}

COLLECTOR_PID=""
STATUS_PID=""
UI_TEST_PID=""
cleanup() {
  log "Cleaning up"
  xcrun simctl terminate "$SIMULATOR_UDID" "$APP_BUNDLE_ID" >/dev/null 2>&1 || true
  clear_background_launch_environment
  for pid in "$COLLECTOR_PID" "$STATUS_PID" "$UI_TEST_PID"; do
    if [[ -n "$pid" ]]; then
      kill "$pid" >/dev/null 2>&1 || true
    fi
  done
}
trap cleanup EXIT

if [[ -z "$SIMULATOR_UDID" ]]; then
  SIMULATOR_UDID="$("$PROJECT_ROOT/Scripts/ci/resolve-simulator.sh" iOS)"
fi
log "Using simulator $SIMULATOR_UDID"

if [[ "$SKIP_BUILD" == false ]]; then
  log "Building $INTEGRATION_SCHEME for the simulator"
  set -o pipefail
  xcodebuild \
    -project "$APP_PROJECT" \
    -scheme "$INTEGRATION_SCHEME" \
    -configuration Debug \
    -destination "platform=iOS Simulator,id=$SIMULATOR_UDID" \
    -derivedDataPath "$DERIVED_DATA" \
    CODE_SIGNING_ALLOWED=NO \
    build-for-testing | pipe_output
fi
APP_PATH="$DERIVED_DATA/Build/Products/Debug-iphonesimulator/$APP_SCHEME.app"
[[ -d "$APP_PATH" ]] || { echo "App not found at $APP_PATH" >&2; exit 1; }
if [[ "$BUILD_ONLY" == true ]]; then
  log "Built $APP_PATH"
  exit 0
fi

# Fetches the pinned otelcol release for this machine's architecture into the
# cache dir (idempotent) and prints the binary path.
ensure_collector() {
  local arch sha
  case "$(uname -m)" in
    arm64|aarch64) arch="arm64"; sha="$COLLECTOR_SHA256_ARM64" ;;
    x86_64) arch="amd64"; sha="$COLLECTOR_SHA256_AMD64" ;;
    *) echo "Unsupported architecture $(uname -m)" >&2; exit 1 ;;
  esac
  local dir="$COLLECTOR_CACHE_DIR/$COLLECTOR_VERSION-darwin-$arch"
  local bin="$dir/otelcol"
  if [[ ! -x "$bin" ]]; then
    local asset="otelcol_${COLLECTOR_VERSION}_darwin_${arch}.tar.gz"
    local url="https://github.com/open-telemetry/opentelemetry-collector-releases/releases/download/v${COLLECTOR_VERSION}/${asset}"
    log "Downloading OpenTelemetry Collector $COLLECTOR_VERSION ($arch)" >&2
    mkdir -p "$dir"
    curl -fsSL --retry 3 -o "$dir/$asset" "$url"
    if ! echo "$sha  $dir/$asset" | shasum -a 256 -c - >/dev/null; then
      echo "Checksum mismatch for $asset" >&2
      rm -f "$dir/$asset"
      exit 1
    fi
    tar -xzf "$dir/$asset" -C "$dir" otelcol
    rm -f "$dir/$asset"
  fi
  echo "$bin"
}

wait_for_http() {
  local url="$1" expected="$2"
  for _ in $(seq 1 30); do
    if [[ "$(curl -s -o /dev/null -w '%{http_code}' "$url" 2>/dev/null)" == "$expected" ]]; then
      return 0
    fi
    sleep 1
  done
  echo "Timed out waiting for $url to return $expected" >&2
  exit 1
}

COLLECTOR_BIN="$(ensure_collector)"
log "Using $("$COLLECTOR_BIN" --version)"

log "Building IntegrationStatusServer"
# Originally contributed by Cody Mitchell (@SproutSeeds)
swift build --package-path "$INTEGRATION_DIR" --product IntegrationStatusServer 2>&1 | sed '/warning:/d'
STATUS_BIN="$(swift build --package-path "$INTEGRATION_DIR" --product IntegrationStatusServer --show-bin-path)/IntegrationStatusServer"
"$STATUS_BIN" --port "$STATUS_PORT" --request-log "$REQUEST_LOG" &
STATUS_PID=$!
wait_for_http "http://localhost:$STATUS_PORT/health" 200

# Each app launch gets its own output directory, so the collector is restarted
# per launch pointing at that directory.
start_collector() {
  local dir="$1"
  mkdir -p "$dir"
  OTEL_INTEGRATION_OUTPUT_DIR="$dir" OTEL_INTEGRATION_PORT="$PORT" \
    "$COLLECTOR_BIN" --config "$INTEGRATION_DIR/collector.yaml" >"$dir/collector.log" 2>&1 &
  COLLECTOR_PID=$!
  # The OTLP receiver answers GET on its POST-only route with 405 once it is up.
  wait_for_http "http://localhost:$PORT/v1/traces" 405
}

stop_collector() {
  if [[ -n "$COLLECTOR_PID" ]]; then
    kill "$COLLECTOR_PID" >/dev/null 2>&1 || true
    wait "$COLLECTOR_PID" 2>/dev/null || true
    COLLECTOR_PID=""
  fi
}

rm -rf "$OUTPUT_DIR"
mkdir -p "$OUTPUT_DIR"

log "Booting simulator"
xcrun simctl boot "$SIMULATOR_UDID" >/dev/null 2>&1 || true
xcrun simctl bootstatus "$SIMULATOR_UDID" -b

log "Installing $APP_BUNDLE_ID"
# A previous run that was killed rather than exiting can have left these set, which would put
# every launch below into the wrong scenario, so the state the simulator starts in is cleared.
clear_background_launch_environment
xcrun simctl terminate "$SIMULATOR_UDID" "$APP_BUNDLE_ID" >/dev/null 2>&1 || true
xcrun simctl uninstall "$SIMULATOR_UDID" "$APP_BUNDLE_ID" >/dev/null 2>&1 || true
xcrun simctl install "$SIMULATOR_UDID" "$APP_PATH"

# run_launch <tag> [extra launch arguments...]
# Launches the app once with --integrationLaunch <tag>, collecting into
# $OUTPUT_DIR/<tag>. The app stays installed between launches so persisted
# session state carries over, which the restore launches depend on.
run_launch() {
  run_launch_into "$1" "$@"
}

# run_launch_into <output subdirectory> <tag> [extra launch arguments...]
# Like run_launch, but collects into $OUTPUT_DIR/<output subdirectory>.
run_launch_into() {
  local dir="$OUTPUT_DIR/$1"; shift
  local tag="$1"; shift
  start_collector "$dir"
  rm -f "$REQUEST_LOG"
  # Logs are batched on a fixed 5s schedule; give the last batch time to land.
  local settle=6
  log "Launch '$tag' ($*)"
  case "$tag" in
    app-start-resume)
      launch_app "$tag" "$@"
      wait_for_marker "$dir" "$READY_MARKER-1"
      move_to_background_and_back 3 "$tag" "$@"
      ;;
    app-start-late-install)
      launch_app "$tag" "$@"
      wait_for_marker "$dir" "$READY_MARKER-1"
      move_to_background_and_back 3 "$tag" "$@"
      # The second activation blocks the main thread until Settings is open, so
      # the app is in the background before its first frame however long that takes.
      wait_for_marker "$dir" "$READY_MARKER-2"
      log "Interrupting '$tag'"
      xcrun simctl launch "$SIMULATOR_UDID" com.apple.Preferences >/dev/null
      sleep 3
      xcrun simctl spawn "$SIMULATOR_UDID" notifyutil -p "$INTERRUPTION_END_NOTIFICATION"
      sleep 6
      launch_app "$tag" "$@"
      ;;
    background-flush)
      launch_app "$tag" "$@"
      wait_for_marker "$dir" "$READY_MARKER-0"
      log "Moving '$tag' to the background"
      xcrun simctl launch "$SIMULATOR_UDID" com.apple.Preferences >/dev/null
      # Killed as soon as it completes, so only what it flushed reaches the collector.
      settle=0
      ;;
    gestures)
      # Code can't make these gestures, so a UI test drives the app, then sends it to the
      # background, where it flushes and completes. The test waits until the app is ended here,
      # since ending the test would end the app before its flush.
      run_ui_test GestureTests &
      UI_TEST_PID=$!
      # --timeout counts from the app's start, so xcodebuild's setup before it doesn't use it up.
      wait_for_marker "$dir" "$PROCESS_START_MARKER" "$UI_TEST_START_TIMEOUT"
      wait_for_marker "$dir" "$COMPLETION_MARKER"
      xcrun simctl terminate "$SIMULATOR_UDID" "$APP_BUNDLE_ID" >/dev/null 2>&1 || true
      wait "$UI_TEST_PID"
      UI_TEST_PID=""
      settle=0
      ;;
    collector-down)
      stop_collector
      launch_app "$tag" "$@"
      wait_for_request "$EXPORT_FAILED_TARGET"
      log "Starting the collector for '$tag'"
      start_collector "$dir"
      xcrun simctl spawn "$SIMULATOR_UDID" notifyutil -p "$COLLECTOR_UP_NOTIFICATION"
      ;;
    app-start-background)
      launch_app_in_background "$tag"
      wait_for_marker "$dir" "$READY_MARKER-0"
      clear_background_launch_environment
      sleep 2
      log "Bringing '$tag' to the foreground"
      launch_app "$tag" "$@"
      ;;
    *)
      launch_app "$tag" "$@"
      ;;
  esac

  wait_for_marker "$dir" "$COMPLETION_MARKER"
  sleep "$settle"
  xcrun simctl terminate "$SIMULATOR_UDID" "$APP_BUNDLE_ID" >/dev/null 2>&1 || true
  stop_collector
  if [[ -f "$REQUEST_LOG" ]]; then
    mv "$REQUEST_LOG" "$dir/requests.jsonl"
  fi
}

# launch_app <tag> [extra launch arguments...]
launch_app() {
  local tag="$1"; shift
  SIMCTL_CHILD_OTEL_EXPORTER_OTLP_ENDPOINT="http://localhost:$PORT" \
  SIMCTL_CHILD_INTEGRATION_STATUS_BASE_URL="http://localhost:$STATUS_PORT" \
    xcrun simctl launch "$SIMULATOR_UDID" "$APP_BUNDLE_ID" --integrationTestMode --integrationLaunch "$tag" "$@"
}

# run_ui_test <test class>
# Runs one test class of $UI_TEST_TARGET, which launches the app itself. xcodebuild
# passes each TEST_RUNNER_<name> variable to the test as <name>.
run_ui_test() {
  TEST_RUNNER_OTEL_EXPORTER_OTLP_ENDPOINT="http://localhost:$PORT" \
  TEST_RUNNER_INTEGRATION_STATUS_BASE_URL="http://localhost:$STATUS_PORT" \
    xcodebuild test-without-building \
      -project "$APP_PROJECT" \
      -scheme "$INTEGRATION_SCHEME" \
      -destination "platform=iOS Simulator,id=$SIMULATOR_UDID" \
      -derivedDataPath "$DERIVED_DATA" \
      -only-testing:"$UI_TEST_TARGET/$1" \
      CODE_SIGNING_ALLOWED=NO | pipe_output
}

# launch_app_in_background <tag>
# Has the system launch the app in the background, as for a background fetch,
# by sending it a silent push.
launch_app_in_background() {
  local tag="$1"
  local payload="$OUTPUT_DIR/silent-push.json"
  # These are set in the simulator's own launchd environment, so every app launched there reads
  # them, and `trap cleanup EXIT` doesn't run if this script is killed. Clearing them first makes a
  # run after one that was killed self-healing rather than leaving the simulator in test mode.
  clear_background_launch_environment
  xcrun simctl spawn "$SIMULATOR_UDID" launchctl setenv OTEL_EXPORTER_OTLP_ENDPOINT "http://localhost:$PORT"
  xcrun simctl spawn "$SIMULATOR_UDID" launchctl setenv INTEGRATION_STATUS_BASE_URL "http://localhost:$STATUS_PORT"
  xcrun simctl spawn "$SIMULATOR_UDID" launchctl setenv INTEGRATION_LAUNCH "$tag"
  echo '{"aps":{"content-available":1}}' >"$payload"
  xcrun simctl push "$SIMULATOR_UDID" "$APP_BUNDLE_ID" "$payload" >/dev/null
  rm -f "$payload"
}

# move_to_background_and_back <seconds in the background> <tag> [extra launch arguments...]
# Opens Settings, then brings the app back. `simctl launch` of a running app
# brings it to the foreground without starting a new process.
move_to_background_and_back() {
  local seconds="$1"; shift
  log "Moving '$1' to the background and back"
  xcrun simctl launch "$SIMULATOR_UDID" com.apple.Preferences >/dev/null
  sleep "$seconds"
  launch_app "$@"
}

# sample_app <output directory>
# Saves the stacks of the app's threads to <output directory>/app-sample.txt, so
# a launch that hangs shows where it's stuck.
sample_app() {
  local dir="$1" pid
  pid="$(xcrun simctl spawn "$SIMULATOR_UDID" launchctl list 2>/dev/null |
    awk -v label="UIKitApplication:$APP_BUNDLE_ID[" 'index($3, label) == 1 { print $1 }')" || true
  if [[ ! "$pid" =~ ^[0-9]+$ ]]; then
    echo "The app isn't running, so there's no stack sample" >&2
    return
  fi
  if sample "$pid" 3 -file "$dir/app-sample.txt" >/dev/null 2>&1; then
    echo "Saved the app's stacks to $dir/app-sample.txt" >&2
  else
    echo "Couldn't sample the app (pid $pid)" >&2
  fi
}

# wait_for_marker <output directory> <span name> [timeout in seconds, --timeout by default]
wait_for_marker() {
  local dir="$1" marker="$2" timeout="${3:-$TIMEOUT}"
  local deadline=$((SECONDS + timeout))
  until grep -aqs "$marker" "$dir/traces.pb"; do
    if (( SECONDS >= deadline )); then
      echo "Timed out waiting for '$marker' in $dir/traces.pb" >&2
      sample_app "$dir"
      ls -la "$dir" >&2 || true
      cat "$dir/collector.log" >&2 || true
      exit 1
    fi
    sleep 1
  done
}

# wait_for_request <target>
# Waits until the status server has logged a request for <target>.
wait_for_request() {
  local target="$1"
  local deadline=$((SECONDS + TIMEOUT))
  until grep -Fqs "\"target\":\"${target//\//\\/}\"" "$REQUEST_LOG"; do
    if (( SECONDS >= deadline )); then
      echo "Timed out waiting for a request for '$target'" >&2
      exit 1
    fi
    sleep 1
  done
}

# install_new_build
# Reinstalls the app with its build number bumped, as an app update does. The
# app's data container is kept, so its previous launch is still recorded.
install_new_build() {
  local copy
  copy="$(mktemp -d)/$APP_SCHEME.app"
  cp -R "$APP_PATH" "$copy"
  local build
  build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$copy/Info.plist")"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $((build + 1))" "$copy/Info.plist"
  log "Installing $APP_BUNDLE_ID build $((build + 1))"
  xcrun simctl install "$SIMULATOR_UDID" "$copy"
  rm -rf "$(dirname "$copy")"
}

# save_crash_reports <output subdirectory>
# Copies the raw JSON reports KSCrash stored in the app's container into
# $OUTPUT_DIR/<output subdirectory>/kscrash/, before the next launch reports
# and deletes them.
save_crash_reports() {
  local dir="$OUTPUT_DIR/$1/kscrash"
  local container
  container="$(xcrun simctl get_app_container "$SIMULATOR_UDID" "$APP_BUNDLE_ID" data)"
  mkdir -p "$dir"
  find "$container/Library/Caches/KSCrash" -path '*/Reports/*.json' -exec cp {} "$dir/" \; 2>/dev/null || true
}

ASSERTION_FILTER=()
if [[ "$CRASH_EXAMPLES" == true ]]; then
  # One crash per type, each reported by the following launch in a new session.
  for type in $CRASH_EXAMPLE_TYPES; do
    run_launch_into "crash-examples/$type" crash --crashType "$type" --sessionTimeout 3600 --restorePersistedSession false
    save_crash_reports "crash-examples/$type"
    run_launch_into "crash-examples/$type/report" crash-report --sessionTimeout 3600 --restorePersistedSession false
  done
  ASSERTION_FILTER=(--filter CrashExamplesTests)
else
  # The tags are listed in Tests/IntegrationTests/Shared/IntegrationLaunch.swift,
  # and LaunchCoverageTests fails when one of them doesn't run here. Keep the
  # session configs in sync with Tests/IntegrationTests/Assertions/SessionConfigTests.swift.
  run_launch main
  run_launch max-lifetime --sessionTimeout 60 --maxLifetime 3
  run_launch restore-first --sessionTimeout 3600 --restorePersistedSession true
  run_launch restore-second --sessionTimeout 3600 --restorePersistedSession true
  run_launch no-restore --sessionTimeout 3600 --restorePersistedSession false
  # Each in a fresh session, so the crash report is emitted in a different session
  # from the one that crashed.
  run_launch crash --sessionTimeout 3600 --restorePersistedSession false
  save_crash_reports crash
  run_launch crash-report --sessionTimeout 3600 --restorePersistedSession false
  # A second crash, reported with on-device symbol names instead of the default style.
  run_launch_into symbolicated/crash crash --sessionTimeout 3600 --restorePersistedSession false
  run_launch_into symbolicated/crash-report crash-report --sessionTimeout 3600 --restorePersistedSession false --reportStyle symbolicated
  run_launch log-limits --sessionTimeout 3600 --restorePersistedSession false
  # One session for the whole walk, so its navigation sequence numbers run unbroken.
  run_launch screen-navigation --sessionTimeout 3600 --restorePersistedSession false
  run_launch hn-browse --sessionTimeout 3600 --restorePersistedSession false
  run_launch network-shapes --sessionTimeout 3600 --restorePersistedSession false
  run_launch background-flush --sessionTimeout 3600 --restorePersistedSession false
  run_launch collector-down --sessionTimeout 3600 --restorePersistedSession false
  run_launch hang-and-pressure --sessionTimeout 3600 --restorePersistedSession false
  # Same 200/404/500 requests as `main`, with stable HTTP semantic conventions.
  # Last so the persisted-session and crash launches keep their order, and
  # before the AppStart launches below, which reinstall the app.
  run_launch main-stable --sessionTimeout 2 --restorePersistedSession false --httpSemanticConvention stable
  # AppStart: a warm launch followed by a resume, a late installation with an
  # interrupted activation, a background launch, and the cold first launch after
  # an update. `main` above is the cold first launch after installation.
  # Prewarming isn't covered: setting ActivePrewarm makes the system hold the
  # process before main() until a real launch resumes it, which never comes.
  run_launch app-start-resume
  run_launch app-start-late-install
  run_launch app-start-background
  # Xcode inserts libraries ahead of the app in dyld's image list, so this launch has one too.
  SIMCTL_CHILD_DYLD_INSERT_LIBRARIES="$(xcrun simctl getenv "$SIMULATOR_UDID" IPHONE_SIMULATOR_ROOT)/usr/lib/libLogRedirect.dylib" \
    run_launch app-start-mincore
  install_new_build
  run_launch app-start-update
  # Copies the same original build, so this reinstalls the build just launched.
  install_new_build
  run_launch app-start-reinstall
  # Last, because the UI test installs the app again.
  run_launch gestures
fi

log "Collected files"
find "$OUTPUT_DIR" -type f | sort

log "Running assertions"
# Originally contributed by Cody Mitchell (@SproutSeeds)
OTEL_INTEGRATION_OUTPUT_DIR="$OUTPUT_DIR" swift test --package-path "$INTEGRATION_DIR" ${ASSERTION_FILTER[@]+"${ASSERTION_FILTER[@]}"} 2>&1 | sed '/warning:/d'

log "Integration tests passed"
