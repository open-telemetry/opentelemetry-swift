# Vitals

Status: experimental. Names may change in any release. The attributes are at `development` stability in this repository's [federated registry](../SemanticConventions/model/swift/vitals.yaml).

The **`VitalsManager`** class reads how hard the app is working the device: the process's CPU use, its memory footprint, and the battery charge. Two processors stamp the readings, and the current thread, on every span and log record, so a slow request can be told apart from a slow request on a busy phone.

![A timeline of five spans. The first, half a second in, carries memory and battery but no CPU. The second, at 2 seconds, carries a CPU reading of 2 seconds used of 8 available, 0.25, for the two seconds before it. The third, half a second later, carries the same cached readings. The fourth comes after the app was suspended until 100 seconds; its CPU window is over a minute long, so it carries no CPU. The fifth, a second later, carries 3 seconds of 4, 0.75, for that second.](img/vitals-timeline.svg)

![Each attribute, the reading behind it, the call that reading makes and the module the call comes from. CPU time used comes from getrusage, and CPU time available from mach_continuous_time and ProcessInfo; utilization is computed from them. Memory comes from task_info. Battery comes from UIKit, or WatchKit on watchOS. The thread comes from pthread_threadid_np and pthread_main_np.](img/vitals-dependencies.svg)

Register both processors, ahead of the exporter:

```swift
import Vitals

VitalsManagerProvider.register(vitalsManager: VitalsManager())

let tracerProvider = TracerProviderBuilder()
  .add(spanProcessor: VitalsSpanProcessor())
  .add(spanProcessor: BatchSpanProcessor(spanExporter: spanExporter))
  .build()
let loggerProvider = LoggerProviderBuilder()
  .with(processors: [
    VitalsLogRecordProcessor(nextProcessor: BatchLogRecordProcessor(logRecordExporter: logExporter))
  ])
  .build()
```

Registering a manager is optional. The processors create a default one at the first span or record, but CPU is measured from when the manager is created.

> [!NOTE]
> By default this module turns on battery monitoring, a setting of the whole app, once. Apple advises to ["enable battery monitoring or proximity sensing only when you need it"](https://developer.apple.com/documentation/uikit/uidevice). Pass `VitalsConfig(enablesBatteryMonitoring: false)` to leave the setting to the app, or `VitalsConfig(battery: false)` to leave the battery out.

Set how long each reading is reused, in seconds, with the configuration:

```swift
VitalsConfig(cpuExpiration: 5, memoryExpiration: 1, batteryExpiration: 60)
```

## Instance properties

Each is `nil`, and its attribute left off, when there is no reading. No value stands in for a missing one.

<dl>
<dt><code>cpu</code> <em>Read only</em></dt>
<dd>A <code>CPUReading</code>: the process's CPU use over one window. Its properties are below.</dd>
<dt><code>cpuUtilization</code> <em>Read only</em></dt>
<dd>Shorthand for <code>cpu?.utilization</code>.</dd>
<dt><code>memoryUsage</code> <em>Read only</em></dt>
<dd>The process's physical footprint, in bytes. Stamped as <code>process.memory.usage</code>.</dd>
<dt><code>batteryCharge</code> <em>Read only</em></dt>
<dd>The fraction of the device's battery charge that remains, from 0 to 1. Stamped as <code>hw.battery.charge</code>.</dd>
</dl>

### `CPUReading`

<dl>
<dt><code>utilization</code> <em>Read only</em></dt>
<dd><code>usedTime</code> over <code>availableTime</code>, from 0 to 1. Stamped as <code>process.cpu.utilization</code>.</dd>
<dt><code>usedTime</code> <em>Read only</em></dt>
<dd>The numerator: CPU time the process used in the window, in seconds. Stamped as <code>process.cpu.used_time</code>.</dd>
<dt><code>availableTime</code> <em>Read only</em></dt>
<dd>The denominator: the window's length times the active processors, in seconds. Stamped as <code>process.cpu.available_time</code>.</dd>
</dl>

### `VitalsConfig`

<dl>
<dt><code>cpu</code>, <code>memory</code>, <code>battery</code></dt>
<dd>Whether to take each reading. Default <code>true</code>.</dd>
<dt><code>thread</code></dt>
<dd>Whether to stamp the current thread. Default <code>true</code>.</dd>
<dt><code>enablesBatteryMonitoring</code></dt>
<dd>Whether to turn on battery monitoring, once, if it is off. Default <code>true</code>.</dd>
<dt><code>cpuExpiration</code></dt>
<dd>Seconds a CPU reading is reused, and the least length of the next window. Default 1, least 0.1.</dd>
<dt><code>memoryExpiration</code></dt>
<dd>Seconds a memory reading is reused. Default 1.</dd>
<dt><code>batteryExpiration</code></dt>
<dd>Seconds a battery reading is reused. Default 1.</dd>
<dt><code>periodicEvents</code></dt>
<dd>Whether to emit <a href="#periodic-appvitals-events"><code>app.vitals</code> events</a> while the app is visible. Default <code>false</code>.</dd>
<dt><code>periodicEventInterval</code></dt>
<dd>Seconds in each <code>app.vitals</code> window. Default 30, least 1.</dd>
</dl>

A negative or undefined expiration counts as zero, which takes a new memory or battery reading every time.

### Stamping

A span takes the readings current when it starts, a log record those current when it is emitted. An attribute already there is left alone, and the others are still added, except that the three CPU attributes go together: if one is there, none is added. The two thread attributes do the same.

No group is added that would take a span or record past its attribute count limit: the span's [`SpanLimits`](../../OpenTelemetrySdk/Trace/SpanLimits.swift), or the `LogLimits` passed to `VitalsLogRecordProcessor(nextProcessor:vitalsManager:logLimits:)`. A log record can't tell a processor its limits, so pass the ones the logger provider was built with. Groups that fit are added in the order CPU, thread, memory, battery.

Readings are taken on demand, and each is shared by all the telemetry until it expires. No timer runs for stamping, even with [periodic events](#periodic-appvitals-events). On an iPhone 16 Pro Max (iOS 27.2.1), in a release build, returning cached readings costs about 0.09 µs, a new memory reading 1.0 µs, a new battery reading 1.2 µs, and starting and ending a span 1.9 µs, against 1.1 µs without the processor. The thread attributes account for about 0.5 µs of that. Apple warns that [`task_info`](https://developer.apple.com/documentation/os/os_proc_available_memory), the source of the memory reading, "is an expensive call".

### `process.cpu.*`

<dl>
<dt>Scope</dt>
<dd>This process, all its threads, including those that have ended. Not the device: another app's load doesn't show.</dd>
<dt>Value</dt>
<dd>CPU time used since the last measurement, divided by the elapsed time and the number of active processors. One core kept busy on a six-core phone reads 0.17, not 1.</dd>
<dt>Gaps</dt>
<dd>Absent until the first window, of a second or <code>cpuExpiration</code> if shorter, has passed, and from the first reading after more than a minute, or twice <code>cpuExpiration</code> if longer, without one, whose average would be mostly idle or suspended time. It describes the time before the span, not the span. All cores count alike, fast or slow.</dd>
<dt>Opting out</dt>
<dd><code>VitalsConfig(cpu: false)</code></dd>
</dl>

| Step              | How                                                                                                             | Source                                                                                                     |
| ----------------- | --------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------- |
| CPU time          | `CLOCK_PROCESS_CPUTIME_ID`                                                                                      | `man clock_gettime`: "the amount of CPU (in user- or kernel-mode) used by the calling process"             |
| Elapsed time      | `CLOCK_MONOTONIC_RAW`                                                                                           | `man clock_gettime`: like `CLOCK_MONOTONIC`, which "will continue to increment while the system is asleep" |
| Active processors | [`activeProcessorCount`](https://developer.apple.com/documentation/foundation/processinfo/activeprocessorcount) | "The number of active processing cores available on the computer"                                          |
| Ended threads     | Counted                                                                                                         | Not documented; unit test on macOS and in the simulators                                                   |

The module doesn't add up `thread_info` over `task_threads`, as many CPU readers do. That hands back a Mach port for each thread, which must be released, misses threads that have ended, and took ten times as long on the same Mac with 18 threads.

### `process.memory.usage`

<dl>
<dt>Scope</dt>
<dd>This process.</dd>
<dt>Value</dt>
<dd>The <code>phys_footprint</code> of <code>task_info</code>, in bytes, not the resident size. Resident size counts clean pages, such as mapped files, that the system can discard.</dd>
<dt>Gaps</dt>
<dd>Says nothing about the limit. <a href="https://developer.apple.com/documentation/os/os_proc_available_memory"><code>os_proc_available_memory</code></a> returns what is left of it.</dd>
<dt>Opting out</dt>
<dd><code>VitalsConfig(memory: false)</code></dd>
</dl>

| Step                      | How                       | Source                                                                                                                                                                                                          |
| ------------------------- | ------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| What a footprint is       | —                         | [`os_proc_available_memory`](https://developer.apple.com/documentation/os/os_proc_available_memory): "the data that you allocated in RAM, and that must stay in RAM (or the equivalent) at all times"           |
| Why the footprint         | The app's limit is on it  | Same page: "the current memory limit minus the memory footprint of your app"                                                                                                                                    |
| Reading it                | `TASK_VM_INFO`            | Not documented: the field is in `mach/task_info.h`, with no description                                                                                                                                         |
| Dirty pages in, clean out | Not counted until written | [Reducing your app's memory use](https://developer.apple.com/documentation/xcode/reducing-your-app-s-memory-use): "Dirty memory contributes to the memory-use metric". Unit test on macOS and the iOS simulator |

### `hw.battery.charge`

<dl>
<dt>Scope</dt>
<dd>The device.</dd>
<dt>Value</dt>
<dd>The <code>batteryLevel</code> of <code>UIDevice</code>, or of <code>WKInterfaceDevice</code> on watchOS, rounded to thousandths. None while the battery state is unknown or the level is negative, as both are while monitoring is off.</dd>
<dt>Detection</dt>
<dd>Read on the main thread, where the class must be used. Telemetry on the main thread reads it at once. Elsewhere it takes the last reading, if that is at most a minute old, or twice <code>batteryExpiration</code> if longer, and asks the main thread for another without waiting, since waiting could deadlock. While one request waits, telemetry makes no other, even with a <code>batteryExpiration</code> of zero.</dd>
<dt>Battery monitoring</dt>
<dd>At the first reading, if monitoring is off, it is turned on. It is never turned on again, and never off. If the app turns it off later, readings stop. The module can't tell an app that turned monitoring off before that from one that never touched it.</dd>
<dt>Gaps</dt>
<dd>None in the simulator, on macOS or on tvOS. Off the main thread, absent at first and after that age without telemetry. Whether a level is available as soon as monitoring is on is not documented; it was on an iPhone 16 Pro Max. If not, the next reading, once this one expires, has it. Apple's level is coarse: don't <a href="https://developer.apple.com/documentation/uikit/uidevice/batteryleveldidchangenotification">"calculate battery drainage rate"</a> from it.</dd>
<dt>Opting out</dt>
<dd><code>VitalsConfig(battery: false)</code>, or <code>VitalsConfig(enablesBatteryMonitoring: false)</code> to read the charge only while the app monitors it.</dd>
</dl>

| Step              | How                               | Source                                                                                                                                                                 |
| ----------------- | --------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Monitoring is off | By default                        | [`isBatteryMonitoringEnabled`](https://developer.apple.com/documentation/uikit/uidevice/isbatterymonitoringenabled): "The default value of this property is `false`"   |
| Level             | `batteryLevel`                    | [`batteryLevel`](https://developer.apple.com/documentation/uikit/uidevice/batterylevel): "ranges from 0.0 (fully discharged) to 1.0 (100% charged)"                    |
| No reading        | −1                                | [`batteryLevel`](https://developer.apple.com/documentation/uikit/uidevice/batterylevel): "If battery monitoring is not enabled […] the value of this property is –1.0" |
| watchOS           | `WKInterfaceDevice`, the same way | [`batteryLevel`](https://developer.apple.com/documentation/watchkit/wkinterfacedevice/batterylevel): "a value between 0.0 (0% charge) and 1.0 (100% charge)"           |
| Simulator         | −1                                | Not documented; unit tests                                                                                                                                             |

### `thread.*`

<dl>
<dt>Scope</dt>
<dd>The thread that starts the span or emits the log record.</dd>
<dt>Value</dt>
<dd><code>thread.id</code> is the system-wide identifier of the thread, and <code>thread.is_main</code> whether it is the main thread. Both are read at each stamping, so neither expires. <code>thread.id</code> and the <code>process.pid</code> on the <a href="../SDKResourceExtension/README.md">resource</a> come from the same process, except on a record about an earlier one.</dd>
<dt>Gaps</dt>
<dd>An async function can resume on another thread after an <code>await</code>, so the attributes say where a span began, not where it ran. A queue is not a thread: several can share one. A thread name is not stamped, because dispatch threads had none in a test. If another processor hands records on to a thread of its own before this one, they carry that thread.</dd>
<dt>Opting out</dt>
<dd><code>VitalsConfig(thread: false)</code></dd>
</dl>

| Step       | How                   | Source                                                                                                      |
| ---------- | --------------------- | ----------------------------------------------------------------------------------------------------------- |
| Identifier | `pthread_threadid_np` | `man pthread_threadid_np`: "the system-wide unique integral ID"; unit test against `THREAD_IDENTIFIER_INFO` |
| Main       | `pthread_main_np`     | `man pthread_main_np`: "returns 1 if the calling thread is the initial thread"                              |

### Dependencies

[Drawn above](#vitals). The process and thread readings are in `Device.swift`, the battery reading in `BatteryReader.swift`.

| Attribute                      | Depends on                                                                              | Kind         | Swift module | Source                                                                                                                                             |
| ------------------------------ | --------------------------------------------------------------------------------------- | ------------ | ------------ | -------------------------------------------------------------------------------------------------------------------------------------------------- |
| `process.cpu.used_time`        | `clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)`, which calls `getrusage(RUSAGE_SELF)` | System call  | `Darwin`     | [Apple Libc source](https://github.com/apple-oss-distributions/Libc/blob/main/gen/clock_gettime.c)                                                 |
| `process.cpu.available_time`   | `clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)`, which calls `mach_continuous_time()`      | Mach time    | `Darwin`     | [Apple Libc source](https://github.com/apple-oss-distributions/Libc/blob/main/gen/clock_gettime.c)                                                 |
|                                | `ProcessInfo.activeProcessorCount`                                                      | Framework    | `Foundation` | [`activeProcessorCount`](https://developer.apple.com/documentation/foundation/processinfo/activeprocessorcount)                                    |
| `process.cpu.utilization`      | The two above                                                                           | Computed     | —            | —                                                                                                                                                  |
| `process.memory.usage`         | `task_info(TASK_VM_INFO)`, field `phys_footprint`                                       | Mach call    | `Darwin`     | [XNU `task.defs`](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/mach/task.defs); the field, not documented                        |
| `hw.battery.charge`            | `UIDevice`: state, level and monitoring, on iOS, Catalyst and visionOS                  | Framework    | `UIKit`      | [`UIDevice`](https://developer.apple.com/documentation/uikit/uidevice)                                                                             |
|                                | `WKInterfaceDevice`, the same, on watchOS                                               | Framework    | `WatchKit`   | [`WKInterfaceDevice`](https://developer.apple.com/documentation/watchkit/wkinterfacedevice)                                                        |
|                                | `DispatchQueue.main`, off the main thread                                               | Framework    | `Dispatch`   | [`DispatchQueue`](https://developer.apple.com/documentation/dispatch/dispatchqueue)                                                                |
| `thread.id`                    | `pthread_threadid_np`                                                                   | pthread call | `Darwin`     | `man pthread_threadid_np`                                                                                                                          |
| `thread.is_main`               | `pthread_main_np`                                                                       | pthread call | `Darwin`     | `man pthread_main_np`                                                                                                                              |
| `process.pid`, on the resource | `ProcessInfo.processIdentifier`                                                         | Framework    | `Foundation` | [`processIdentifier`](https://developer.apple.com/documentation/foundation/processinfo/processidentifier); in `ResourceExtension`, not this module |

Every attribute also needs `OpenTelemetryApi`, `OpenTelemetrySdk` and `InstrumentationSemanticConventions`. The module has no third-party dependency.

### Records about the past

The processors stamp what is true now, so a record about an earlier time carries the wrong readings: a [crash](../Crash/README.md) reported on the next launch, a [MetricKit](../MetricKit/README.md) payload, a span given a start time in the past, such as an [`app.start` or `app.resume`](../AppLaunch/README.md). Set the attributes on such a record, or keep it from these processors. The [HackerNews demo](../../../Examples/HackerNewsDemo/HackerNewsDemo/Telemetry.swift) keeps the launch spans and crash reports from them by instrumentation scope.

Metrics carry no readings. A metric of these would be aggregated across devices; stamped on a span, a reading keeps its session and its moment.

## Periodic `app.vitals` events

Stamping reads only when telemetry happens, so an idle app gets no CPU reading, and a launch none until a second has passed. With `periodicEvents` on, the manager also emits a log record event named `app.vitals` on a timer while the app is visible:

```swift
VitalsManagerProvider.register(vitalsManager: VitalsManager(configuration: VitalsConfig(periodicEvents: true)))
```

| When | Attributes | Timestamp |
| ---- | ---------- | --------- |
| At the end of each window of `periodicEventInterval`, 30 seconds by default | `process.cpu.utilization`, `process.cpu.used_time`, `process.cpu.available_time`, `process.cpu.count` for the window; `process.memory.usage` and `process.memory.basis` at its end | The end of the window |
| Two seconds after the app becomes visible, or after the manager starts in a visible app | `process.memory.usage`, `process.memory.basis` | The reading |

<dl>
<dt>Visibility</dt>
<dd>Visible from <code>willEnterForegroundNotification</code> to <code>didEnterBackgroundNotification</code> of <code>UIApplication</code>, or <code>WKApplication</code> on watchOS, so an inactive app, such as one under Control Center, counts as visible. With several scenes, the app is visible until its last scene enters the background. On macOS, visible while <code>occlusionState</code> contains <code>.visible</code>. In an app extension, where the visibility can't be followed, no events are emitted, except in the WatchKit extension of a watch app built in two targets. Notifications posted off the main thread are ignored, as the system posts these on it.</dd>
<dt>Windows</dt>
<dd>A window starts when the app becomes visible, and the next one when it ends. A window the app was hidden in is dropped, with the memory reading still pending. A window over twice <code>periodicEventInterval</code> long means the timer was held up, as while the process is suspended, so its event carries memory only, and the next window starts from then. An idle window reports a utilization of 0.</dd>
<dt>Readings</dt>
<dd>Taken on a serial queue of utility priority, off the main thread, and from their own CPU window: stamping doesn't shorten it. <code>cpu</code> and <code>memory</code> apply: a reading that is off, or unavailable, is left off, and an event with no reading isn't emitted. <code>process.cpu.count</code> is the count <code>process.cpu.available_time</code> was multiplied by, so the window's length is <code>process.cpu.available_time</code> divided by it.</dd>
<dt>Logger</dt>
<dd>The logger provider registered with <code>OpenTelemetry</code> when each event is emitted, with the instrumentation scope <code>io.opentelemetry.vitals</code>, so a provider registered after the manager is used. Events have severity INFO. <code>VitalsLogRecordProcessor</code> adds the battery reading to these events. It runs off the main thread, so it adds the last reading the main thread took, as stamping does elsewhere: one no older than 60 seconds or twice <code>batteryExpiration</code>, whichever is longer, and none if there isn't one yet. It adds no CPU, memory or thread, and reads none of those for them.</dd>
<dt>Stopping</dt>
<dd>Events stop when the manager is released: when nothing holds it any more, including a <code>VitalsLogRecordProcessor</code> or <code>VitalsSpanProcessor</code> it was passed to, not only <code>VitalsManagerProvider</code>. There is no separate stop.</dd>
<dt>Gaps</dt>
<dd>A visit shorter than a window has no CPU reading. The event describes the process, not a span or a screen. A suspension that doesn't make the app hidden, and is shorter than a window, is counted as idle time. With [Sessions](../Sessions/README.md), an event is not activity: the session log record processors give it the current session's `session.id` without refreshing the inactivity timeout, so an app kept visible and idle still times out. Once the session has timed out, events carry no `session.id` until other telemetry starts the next one, and a first event before any session exists carries none either. With `SessionSamplingLogRecordProcessor`, an event with no session is dropped. The watchOS, visionOS and Catalyst lifecycles have only been built, not run.</dd>
</dl>

## Instance methods

### `VitalsManager`

<dl>
<dt><code>init(configuration:)</code></dt>
<dd>Starts the first CPU window. Reads nothing else, and leaves battery monitoring alone, until the first span, record or property read. With <code>periodicEvents</code>, also starts following the app's visibility for the <code>app.vitals</code> events.</dd>
</dl>

### `VitalsConfig`

<dl>
<dt><code>init(cpu:memory:battery:thread:enablesBatteryMonitoring:cpuExpiration:memoryExpiration:batteryExpiration:periodicEvents:periodicEventInterval:)</code></dt>
<dd>Every argument has a default. A reading that is off is never taken, for stamping or for events.</dd>
</dl>

### `VitalsManagerProvider`

<dl>
<dt><code>register(vitalsManager:)</code> <em>Static</em></dt>
<dd>Shares a manager, such as one with a configuration. Processors read it at each span or record, so one registered later still reaches them.</dd>
<dt><code>getInstance()</code> <em>Static</em></dt>
<dd>Returns the shared manager, creating a default one on first use.</dd>
</dl>

## Specifications

Upstream defines three of these names as metrics, not attributes, so the [federated registry](../SemanticConventions/model/swift/vitals.yaml) defines attributes with the same names, meanings and units. It also defines the other two CPU names and `thread.is_main`, which upstream lacks. `thread.id` is an upstream attribute.

| Name                         | Type    | Unit | Upstream metric                                                                                                                                                                                                    | Difference                                               |
| ---------------------------- | ------- | ---- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | -------------------------------------------------------- |
| `process.cpu.utilization`    | double  | `1`  | [Gauge](https://opentelemetry.io/docs/specs/semconv/system/process-metrics/): "Difference in process.cpu.time since the last measurement, divided by the elapsed time and number of CPUs available to the process" | No `cpu.mode`: user and system time together             |
| `process.cpu.used_time`      | double  | `s`  | None                                                                                                                                                                                                               | `process.cpu.time` is cumulative; this covers one window |
| `process.cpu.available_time` | double  | `s`  | None                                                                                                                                                                                                               | The denominator of `process.cpu.utilization`             |
| `process.memory.usage`       | int     | `By` | [UpDownCounter](https://opentelemetry.io/docs/specs/semconv/system/process-metrics/): "The amount of physical memory in use"                                                                                       | Apple's footprint, which counts compressed memory        |
| `hw.battery.charge`          | double  | `1`  | [Gauge](https://opentelemetry.io/docs/specs/semconv/hardware/battery/): "Remaining fraction of battery charge"                                                                                                     | No `hw.id`, as there is one battery                      |
| `thread.id`                  | int     | —    | None: an [attribute](https://opentelemetry.io/docs/specs/semconv/registry/attributes/thread/), "Current 'managed' thread ID (as opposed to OS thread ID)"                                                          | The OS identifier, as Swift has no managed one           |
| `thread.is_main`             | boolean | —    | None                                                                                                                                                                                                               | Federated                                                |
| `process.cpu.count`          | int     | —    | None: the [`jvm.cpu.count`](https://opentelemetry.io/docs/specs/semconv/runtime/jvm-metrics/) and [`dotnet.process.cpu.count`](https://opentelemetry.io/docs/specs/semconv/runtime/dotnet-metrics/) metrics count the same processors | On `app.vitals` only: the CPUs available to the process  |
| `process.memory.basis`       | string  | —    | None                                                                                                                                                                                                               | On `app.vitals` only: `phys_footprint`, the measure of `process.memory.usage` |

OpenTelemetry Android has no CPU reading. It puts [`battery.percent`](https://github.com/open-telemetry/opentelemetry-android/blob/main/semconv/model/android/registry.yaml), from 0 to 100, and `heap.free`, the free Java heap, on crash reports only. Neither is used here: the first differs in unit from the upstream name, and the second has no Apple counterpart.

## Compatibility

| Platform     | Minimum | CPU | Memory | Battery | Tested on                                                                        |
| ------------ | ------- | :-: | :----: | :-----: | -------------------------------------------------------------------------------- |
| iOS, iPadOS  | 15      | ✓   | ✓      | ✓       | iPhone simulator: unit tests; HackerNews demo export. iPhone 16 Pro Max: by hand |
| macOS        | 12      | ✓   | ✓      | —       | Unit tests                                                                       |
| tvOS         | 15      | ✓   | ✓      | —       | Simulator: unit tests                                                            |
| watchOS      | 8       | ✓   | ✓      | ✓       | Simulator: unit tests                                                            |
| visionOS     | 1       | ✓   | ✓      | ✓       | Simulator: unit tests                                                            |
| Mac Catalyst | 15      | ✓   | ✓      | ✓       | Builds only                                                                      |
| Linux        | —       | —   | —      | —       | Not built                                                                        |

On an iPhone 16 Pro Max (iOS 27.2.1), charging, the battery reading matched `UIDevice`, and the CPU, memory and thread readings were checked against known load and raw system calls. The watchOS and visionOS battery readings have been seen only from a fake device in unit tests, since the simulators have none.

## See also

- [Sessions](../Sessions/README.md): the other processors that stamp every span and log record
- [MetricKit](../MetricKit/README.md): the system's own aggregated CPU and memory metrics
- [Resource extension](../SDKResourceExtension/README.md): the device model and OS
- [`UIDevice`](https://developer.apple.com/documentation/uikit/uidevice) and [Reducing your app's memory use](https://developer.apple.com/documentation/xcode/reducing-your-app-s-memory-use)
- [AwsOtelSwift `AwsDeviceKitManager`](https://github.com/aws-observability/aws-otel-swift/blob/main/Sources/AwsOpenTelemetryCore/DeviceKit/AwsDeviceKitManager.swift): the design this module started from, which stamps CPU in cores, resident memory in MB and the same battery attribute
