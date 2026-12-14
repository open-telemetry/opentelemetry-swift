# Screen Instrumentation

Status: experimental. Names may change in any release. Conventions are at `development` stability in the [federated registry](../SemanticConventions/model/swift/screen.yaml). See [Limits and testing](docs/limits.md).

The **`ScreenTracker`** class answers two questions about the screens a user sees: where the user went, and how long each screen took to draw. An event answers the first and a span the second. The tracker also stamps `app.screen.name` on every other span and log record.

`ScreenInstrumentation.install(configuration:)` creates the tracker. Two front ends in this module feed it:

- [**UIKit**](UIKit/README.md): reports every view controller by swizzling, unless `configuration.uiKit` is `nil`.
- [**SwiftUI**](SwiftUI/README.md): reports views marked with a modifier. Swizzles nothing, and works without `install`.

The tracker's own code imports neither UIKit nor SwiftUI. Each front end documents its own lifecycle. iOS is the primary platform.

A user's journey, as events and spans:

![A user journey across two sessions. On screen: Stories, Comments, Stories in session a2b7, then Settings in session 9f1c after a timeout. Events: four app.navigation.complete records numbered 1, 2, 3, then 1 again in the new session, each naming the destination and the previous screen. Spans: time_to_first_draw for Stories, Comments and Settings, and none for the pop back.](img/screen-navigation.svg)

One push, close up: where the event and the span end for each front end.

![Two rows for one push. UIKit: the span runs from viewDidLoad through viewWillAppear to the first frame; the push transition follows, and the event fires at viewDidAppear. SwiftUI: the span runs from ScreenTraceView built to the first frame, and the event fires at onAppear, inside the span.](img/screen-push-timing.svg)

## Concepts

### Navigation

A navigation is a change of the current screen. Each one emits an [`app.navigation.complete`](#appnavigationcomplete) event naming the screen reached and the screen left. In order, the events trace the user's path; the gaps between them give the time spent on each screen. A pop back counts like any other move. Setting the current screen to itself emits nothing, so a redisplay is not a navigation.

Both front ends report into one stack in the tracker. Each screen is an entry, held weakly through the view controller or SwiftUI state that shows it, and the current screen is the one that appeared most recently among those still visible. So a screen leaving, however it leaves, makes the one beneath it current again, whichever front end reported either: a dismissed sheet reveals its presenter even though neither UIKit nor SwiftUI tells the presenter it reappeared. And a late report from one front end never replaces a newer screen from the other. When a front end can tell how the user got there, the event says so in `app.navigation.type`.

`recordsNavigation: false` stops the front ends' events. The stack still runs, so spans and log records still carry the right `app.screen.name`, and `setCurrent` still emits.

Each event carries `app.navigation.sequence`, its position within the session: 1, 2, 3 and so on. A gap in the numbers within one `session.id` means events were lost. The count persists with the session's identifier, so it continues after a restart that resumes the session, and starts again at 1 in a new one.

### Navigation types

`app.navigation.type` takes one of these values, and is absent when the front end cannot tell. They extend the W3C Navigation API's `push`, `replace` and `traverse`, which cannot tell a back step from a jump, a sheet from a push, or a tab change from either.

| Value     | What happened                                                            | Stack              |
| --------- | ------------------------------------------------------------------------ | ------------------ |
| `initial` | The first screen of the process appeared                                 | `[] → [a]`         |
| `push`    | A new screen went on top                                                 | `[a] → [a, b]`     |
| `pop`     | The top screen left, revealing the one beneath                           | `[a, b] → [a]`     |
| `pop_to`  | Several screens left at once, revealing an earlier one                   | `[a, b, c] → [a]`  |
| `replace` | The top screen was swapped; the rest stayed                              | `[a, b] → [a, c]`  |
| `reset`   | Every screen was replaced                                                | `[a, b] → [x]`     |
| `modal`   | A sheet or full-screen cover was shown                                   | `[a] → [a, sheet]` |
| `dismiss` | A sheet or cover was dismissed, revealing its presenter                  | `[a, sheet] → [a]` |
| `switch`  | An existing screen became current and nothing left, such as a tab change | `[a, b] → [b, a]`  |

Each front end detects a different set. ✓ means detected; a blank means the event carries no type.

| Value     | UIKit | SwiftUI                                | SwiftUI with opt-in modifiers | `setCurrent` |
| --------- | :---: | :------------------------------------: | :---------------------------: | :----------: |
| `initial` | ✓     | ✓                                      | ✓                             | ✓            |
| `push`    | ✓     | ✓                                      | ✓                             | if passed    |
| `pop`     | ✓     | ✓                                      | ✓                             | if passed    |
| `pop_to`  | ✓     | ✓                                      | ✓                             | if passed    |
| `replace` | ✓     |                                        | ✓, with `.id(route)`          | if passed    |
| `reset`   | ✓     |                                        | ✓, with `.id(route)`          | if passed    |
| `modal`   | ✓     | ✓, when UIKit presents it; else `push` | ✓                             | if passed    |
| `dismiss` | ✓     | ✓, when UIKit dismisses it; else `pop` | ✓                             | if passed    |
| `switch`  | ✓     | first visit as `push`                  | ✓                             | if passed    |

See [UIKit](UIKit/README.md#navigation-types) and [SwiftUI](SwiftUI/README.md#navigation-types) for how each detects them and what each misses.

### Time to first draw

Time to first draw measures how long one screen instance took to arrive: from loading to the first frame that shows it. Each instance records one [`app.screen.time_to_first_draw`](#appscreentime_to_first_draw) span. A screen the user returns to is already drawn, so it records nothing.

### How the two differ

The first diagram above shows the difference over a journey: four navigations, three spans.

|                                    | `app.navigation.complete`  | `app.screen.time_to_first_draw` |
| ---------------------------------- | -------------------------- | ------------------------------- |
| Signal                             | Log record                 | Span                            |
| Answers                            | Where did the user go?     | How fast did the screen arrive? |
| Recorded when                      | The current screen changes | A screen instance first draws   |
| First appearance of a screen       | ✓                          | ✓                               |
| Pop back to a screen               | ✓                          | —                               |
| New instance of the current screen | ✓, when the type is known  | ✓                               |
| `setCurrent` without a front end   | ✓                          | —                               |
| `recordsTimeToFirstDraw: false`    | ✓                          | Only from `recordTimeToFirstDraw` |
| `recordsNavigation: false`         | Only from `setCurrent`     | ✓                               |
| Duration                           | —                          | ✓                               |
| Previous screen                    | ✓                          | —                               |
| Position in the session            | ✓                          | —                               |
| Trace sampling                     | Does not apply             | Applies                         |

The timestamps differ too, as the second diagram above shows. Even on a first appearance, the event and the end of the span fall at different moments, in a different order for each front end:

- **UIKit** ends the span at the first frame after `viewWillAppear(_:)`, then emits the event at `viewDidAppear(_:)`, after the push transition.
- **SwiftUI** emits the event at `onAppear`, then ends the span at the next frame. On macOS and watchOS, which have no display link, both fall at `onAppear`.

Read arrival time from the event and drawing time from the span. Neither timestamp stands in for the other.

## Usage

`ScreenTrackerProvider` holds the one tracker the processors and front ends share. `install` registers it; before that, the first caller creates one with the default configuration.

```swift
import OpenTelemetryApi
import OpenTelemetrySdk
import ScreenInstrumentation

// 1. Stamp app.screen.name on every span and log record.
let tracerProvider = TracerProviderBuilder()
  .add(spanProcessor: ScreenSpanProcessor())
  .add(spanProcessor: BatchSpanProcessor(spanExporter: spanExporter))
  .build()
let loggerProvider = LoggerProviderBuilder()
  .with(processors: [
    ScreenLogRecordProcessor(nextProcessor: BatchLogRecordProcessor(logRecordExporter: logExporter))
  ])
  .build()
OpenTelemetry.registerTracerProvider(tracerProvider: tracerProvider)
OpenTelemetry.registerLoggerProvider(loggerProvider: loggerProvider)

// 2. Install, before the first screen appears.
ScreenInstrumentation.install(configuration: .init(recordsTimeToFirstDraw: false))

// 3. Report screens no front end sees.
let tracker = ScreenTrackerProvider.getInstance()
tracker.setCurrent(screen: "Checkout") // a manual screen
print(tracker.currentScreen ?? "nil") // "Checkout"
```

Put `ScreenSpanProcessor` before the exporter, and wrap the exporter in `ScreenLogRecordProcessor`, so the attribute is set before batching. Both processors read the shared tracker at each span or log record unless given one, so the tracker `install` registers still reaches them. See [Setup](docs/setup.md).

### Records about the past

The processors stamp the screen visible now, so a record about an earlier time names the wrong screen: a [crash](../Crash/README.md) reported on the next launch, a [MetricKit](../MetricKit/README.md) payload, a span given a start time in the past, such as [`app.start`](../AppLaunch/README.md). Set `app.screen.name` on such a record, which the processors leave alone, or keep it from them. The [HackerNews demo](../../../Examples/HackerNewsDemo/HackerNewsDemo/Telemetry.swift) keeps the launch spans and crash reports from them by instrumentation scope, as it does for [Vitals](../Vitals/README.md#records-about-the-past).

## Static methods

<dl>
<dt><code>ScreenInstrumentation.install(configuration:)</code></dt>
<dd>Creates and registers the shared tracker, and swizzles <code>UIViewController</code> when <code>configuration.uiKit</code> is set. Only the first call takes effect. Call it on the main thread, after registering the providers and before the first screen appears.</dd>
</dl>

## Instance properties

### `ScreenInstrumentationConfiguration`

Each setting stops the instrumentation itself, not only its output: with a signal off, nothing is swizzled and no frame is read for it. Calls the app makes itself always record.

<dl>
<dt><code>recordsNavigation</code></dt>
<dd>Whether the front ends emit <code>app.navigation.complete</code>. Defaults to <code>true</code>. Off, the stack still names the current screen, and UIKit swizzles none of the container calls that only label a navigation.</dd>
<dt><code>recordsTimeToFirstDraw</code></dt>
<dd>Whether the front ends record <code>app.screen.time_to_first_draw</code>. Defaults to <code>true</code>. Off, UIKit swizzles neither <code>viewDidLoad</code> nor <code>viewWillAppear(_:)</code>, and neither front end reads a frame.</dd>
<dt><code>uiKit</code></dt>
<dd>How <a href="UIKit/README.md#instance-properties">UIKit screens</a> are tracked, or <code>nil</code> to swizzle nothing. Defaults to <code>UIKitOptions()</code>.</dd>
</dl>

### `ScreenTracker`

<dl>
<dt><code>currentScreen</code> <em>Read only</em></dt>
<dd>The screen the user sees, or <code>nil</code> before the first appears.</dd>
<dt><code>currentScreenType</code> <em>Read only</em></dt>
<dd>What reported <code>currentScreen</code>: <code>.uikit</code>, <code>.swiftui</code> or <code>.manual</code>, or <code>nil</code> before the first screen appears.</dd>
<dt><code>previousScreen</code> <em>Read only</em></dt>
<dd>The screen before <code>currentScreen</code>, or <code>nil</code>.</dd>
<dt><code>recordsNavigation</code>, <code>recordsTimeToFirstDraw</code> <em>Read only</em></dt>
<dd>The configuration <code>install</code> was given.</dd>
</dl>

## Instance methods

<dl>
<dt><code>setCurrent(screen:type:navigation:timestamp:attributes:)</code></dt>
<dd>Sets the current screen, emits <code>app.navigation.complete</code> whatever <code>recordsNavigation</code> says, and posts <code>ScreenChangeNotification</code>. Does nothing if the screen is already current and no <code>navigation</code> is given; with one, the event is emitted anyway, because a push of a second instance of the same screen is still a navigation. Pass <code>navigation</code> when the app knows how the user got there. Call it for screens no front end reports, such as a game's scenes or a custom container. The screen goes on the stack like any other: a front end's screen that appears later covers it, and leaving reveals it again. Each call replaces the last manual screen. <code>type</code> defaults to <code>.manual</code>, so <code>setCurrent(screen: "Checkout")</code> reports a <code>manual</code> screen under the <code>io.opentelemetry.screen</code> scope. A manual screen counts in <code>app.navigation.sequence</code> like any other.</dd>
<dt><code>recordTimeToFirstDraw(screen:type:loadTime:drawTime:attributes:)</code></dt>
<dd>Records one span from <code>loadTime</code> to <code>drawTime</code>, whatever <code>recordsTimeToFirstDraw</code> says. Call it once per screen instance.</dd>
</dl>

## Events

### `app.navigation.complete`

One log record per navigation, shaped as in [OpenTelemetry Android](https://github.com/open-telemetry/opentelemetry-android/blob/main/semconv/model/android/events.yaml). A pop back emits one. Setting the current screen to itself emits none, unless the navigation type is known.

#### Event properties

<dl>
<dt>Event name</dt>
<dd><code>app.navigation.complete</code>.</dd>
<dt>Instrumentation scope</dt>
<dd><code>io.opentelemetry.screen.uikit</code> for a UIKit screen, <code>io.opentelemetry.screen.swiftui</code> for a SwiftUI one, <code>io.opentelemetry.screen</code> for a manual one.</dd>
<dt>Timestamp</dt>
<dd>When the screen became current. UIKit: <code>viewDidAppear(_:)</code>, or the dismissed screen's <code>viewDidDisappear(_:)</code> for a dismissal. SwiftUI: <code>onAppear</code> for a new screen, or the removed screen's <code>onDisappear</code> for a pop. Manual: the <code>timestamp</code> passed to <code>setCurrent</code>.</dd>
</dl>

#### Attributes

<dl>
<dt><code>app.navigation.destination.name</code> <em>Required</em></dt>
<dd>The screen reached. Equals <code>app.screen.name</code>, as in OpenTelemetry Android.</dd>
<dt><code>app.screen.previous.name</code> <em>Conditionally required</em></dt>
<dd>The screen left. Absent on the first navigation, which has no screen before it.</dd>
<dt><code>app.screen.type</code> <em>Required</em></dt>
<dd><code>uikit</code>, <code>swiftui</code>, or <code>manual</code> for a screen the app reported through <code>setCurrent</code>.</dd>
<dt><code>app.navigation.type</code> <em>Conditionally required</em></dt>
<dd>How the user got there, from the <a href="#navigation-types">navigation types</a>. <code>initial</code> on the first navigation of the process, whatever reported it. Absent when the front end cannot tell.</dd>
<dt><code>app.navigation.sequence</code> <em>Required</em></dt>
<dd>The navigation's position within the session, starting at 1. Read from the tracker's <code>SessionManager</code>, the shared one unless given another. Persisted in <code>UserDefaults</code> under one key, which a new session overwrites.</dd>
<dt><code>session.id</code>, <code>session.previous_id</code>, <code>session.sampling_decision</code> <em>Required</em></dt>
<dd>The session the sequence counts, set by the tracker. <code>SessionLogRecordProcessor</code> and <code>SessionSamplingLogRecordProcessor</code> keep them, so the number and the session agree even when the session changes before the record reaches them. <code>session.previous_id</code> is absent for a session with no predecessor.</dd>
<dt><code>app.screen.name</code> <em>Required</em></dt>
<dd>Set by the tracker to the destination. <code>ScreenLogRecordProcessor</code> keeps it, so another navigation cannot rename the event before it is exported.</dd>
<dt>Custom attributes <em>Optional</em></dt>
<dd>From <code>otelScreen(_:attributes:)</code> or the <code>attributes</code> passed to <code>setCurrent</code>. UIKit adds none.</dd>
</dl>

## Spans

### `app.screen.time_to_first_draw`

One root span per screen instance, with no children. A returning screen records nothing; so does a screen that never appears. If the app enters the background before the first frame, the read is cancelled and the screen records no span: a read restarted at its next appearance would count the time in between.

#### Span properties

<dl>
<dt>Name</dt>
<dd><code>app.screen.time_to_first_draw</code>.</dd>
<dt>Kind</dt>
<dd><code>INTERNAL</code>.</dd>
<dt>Instrumentation scope</dt>
<dd><code>io.opentelemetry.screen.uikit</code> for a UIKit screen, <code>io.opentelemetry.screen.swiftui</code> for a SwiftUI one, <code>io.opentelemetry.screen</code> for one the app records itself with <code>recordTimeToFirstDraw</code>.</dd>
<dt>Start time</dt>
<dd>UIKit: <code>viewDidLoad</code>. SwiftUI: when the parent's <code>body</code> builds the <code>ScreenTraceView</code> value. A screen built before the current screen became current, such as a tab built at launch or a destination built with its link, starts when it is shown instead: <code>viewWillAppear(_:)</code> or <code>onAppear</code>.</dd>
<dt>End time</dt>
<dd>The first frame displayed after the first <code>viewWillAppear(_:)</code> (UIKit) or the first <code>onAppear</code> (SwiftUI). On macOS and watchOS, SwiftUI ends at <code>onAppear</code>. Neither includes the transition animation.</dd>
</dl>

#### Attributes

<dl>
<dt><code>app.screen.name</code> <em>Required</em></dt>
<dd>UIKit: the class name, or <code>customScreenName</code>. SwiftUI: the <code>otelScreen</code> name.</dd>
<dt><code>app.screen.type</code> <em>Required</em></dt>
<dd><code>uikit</code>, <code>swiftui</code>, or <code>manual</code>.</dd>
<dt>Custom attributes <em>Optional</em></dt>
<dd>From <code>otelScreen(_:attributes:)</code> or the <code>attributes</code> passed to <code>recordTimeToFirstDraw</code>. UIKit adds none.</dd>
</dl>

Both front ends end the span at the first frame displayed, read from the display link, so UIKit and SwiftUI durations compare. The first frame is the second display-link refresh after the read starts: a frame committed before one refresh is displayed at the next. [App Launch](../AppLaunch/README.md) reads `app.start`'s end the same way, with the same code. See [UIKit](UIKit/README.md#appscreentime_to_first_draw) and [SwiftUI](SwiftUI/README.md#appscreentime_to_first_draw) for the lifecycle inside each.

## Specifications

All names are generated: `app.screen.name` as `SemanticConventions.App.screenName`, the rest as `FederatedSemanticConventions`.

| Name                              | Kind      | Specification                                                                                                                        |
| --------------------------------- | --------- | ------------------------------------------------------------------------------------------------------------------------------------ |
| `app.screen.name`                 | Attribute | [OpenTelemetry semantic conventions](https://opentelemetry.io/docs/specs/semconv/registry/attributes/app/)                           |
| `app.navigation.complete`         | Event     | [`screen.yaml`](../SemanticConventions/model/swift/screen.yaml), from OpenTelemetry Android                                          |
| `app.navigation.destination.name` | Attribute | [`screen.yaml`](../SemanticConventions/model/swift/screen.yaml), from OpenTelemetry Android                                          |
| `app.screen.previous.name`        | Attribute | [`screen.yaml`](../SemanticConventions/model/swift/screen.yaml), from OpenTelemetry Android                                          |
| `app.navigation.sequence`         | Attribute | [`screen.yaml`](../SemanticConventions/model/swift/screen.yaml), Swift only                                                          |
| `app.navigation.type`             | Attribute | [`screen.yaml`](../SemanticConventions/model/swift/screen.yaml), Swift only; values extend the W3C Navigation API's `navigationType` |
| `app.screen.type`                 | Attribute | [`screen.yaml`](../SemanticConventions/model/swift/screen.yaml), Swift only                                                          |
| `app.screen.time_to_first_draw`   | Span      | [`screen-spans.yaml`](../SemanticConventions/model/swift/screen-spans.yaml), Swift only                                              |

The module uses the current names, not the deprecated `screen.name` and `last.screen.name`.

## Compatibility

`ScreenInstrumentation` builds on every platform. Each source reports where it can:

| Source       | Reports screens on                                                         |
| ------------ | -------------------------------------------------------------------------- |
| `setCurrent` | Every platform                                                             |
| UIKit        | [iOS, iPadOS, Mac Catalyst, tvOS, visionOS](UIKit/README.md#compatibility) |
| SwiftUI      | [Every SwiftUI platform](SwiftUI/README.md#compatibility)                  |

Minimums: iOS 15, macOS 12, tvOS 15, watchOS 8, visionOS 1.

## See also

- [UIKit screens](UIKit/README.md)
- [SwiftUI screens](SwiftUI/README.md)
- [Setup](docs/setup.md)
- [Limits and testing](docs/limits.md)
- [App Launch Instrumentation](../AppLaunch/README.md): the first screen's span overlaps `app.start`
- [Sessions](../Sessions/README.md): the other processors that stamp every span and log record
- [OpenTelemetry Android screen conventions](https://github.com/open-telemetry/opentelemetry-android/blob/main/semconv/model/android/registry.yaml)
- [`NavigateEvent.navigationType`](https://developer.mozilla.org/docs/Web/API/NavigateEvent/navigationType): the W3C values `app.navigation.type` extends
- [`PerformanceNavigationTiming`](https://developer.mozilla.org/en-US/docs/Web/API/PerformanceNavigationTiming): the model for this page's layout
