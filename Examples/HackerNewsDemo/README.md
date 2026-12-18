# Hacker News Demo

Special thanks to maintainers of the HackerNews API! Checkout their work https://github.com/HackerNews/API

## Getting Started

Open `HackerNewsDemo.xcodeproj` and run the `HackerNewsDemo` scheme. Telemetry is configured in `HackerNewsDemo/Telemetry.swift` and exported over OTLP/HTTP to `http://localhost:4318` (see `Examples/OTLP HTTP Exporter` for a collector setup).

To view the telemetry in Grafana, see [`Examples/GrafanaDashboard`](../GrafanaDashboard).

Instrumentation used from this repo:

- `URLSessionInstrumentation` - spans for every Hacker News API request
- `Sessions` - session IDs on spans/logs plus session start/end events
- `Users` - a persistent `user.hash` on every span and log, set from a raw identifier in Settings
- `Vitals` - `process.cpu.utilization` with its numerator and denominator, `process.memory.usage` and, on a device, `hw.battery.charge`, with `thread.id` and `thread.is_main`, on every span and log except the launch spans and crash reports, which are about an earlier time
- `ResourceExtension` - device/OS/process/app resource attributes
- `Crash` - KSCrash crash reports, sent as `device.crash` logs on the next launch with the session the crash happened in
- `AppLifecycleInstrumentation` - a `device.app.lifecycle` event with `ios.app.state` at launch and on every app state change
- `MincoreLaunchInstrumentation` - an `app.start` span for every launch (`app.start.type` = `cold`, `warm` or `prewarmed`) and an `app.resume` span for every resume, each with a child span per phase, ending at the first frame
- `OpenTelemetryProtocolExporterHTTP` - OTLP/HTTP trace and log export

Not yet available natively (tracked as `TODO` comments in `Telemetry.swift` and `SettingsView.swift`): app hang and UIKit/SwiftUI view instrumentation. The Settings row that depends on these (Trigger App Hang) is shown grayed out with a "Coming soon" badge; the picker views stay in `SettingsView.swift` for when the instrumentations land.

1. The `Home` tab is built entirely with UIKit, and each post/comment involved triggers a separate HTTP request.
2. The `Telemetry` tab shows what the SDK produced in this launch, with no collector needed.
3. The `Settings` tab is built with SwiftUI.

## Telemetry tab

The `Telemetry` tab shows the spans, logs and events the SDK handed to its exporters in this launch, with no collector needed. `TimelineSpanProcessor` and `TimelineLogRecordProcessor` copy each record into `TelemetryTimeline`, which keeps a bounded window of the newest records and running statistics for every record since the last clear. The tab shows what the SDK handed to its exporters, not what reached a collector, so exporter and OTLP encoding problems show up only in the collector.

```
span  ─▶ Session ─▶ User ─▶ Vitals ─▶ BatchSpanProcessor ─▶ exporter
                                   └▶ TimelineSpanProcessor ─┐   (on start and on end)
log   ─▶ Session ─▶ User ─▶ Vitals ─▶ TimelineLogRecordProcessor ─▶ BatchLogRecordProcessor ─▶ exporter
                                                             │
               utility queue: build entries ◀────────────────┘   (at most every 0.2 s)
                                │
               main queue: window + aggregates ─▶ Raw, Aggregated, floating bar
```

`Session`, `User` and `Vitals` stand for their span and log record processors. Vitals skips launch spans and crash reports, which still reach the timeline.

### Instance properties

`TelemetryTimeline.shared`
: The one timeline the processors and views share.

`capacity`
: How many records the window holds. Older records drop out and count in `droppedCount`. A span that drops out while in flight stays out when it ends. At most `TelemetryTimeline.inFlightTrackingCapacity` spans in flight are tracked; past that the oldest are untracked, counted in the summary, and their ends count nowhere, like the end of a span that started before a Clear.

`entries`
: The window, newest first.

`aggregates`, `total`
: Count, errors, in-flight spans, durations and records per second for each kind of record, nested under the parent span's kind, and for all records. Numbers and ids in names are masked, so `Generated Span 12 of 500` and `Generated Span 13 of 500` count as one kind. p50 and p95 cover each kind's latest `TimelineAggregate.durationSampleSize` durations; the counts cover every record. At most `TelemetryTimeline.aggregateCapacity` kinds count apart; records of any further kind count together by record kind, as `Other spans`, `Other logs` or `Other events`. A span counts under the name it started with; Raw shows a later rename.

`pausedSnapshot`
: The state the tab froze at when paused. Records keep arriving underneath.

`isBarEnabled`
: Whether the floating bar shows the latest record above every screen, sheets included.

### Instance methods

`enqueue(span:change:)`, `enqueue(log:)`
: Hand a record over from any thread. The processors call these and do nothing else on the caller's thread.

`togglePause()`
: Freezes or resumes the tab.

`refresh()`
: Applies records not yet applied, without waiting for the next flush, and moves a paused tab's snapshot up to now. The tab stays paused. Pulling down on the tab calls it.

`clear()`
: Empties the window, the statistics and any records not yet applied. A paused tab stays paused.

### Views

- `Raw` lists spans, logs and events, newest first by timestamp. Each span nests under its parent and each log record under the span it was emitted in. Consecutive top-level records of one kind, each within a second of the previous one, collapse into one burst row. Rows deeper than `TreeRow.maximumIndent` levels stay at that indent and show their depth.
- `Aggregated` shows totals, records per second over the last `TimelineAggregate.windowSeconds` seconds, and one row per kind.
- Tap a record for its attributes, span events, trace waterfall and OTLP/JSON.
- Tap the floating bar for the latest records. `Open timeline` closes any sheet and opens the tab, on `Events` when the latest record is an event and on `All` when the current filter would hide it.

### Specifications

- [OTLP/JSON](https://opentelemetry.io/docs/specs/otlp/#json-protobuf-encoding): hex trace and span ids, integer enums.
- [Session](https://opentelemetry.io/docs/specs/semconv/general/session/) and [HTTP](https://opentelemetry.io/docs/specs/semconv/http/http-spans/) semantic conventions, for the attributes the rows summarize.

### Compatibility

iOS 16 and later, like the app. Built and run on the iOS simulator; load tests of 1,000 records stayed responsive.

### See also

- `Telemetry.swift`, which registers the processors.
- `Sessions` and `URLSessionInstrumentation`, the sources of most records.

## HackerNewsViewController

<table>
<tr>
<td width="600px" style="vertical-align: top;">

**HackerNewsViewController** - this is the root home tab controller responsible for showing the list of stories.

**Actions:**

1. Scroll up to refresh
2. Scroll down to infinite scroll
3. Click on "top", "best", or "new" to switch the ranking algorithm
4. Click on "three dots" icon to share the story link
5. Click on story title to navigate to see the full discussion thread
6. Click on username to navigate to a user view

</td>
<td width="300px" style="vertical-align: top;">

<img src="img/HackerNewsViewController.png" width="300">

</td>
</tr>
</table>

## CommentsViewController

<table>
<tr>
<td width="600px" style="vertical-align: top;">

**CommentsViewController** - this view is responsible for showing the full comment thread for a particular story in hierarchical and collapsible tree-format.

**Actions:**

1. Scroll up to refresh
2. Scroll down to infinite scroll
3. Click on "new" or "hot" to change the ranking algorithm.
4. Click on load replies to fetch more replies, which will trigger additional HTTP requests
5. Click on the arrow on the top right corner of each post to collapse an individual comment thread
6. Click on username to navigate to UserView
7. Click on the link to open the article in a browser

</td>
<td width="300px" style="vertical-align: top;">

<img src="img/CommentsViewController.png" width="300">

</td>
</tr>
</table>

## UserViewController

<table>
<tr>
<td width="600px" style="vertical-align: top;">

**UserViewController** - this view is responsible for showing details about a particular user, in addition to any recent stories or comments that they have posted.

**Actions:**

1. The comments and story components are re-used from the other views described earlier
2. Click on show parent to see more context regarding an individual comment, and will navigate you to ParentCommentViewController. If the parent comment is a story instead of another comment, then you will instead be redirected to CommentsViewController.

</td>
<td width="300px" style="vertical-align: top;">

<img src="img/UserViewController.png" width="300">

</td>
</tr>
</table>

## ParentCommentViewController

<table>
<tr>
<td width="600px" style="vertical-align: top;">

**ParentCommentViewController** - this view is responsible for showing more context about a particular comment, and is only accessible via UserViewController.

**Actions:**

1. The same actions regarding show parent and username apply
2. To navigate backwards, either click on the back button on the top left or swipe left.
3. To clear the navigation stack, click on the home button

</td>
<td width="300px" style="vertical-align: top;">

<img src="img/ParentCommentViewController.png" width="300">

</td>
</tr>
</table>

## Settings Tab

The Settings tab is primarily made with SwiftUI, though the root controller is made with UIKit.

### SettingsHostingController

<table>
<tr>
<td width="600px" style="vertical-align: top;">

**SettingsHostingController** - this is the root view responsible for the Settings tab

**Actions:**

1. Click on Tap to configure for "Load Test" to generate custom logs and spans
2. Click on "Trigger App Crash" to crash the app on purpose; the crash is reported as a `device.crash` log the next time the app launches
3. Click on "CPU Test" or "Memory Test" to load the CPU or allocate memory, ramping between the minimum and maximum you set; the sheet shows live values and progress, the test goes on after you close it, with its progress in a toast on every screen, and a log each second carries `process.cpu.utilization` and `process.memory.usage`
4. See every attribute `Vitals` stamps, and the resource's `process.pid`, in "Vitals", updated each second; "unavailable" means the attribute is left off, as the battery is in the simulator
5. "Trigger App Hang" is grayed out with a "Coming soon" badge until the matching instrumentation exists

</td>
<td width="300px" style="vertical-align: top;">

<img src="img/SettingsViewController.png" width="300">

</td>
</tr>
</table>

### HangPickerView

<table>
<tr>
<td width="600px" style="vertical-align: top;">

**HangPickerView** - this SwiftUI view is responsible for configuring app hangs. Please note that based on Apple recommendation, only app hangs longer than 250 ms are reported.

</td>
<td width="300px" style="vertical-align: top;">

<img src="img/HangPickerView.png" width="300">

</td>
</tr>
</table>

### CrashPickerView

<table>
<tr>
<td width="600px" style="vertical-align: top;">

**CrashPickerView** - this SwiftUI view allows you to cause crashes of various types: Swift runtime traps (force unwrap, index out of bounds, `fatalError`, divide by zero), a stack overflow, an uncaught NSException and a bad memory access. The crash happens after a short countdown, and the `Crash` instrumentation reports it as a `device.crash` log the next time the app launches, with the session it happened in. The same crash types are defined in `CrashType.swift` and used by `Scripts/run-integration-tests.sh --crash-examples`.

</td>
<td width="300px" style="vertical-align: top;">

<img src="img/CrashPickerView.png" width="300">

</td>
</tr>
</table>

### UserIdEditorView

<table>
<tr>
<td width="600px" style="vertical-align: top;">

**UserIdEditorView** - Set the user in each way `Users` offers. It shows the live `user.hash`, and after each change the hash before and after, the hash a new span carries, and whether a raw identifier was stored.

**Actions:**

1. Enter an account ID, an email or both, and click on "Set Hashed User" for `setHashedUser`
2. Click on "Reset" to sign out

</td>
<td width="300px" style="vertical-align: top;">

<img src="img/UserIdEditorView.png" width="300">

</td>
</tr>
</table>