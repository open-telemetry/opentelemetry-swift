# App Lifecycle Instrumentation

Status: development

Emits the OpenTelemetry [`device.app.lifecycle`](https://github.com/open-telemetry/semantic-conventions-client-side/blob/main/model/device/events.yaml) event with the `ios.app.state` attribute as an iOS or iPadOS app moves through its UIKit lifecycle.

```swift
import AppLifecycleInstrumentation

// After registering the logger provider.
AppLifecycleInstrumentation.install()
```

## When it emits

- **Once for the starting state**, read from `UIApplication.applicationState`: `active` or `background`. An app that is `.inactive` gets no starting state, since `inactive` means `willResignActive`; the next change is the first event. A foreground cold start of a scene-based app, including every SwiftUI app, starts `background`, then `foreground`, `active`. An app without scenes is inactive at launch, so it sends no starting state, then `active`. When the instrumentation starts before `UIApplication.shared` exists, for example in a SwiftUI `App` initializer, the state is read once the app has finished launching.
- **Then once per change**, from the app-level notifications:

| `ios.app.state` | Notification |
| --- | --- |
| `active` | `UIApplication.didBecomeActiveNotification` |
| `inactive` | `UIApplication.willResignActiveNotification` |
| `foreground` | `UIApplication.willEnterForegroundNotification` |
| `background` | `UIApplication.didEnterBackgroundNotification` |
| `terminate` | `UIApplication.willTerminateNotification` |

A notification that repeats the last state sends nothing. After `uninstall()` and `install()`, the new instance emits its starting state again. Nothing is emitted in an app extension or on other platforms.

Each record is a log record in the `io.opentelemetry.app_lifecycle` scope, with event name `device.app.lifecycle`, the one attribute and no body. Its timestamp is the time the notification was observed.

## Sessions

Only `foreground` is the app coming back. The other states describe the app, not someone using it, so they shouldn't refresh a session's inactivity timeout or start a new session. The `Sessions` instrumentation doesn't tell them apart yet: with it, every lifecycle record counts as activity like any other signal.

## Delivery

`background` and `terminate` are emitted as the app is about to be suspended or killed. A batch processor keeps them in memory until its next export, so they are sent when the app resumes in the same process, or lost if iOS ends the process while it is suspended. `terminate` is usually lost anyway: iOS doesn't call `willTerminate` for a suspended app. To send `background` before the app is suspended, flush the logger provider on `didEnterBackgroundNotification` inside a background task. With `PersistenceLogExporterDecorator`, a flushed batch that can't be sent yet is written to disk and can be sent after a relaunch.

## Testing

The unit tests run on macOS and, for the `applicationState` mapping, on the iOS simulator. The [integration tests](../../../Tests/IntegrationTests/README.md) install the instrumentation in the [HackerNews demo](../../../Examples/HackerNewsDemo/HackerNewsDemo/Telemetry.swift) and check its events in a cold start, a trip through the background and a background launch against the app's own observers of the same notifications.
