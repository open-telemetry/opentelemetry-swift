# Instrumentation performance tests

These tests run instrumentations in a real iOS app while Apple performance
tools observe their impact on the main run loop.

`Scripts/check-instrumentation-hangs.sh` launches HackerNewsDemo in a focused
mode that installs only `URLSessionInstrumentation`. It records the launch with
xctrace's Time Profiler template, which includes the Hangs instrument, and
fails when the exported `potential-hangs` table contains an event. The xctrace
recording and XML exports are kept in `Tests/PerformanceTests/out/` for
diagnosis.

Build and run it with:

```shell
make instrumentation-hangs-ios
```

Requirements: Xcode with an iOS simulator, and `jq` for simulator resolution.
Pass `--simulator <udid>` directly to the script to select a simulator.
