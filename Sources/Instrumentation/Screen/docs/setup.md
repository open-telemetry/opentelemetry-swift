# Setup

Register the processors every front end shares, then install. See the [Screen README](../README.md).

## Registering the processors

Register providers before installing; the first screen can appear at once.

```swift
import OpenTelemetryApi
import OpenTelemetrySdk
import ScreenInstrumentation

let tracerProvider = TracerProviderBuilder()
  .with(resource: resource)
  .add(spanProcessor: ScreenSpanProcessor())
  .add(spanProcessor: BatchSpanProcessor(spanExporter: spanExporter))
  .build()
OpenTelemetry.registerTracerProvider(tracerProvider: tracerProvider)

let loggerProvider = LoggerProviderBuilder()
  .with(resource: resource)
  .with(processors: [
    ScreenLogRecordProcessor(nextProcessor: BatchLogRecordProcessor(logRecordExporter: logExporter))
  ])
  .build()
OpenTelemetry.registerLoggerProvider(loggerProvider: loggerProvider)
```

Put `ScreenSpanProcessor` before the exporter, and wrap the exporter in `ScreenLogRecordProcessor`, so the attribute is set before batching.

## Installing

Install on the main thread, before the first screen appears, then mark [SwiftUI](../SwiftUI/README.md) screens. [UIKit](../UIKit/README.md) screens need nothing more. Mixed apps leave `tracksHostingControllers` off to avoid reporting a view twice.

```swift
ScreenInstrumentation.install()
```

Each signal can be turned off, which stops its instrumentation, not only its output. Calls the app makes itself, to `setCurrent(screen:)` and `recordTimeToFirstDraw`, still record.

```swift
// SwiftUI only: swizzle nothing.
ScreenInstrumentation.install(configuration: .init(uiKit: nil))

// app.screen.name on every signal, but no navigation events and no first-draw spans.
ScreenInstrumentation.install(configuration: .init(recordsNavigation: false, recordsTimeToFirstDraw: false))
```

An app that marks SwiftUI screens and never calls `install` gets the default configuration, without swizzling.

## Reading the current screen

```swift
let tracker = ScreenTrackerProvider.getInstance()
print(tracker.currentScreen ?? "nil", tracker.previousScreen ?? "nil")
```

To react to changes, observe `ScreenChangeNotification`; its object is the new name.
