#!/bin/bash
set -euo pipefail

# Records a focused HackerNewsDemo launch with xctrace and fails if Apple's
# Hangs instrument reports URLSession instrumentation setup blocking the main
# run loop.

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INTEGRATION_DIR="$PROJECT_ROOT/Tests/IntegrationTests"
PERFORMANCE_DIR="$PROJECT_ROOT/Tests/PerformanceTests"
OUTPUT_DIR="${OTEL_PERFORMANCE_OUTPUT_DIR:-$PERFORMANCE_DIR/out}"
DERIVED_DATA="${DERIVED_DATA:-$INTEGRATION_DIR/.derivedData}"
APP_SCHEME="HackerNewsDemo"
APP_BUNDLE_ID="io.opentelemetry.HackerNewsDemo"
APP_PATH="$DERIVED_DATA/Build/Products/Debug-iphonesimulator/$APP_SCHEME.app"
LAUNCH_ARGUMENT="--urlSessionInstrumentationHangTest"
TRACE_PATH="$OUTPUT_DIR/url-session-instrumentation.trace"
TOC_PATH="$OUTPUT_DIR/trace-toc.xml"
HANGS_PATH="$OUTPUT_DIR/potential-hangs.xml"
RECORDING_DURATION="${XCTRACE_RECORDING_DURATION:-5s}"

SIMULATOR_UDID=""
SKIP_BUILD=false

while [[ $# -gt 0 ]]; do
  case $1 in
    --simulator) SIMULATOR_UDID="$2"; shift 2 ;;
    --skip-build) SKIP_BUILD=true; shift ;;
    -h|--help)
      sed -n '3,7p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) echo "Unknown option $1" >&2; exit 1 ;;
  esac
done

if [[ -z "$SIMULATOR_UDID" ]]; then
  SIMULATOR_UDID="$("$PROJECT_ROOT/Scripts/ci/resolve-simulator.sh" iOS)"
fi

if [[ "$SKIP_BUILD" == false ]]; then
  DERIVED_DATA="$DERIVED_DATA" "$PROJECT_ROOT/Scripts/run-integration-tests.sh" \
    --simulator "$SIMULATOR_UDID" --build-only
fi
[[ -d "$APP_PATH" ]] || { echo "App not found at $APP_PATH" >&2; exit 1; }

cleanup() {
  xcrun simctl terminate "$SIMULATOR_UDID" "$APP_BUNDLE_ID" >/dev/null 2>&1 || true
}
trap cleanup EXIT

mkdir -p "$OUTPUT_DIR"
rm -rf "$TRACE_PATH"
rm -f "$TOC_PATH" "$HANGS_PATH"

echo "==> Booting simulator $SIMULATOR_UDID"
xcrun simctl boot "$SIMULATOR_UDID" >/dev/null 2>&1 || true
xcrun simctl bootstatus "$SIMULATOR_UDID" -b

echo "==> Installing $APP_BUNDLE_ID"
xcrun simctl terminate "$SIMULATOR_UDID" "$APP_BUNDLE_ID" >/dev/null 2>&1 || true
xcrun simctl uninstall "$SIMULATOR_UDID" "$APP_BUNDLE_ID" >/dev/null 2>&1 || true
xcrun simctl install "$SIMULATOR_UDID" "$APP_PATH"

echo "==> Recording URLSession instrumentation setup with xctrace"
xcrun xctrace record \
  --template "Time Profiler" \
  --device "$SIMULATOR_UDID" \
  --time-limit "$RECORDING_DURATION" \
  --output "$TRACE_PATH" \
  --no-prompt \
  --launch -- "$APP_BUNDLE_ID" "$LAUNCH_ARGUMENT"

xcrun xctrace export --input "$TRACE_PATH" --toc --output "$TOC_PATH"

TARGET_COUNT="$(/usr/bin/xmllint --xpath \
  "count(//process[@name='$APP_SCHEME'])" "$TOC_PATH")"
if [[ "$TARGET_COUNT" == "0" ]]; then
  echo "xctrace did not record the $APP_SCHEME process" >&2
  exit 1
fi

SCHEMA_COUNT="$(/usr/bin/xmllint --xpath \
  "count(//table[@schema='potential-hangs'])" "$TOC_PATH")"
if [[ "$SCHEMA_COUNT" == "0" ]]; then
  echo "The Time Profiler trace did not expose the potential-hangs table" >&2
  exit 1
fi

xcrun xctrace export \
  --input "$TRACE_PATH" \
  --xpath "/trace-toc/run[@number='1']/data/table[@schema='potential-hangs']" \
  --output "$HANGS_PATH"

HANG_COUNT="$(/usr/bin/xmllint --xpath 'count(//row)' "$HANGS_PATH")"
if [[ "$HANG_COUNT" != "0" ]]; then
  echo "xctrace detected $HANG_COUNT potential hang(s) during URLSession instrumentation setup" >&2
  exit 1
fi

echo "==> No URLSession instrumentation setup hangs detected"
