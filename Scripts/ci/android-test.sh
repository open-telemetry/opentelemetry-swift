#!/bin/bash
set -euo pipefail

# Runs the test bundles staged by android-build.sh on the connected Android device.
#
# Usage: Scripts/ci/android-test.sh [<staging-dir>]
#   staging-dir: defaults to .build/android-tests

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
STAGING_DIR="${1:-$PROJECT_ROOT/.build/android-tests}"
DEVICE_DIR="/data/local/tmp/opentelemetry-swift-tests"

shopt -s nullglob
RUNNERS=("$STAGING_DIR"/*-test-runner)
if [[ ${#RUNNERS[@]} -eq 0 ]]; then
  echo "error: no test runners found in $STAGING_DIR" >&2
  exit 1
fi

trap 'adb shell "rm -rf $DEVICE_DIR"' EXIT
adb shell "rm -rf $DEVICE_DIR && mkdir -p $DEVICE_DIR/home"
adb push "$STAGING_DIR/runtime/." "$DEVICE_DIR/"

FAILED=()
for runner in "${RUNNERS[@]}"; do
  bundle="$(basename "$runner" -test-runner)"
  echo "==> $bundle"
  # One bundle at a time: together they overflow the emulator's default data partition.
  adb push "$runner" "$STAGING_DIR/$bundle.so" "$DEVICE_DIR/"
  # adb shell has no writable home directory, which the persistence tests need.
  adb shell "cd $DEVICE_DIR && chmod +x $bundle-test-runner && HOME=$DEVICE_DIR/home ./$bundle-test-runner" || FAILED+=("$bundle")
  adb shell "rm $DEVICE_DIR/$bundle-test-runner $DEVICE_DIR/$bundle.so"
done

if [[ ${#FAILED[@]} -gt 0 ]]; then
  echo "error: ${#FAILED[@]} of ${#RUNNERS[@]} test bundles failed: ${FAILED[*]}" >&2
  exit 1
fi
echo "==> All ${#RUNNERS[@]} test bundles passed"
