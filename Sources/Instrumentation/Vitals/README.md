# Vitals

Status: experimental. Names may change in any release. The attributes are at `development` stability in this repository's [federated registry](../SemanticConventions/model/swift/vitals.yaml).

The **`VitalsManager`** class reads how hard the app is working the device: the process's CPU use, its memory footprint, and the battery charge. Two processors stamp the readings on every span and log record, so a slow request can be told apart from a slow request on a busy phone.

![A timeline of five spans. The first, half a second in, carries memory and battery but no CPU. The second, at 2 seconds, carries a CPU reading of 0.25 for the two seconds before it. The third, half a second later, carries the same cached readings. The fourth comes after the app was suspended until 100 seconds; its CPU window is over a minute long, so it carries no CPU. The fifth, a second later, carries 0.75 for that second.](img/vitals-timeline.svg)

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

## Instance properties

Each is `nil`, and its attribute left off, when there is no reading. No value stands in for a missing one.

<dl>
<dt><code>cpuUtilization</code> <em>Read only</em></dt>
<dd>The share of the CPU time available to the process that it used, from 0 to 1. Stamped as <code>process.cpu.utilization</code>.</dd>
<dt><code>memoryUsage</code> <em>Read only</em></dt>
<dd>The process's physical footprint, in bytes. Stamped as <code>process.memory.usage</code>.</dd>
<dt><code>batteryCharge</code> <em>Read only</em></dt>
<dd>The fraction of the device's battery charge that remains, from 0 to 1. Stamped as <code>hw.battery.charge</code>.</dd>
</dl>

A span takes the readings current when it starts, a log record those current when it is emitted. An attribute already there is left alone, and the others are still added.

Readings are taken on demand, at most once a second, and shared by all the telemetry in between. No timer runs. On an Apple M5 Mac, in a release build, taking the CPU and memory readings costs about 1.1 µs, returning cached ones 0.04 µs, and starting and ending a span 0.6 µs more than without the processor. Apple warns that [`task_info`](https://developer.apple.com/documentation/os/os_proc_available_memory), the source of the memory reading, "is an expensive call"; none of these costs was measured on a phone.

### `process.cpu.utilization`

<dl>
<dt>Scope</dt>
<dd>This process, all its threads, including those that have ended. Not the device: another app's load doesn't show.</dd>
<dt>Value</dt>
<dd>CPU time used since the last measurement, divided by the elapsed time and the number of active processors. One core kept busy on a six-core phone reads 0.17, not 1.</dd>
<dt>Gaps</dt>
<dd>Absent in the manager's first second, and from the first reading after more than a minute without one, whose average would be mostly idle or suspended time. It describes the time before the span, not the span. All cores count alike, fast or slow.</dd>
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
<dd><code>batteryLevel</code>, rounded to thousandths. A negative level is no reading.</dd>
<dt>Detection</dt>
<dd>Read on the main thread, where the class must be used. Telemetry on the main thread reads it at once. Elsewhere it takes the last reading, if that is at most a minute old, and asks the main thread for another without waiting, since waiting could deadlock.</dd>
<dt>Battery monitoring</dt>
<dd>At the first reading, if monitoring is off, it is turned on. It is never turned on again, and never off. If the app turns it off later, readings stop. The module can't tell an app that turned monitoring off before that from one that never touched it.</dd>
<dt>Gaps</dt>
<dd>None in the simulator, on macOS or on tvOS. Off the main thread, absent at first and after a minute without telemetry. Whether a level is available as soon as monitoring is on is not documented; if not, the next second's reading has it. Apple's level is coarse: don't <a href="https://developer.apple.com/documentation/uikit/uidevice/batteryleveldidchangenotification">"calculate battery drainage rate"</a> from it.</dd>
<dt>Opting out</dt>
<dd><code>VitalsConfig(battery: false)</code>, or <code>VitalsConfig(enablesBatteryMonitoring: false)</code> to read the charge only while the app monitors it.</dd>
</dl>

| Step              | How                               | Source                                                                                                                                                                 |
| ----------------- | --------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Monitoring is off | By default                        | [`isBatteryMonitoringEnabled`](https://developer.apple.com/documentation/uikit/uidevice/isbatterymonitoringenabled): "The default value of this property is `false`"   |
| Reading           | `batteryLevel`                    | [`batteryLevel`](https://developer.apple.com/documentation/uikit/uidevice/batterylevel): "ranges from 0.0 (fully discharged) to 1.0 (100% charged)"                    |
| No reading        | −1                                | [`batteryLevel`](https://developer.apple.com/documentation/uikit/uidevice/batterylevel): "If battery monitoring is not enabled […] the value of this property is –1.0" |
| watchOS           | `WKInterfaceDevice`, the same way | [`batteryLevel`](https://developer.apple.com/documentation/watchkit/wkinterfacedevice/batterylevel): "a value between 0.0 (0% charge) and 1.0 (100% charge)"           |
| Simulator         | −1                                | Not documented; unit tests                                                                                                                                             |

### Records about the past

The processors stamp what is true now, so a record about an earlier time carries the wrong readings: a [crash](../Crash/README.md) reported on the next launch, a [MetricKit](../MetricKit/README.md) payload, a span given a start time in the past. Set the attributes on such a record, or keep it from these processors.

Metrics carry no readings. A metric of these would be aggregated across devices; stamped on a span, a reading keeps its session and its moment.

## Instance methods

### `VitalsManager`

<dl>
<dt><code>init(configuration:)</code></dt>
<dd>Starts the first CPU window. Reads nothing else, and leaves battery monitoring alone, until the first span, record or property read.</dd>
</dl>

### `VitalsConfig`

<dl>
<dt><code>init(cpu:memory:battery:enablesBatteryMonitoring:)</code></dt>
<dd>All default to <code>true</code>. A reading that is off is never taken.</dd>
</dl>

### `VitalsManagerProvider`

<dl>
<dt><code>register(vitalsManager:)</code> <em>Static</em></dt>
<dd>Shares a manager, such as one with a configuration. Processors read it at each span or record, so one registered later still reaches them.</dd>
<dt><code>getInstance()</code> <em>Static</em></dt>
<dd>Returns the shared manager, creating a default one on first use.</dd>
</dl>

## Specifications

Upstream defines these names as metrics, not attributes, so the [federated registry](../SemanticConventions/model/swift/vitals.yaml) defines attributes with the same names, meanings and units.

| Name                      | Type   | Unit | Upstream metric                                                                                                                                                                                                    | Difference                                        |
| ------------------------- | ------ | ---- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------- |
| `process.cpu.utilization` | double | `1`  | [Gauge](https://opentelemetry.io/docs/specs/semconv/system/process-metrics/): "Difference in process.cpu.time since the last measurement, divided by the elapsed time and number of CPUs available to the process" | No `cpu.mode`: user and system time together      |
| `process.memory.usage`    | int    | `By` | [UpDownCounter](https://opentelemetry.io/docs/specs/semconv/system/process-metrics/): "The amount of physical memory in use"                                                                                       | Apple's footprint, which counts compressed memory |
| `hw.battery.charge`       | double | `1`  | [Gauge](https://opentelemetry.io/docs/specs/semconv/hardware/battery/): "Remaining fraction of battery charge"                                                                                                     | No `hw.id`, as there is one battery               |

OpenTelemetry Android has no CPU reading. It puts [`battery.percent`](https://github.com/open-telemetry/opentelemetry-android/blob/main/semconv/model/android/registry.yaml), from 0 to 100, and `heap.free`, the free Java heap, on crash reports only. Neither is used here: the first differs in unit from the upstream name, and the second has no Apple counterpart.

## Compatibility

| Platform     | Minimum | CPU | Memory | Battery | Tested on                                            |
| ------------ | ------- | :-: | :----: | :-----: | ---------------------------------------------------- |
| iOS, iPadOS  | 15      | ✓   | ✓      | ✓       | iPhone simulator: unit tests; HackerNews demo export |
| macOS        | 12      | ✓   | ✓      | —       | Unit tests                                           |
| tvOS         | 15      | ✓   | ✓      | —       | Simulator: unit tests                                |
| watchOS      | 8       | ✓   | ✓      | ✓       | Simulator: unit tests                                |
| visionOS     | 1       | ✓   | ✓      | ✓       | Simulator: unit tests                                |
| Mac Catalyst | 15      | ✓   | ✓      | ✓       | Builds only                                          |
| Linux        | —       | —   | —      | —       | Not built                                            |

Battery readings have been seen only from a fake device in unit tests: the simulator has none, and no physical device was used.

## See also

- [Sessions](../Sessions/README.md): the other processors that stamp every span and log record
- [MetricKit](../MetricKit/README.md): the system's own aggregated CPU and memory metrics
- [Resource extension](../SDKResourceExtension/README.md): the device model and OS
- [`UIDevice`](https://developer.apple.com/documentation/uikit/uidevice) and [Reducing your app's memory use](https://developer.apple.com/documentation/xcode/reducing-your-app-s-memory-use)
- [AwsOtelSwift `AwsDeviceKitManager`](https://github.com/aws-observability/aws-otel-swift/blob/main/Sources/AwsOpenTelemetryCore/DeviceKit/AwsDeviceKitManager.swift): the design this module started from, which stamps CPU in cores, resident memory in MB and the same battery attribute
