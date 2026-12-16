# Session Instrumentation

Automatic session tracking for OpenTelemetry Swift applications. Creates unique session identifiers, tracks session lifecycle events, adds session context to spans and logs, and exposes a shared sampling decision to signal integrations.

## Features

- **Session Management** - Creates and manages session lifecycles with configurable timeouts, explicit reset, and explicit end
- **Session Events** - Emits OpenTelemetry log records for session start/end events
- **Span Attribution** - Automatically adds session IDs to all spans via span processor
- **Versioned Persistence** - Sessions persist as one versioned record across app restarts
- **Cross-Signal Sampling** - Persists one sampling decision that trace, log, and metric pipelines can share
- **Thread Safety** - All components are thread-safe for concurrent access

## Setup

**Basic Setup** (default 30-minute timeout):

```swift
import Sessions
import OpenTelemetrySdk

let sessionManager = SessionManager()
SessionManagerProvider.register(sessionManager: sessionManager)

// Record session start and end events
SessionEventInstrumentation.install()

// Add session attributes to spans
let sessionSpanProcessor = SessionSpanProcessor(sessionManager: sessionManager)
let tracerProvider = TracerProviderBuilder()
    .add(spanProcessor: sessionSpanProcessor)
    .build()

// Add session attributes to log records
let sessionProcessor = SessionLogRecordProcessor(
    nextProcessor: SimpleLogRecordProcessor(logRecordExporter: ConsoleLogRecordExporter()),
    sessionManager: sessionManager
)
let builder = LoggerProviderBuilder()
  .with(processors: [sessionProcessor])
  .with(resource: resource)

```

**Custom Configuration**:

```swift
let sessionConfig = SessionConfig.builder()
    .with(sessionTimeout: 45 * 60) // 45 minutes
    .with(maxLifetime: 4 * 60 * 60)
    .with(restorePersistedSession: false)
    .with(sampler: AlwaysOnSessionSampler())
    .build()
let sessionManager = SessionManager(configuration: sessionConfig)
SessionManagerProvider.register(sessionManager: sessionManager)
```

**Custom Persistence**:

```swift
let persistence = UserDefaultsSessionPersistence(
    userDefaults: UserDefaults(suiteName: "group.example.telemetry")!,
    namespace: "mobile-session"
)
let sessionManager = try SessionManager(
    configuration: sessionConfig,
    persistence: persistence,
    persistenceAccess: .exclusive
)
```

**Getting Session Information**:

```swift
// Get the current session and extend its inactivity deadline
let session = SessionManagerProvider.getInstance().getSession()
print("Session ID: \(session.id)")

// End the current session and immediately start a linked replacement
SessionManagerProvider.getInstance().resetSession()

// Keep the session ID and decision together when attributing new telemetry
let signalSession = SessionManagerProvider.getInstance().getSession()
let shouldRecord = signalSession.samplingDecision.isSampled

// End the session on sign-out without immediately starting another
SessionManagerProvider.getInstance().endSession()

// Peek at session without extending it
if let session = SessionManagerProvider.getInstance().peekSession() {
    print("Current session: \(session.id)")
}
```

## Components

### SessionManager

Manages session lifecycle with automatic expiration, explicit reset, and explicit end. Session access, including
automatic span and log attribution, extends the inactivity deadline.

```swift
let manager = SessionManager(configuration: SessionConfig(sessionTimeout: 1800))
let session = manager.getSession() // Creates or retrieves and extends the session
manager.resetSession() // Starts a linked replacement
let current = manager.peekSession() // Peek without creating or extending
manager.endSession() // Ends the session without creating a replacement
```

`endSession()` clears the current session, discards pending saves, attempts to clear persistence, and
emits one `session.end` event when a current or pending previous session exists.
Rejected persistence removals are retried; records from a newer schema are preserved.
Calling it again without a session has no effect. It does not pause telemetry:
a later `getSession()`, span, or log requiring session attribution starts a fresh,
unlinked session. Existing spans keep the session attributes assigned when they started.

### SessionManagerProvider

Provides thread-safe singleton access to SessionManager.

```swift
// Register a custom session manager
let manager = SessionManager(configuration: SessionConfig(sessionTimeout: 3600))
SessionManagerProvider.register(sessionManager: manager)

// Access from anywhere
let session = SessionManagerProvider.getInstance().getSession()
```

### SessionSpanProcessor

Automatically adds session IDs to all spans.

```swift
let processor = SessionSpanProcessor(sessionManager: sessionManager)
// Adds session.id and session.previous_id attributes to spans
```

### SessionLogRecordProcessor

Automatically adds session IDs to all log records.

```swift
let processor = SessionLogRecordProcessor(nextProcessor: yourProcessor)
// Adds session.id and session.previous_id attributes to log records
```

### SessionEventInstrumentation

Creates OpenTelemetry log records for session lifecycle events.

```swift
SessionEventInstrumentation.install()
// Emits session.start and session.end log records
```

### Session Model

Represents a session with ID, timestamps, and expiration logic.

```swift
let session = Session(
    id: "unique-session-id",
    expireTime: Date(timeIntervalSinceNow: 1800),
    previousId: "previous-session-id"
)

print("Expired: \(session.isExpired())")
```

## Configuration

### SessionConfig

| Field                     | Type            | Description                                                                 | Default         | Required |
| ------------------------- | --------------- | --------------------------------------------------------------------------- | --------------- | -------- |
| `sessionTimeout`          | `TimeInterval`  | Duration in seconds after which a session expires if left inactive          | `1800` (30 min) | No       |
| `maxLifetime`             | `TimeInterval?` | Maximum duration in seconds a session can remain active, regardless of activity | `nil` (disabled) | No       |
| `restorePersistedSession` | `Bool`          | Whether to resume a saved session as current; when `false`, start a new session and link the saved one as `previous_id` | `true`          | No       |
| `sampler`                  | `SessionSampler` | Makes one decision whenever a new session is created                           | `AlwaysOnSessionSampler` | No       |

```swift
let config = SessionConfig.builder()
    .with(sessionTimeout: 30 * 60)
    .with(maxLifetime: 4 * 60 * 60)
    .with(restorePersistedSession: false)
    .with(sampler: AlwaysOnSessionSampler())
    .build()
```

### Cross-Signal Sampling

`SessionManager` makes one sampling decision when it creates a session and stores that decision
with the session. Current-version restored sessions keep their persisted decision. Older records
do not contain one, so the configured sampler supplies a decision during migration and that result
is persisted. Expiry and `resetSession()` each create one replacement session with one new decision.

`samplingDecision()` returns the current session's decision, not the decision for an earlier
session ID already attached to telemetry. When attributing new telemetry, use the ID and decision
from the same `Session` snapshot. The original `SessionSpanProcessor` and `SessionLogRecordProcessor`
only add attribution. Filtering is opt-in, using the integrations below.

#### Filtering traces and logs

```swift
let traces = TracerProviderBuilder()
    .with(sampler: SessionTraceSampler(sessionManager: sessionManager))
    .add(spanProcessor: BatchSpanProcessor(spanExporter: spanExporter))
    .build()

let logs = LoggerProviderBuilder()
    .with(processors: [SessionSamplingLogRecordProcessor(
        nextProcessor: BatchLogRecordProcessor(logRecordExporter: logExporter),
        sessionManager: sessionManager
    )])
    .build()
```

Register these providers with your instrumentation. The trace sampler supplies session attributes
from the same snapshot it samples. Remove `SessionSpanProcessor` from this pipeline: it would look
up the session again and could replace that snapshot during a reset. These integrations own the
`session.*` attributes; do not supply conflicting values. By default, both the session and the
parent-based trace sampler must allow recording. An unsampled parent stays unsampled, and a sampled parent does not
override an unsampled session. A trace that crosses a session reset can therefore lose later child
spans. A custom delegate can apply a different trace policy but cannot override the session decision.
Correct downstream propagation requires
[the dropped-span context fix](https://github.com/open-telemetry/opentelemetry-swift/pull/1222),
now in this repository following the Core consolidation. With that fix, dropped spans retain a
new span ID and an unsampled trace flag rather than reusing a sampled parent's context. Builds
that still depend on Swift Core 2.6.0 do not have that propagation guarantee.

Use `SessionSamplingLogRecordProcessor` instead of `SessionLogRecordProcessor`, wrapping every
downstream export path. It filters before batching or persistence and forwards flush and shutdown
calls. Newly attributed logs use one session snapshot. Logs already carrying a session ID are never
reattributed to the current session. Only a saved decision on the record is used for filtering.
Matching the active session's ID is not enough: migration may have assigned it a new decision.
Records with unknown historical decisions are preserved, including old crash records. This is
not strict filtering of legacy telemetry.

Attribute limits apply before this processor. A retained session attribute or a `session.start` /
`session.end` event name identifies historical context even when the ID is missing. Any valid saved
decision still applies; missing or invalid decisions are preserved without looking up a current
session. If an ordinary log loses all session metadata, the processor cannot distinguish it from
a new unattributed log. Configure limits to retain the metadata needed by your integration.

For delayed logs, capture `session.samplingAttributes` when the operation occurs and attach them
to the record, alongside your other attributes. This also retains the original decision across a
restart. Do not replace them with the current session's attributes when replaying the record.

#### Filtering metric measurements

```swift
let session = sessionManager.getSession()
session.recordIfSampled { attributes in
    counter.add(value: 1, attributes: attributes)
}
```

Gate each measurement before aggregation, using the captured session's attributes. The helper does
not install a meter-provider filter or change automatic metric instrumentation: those integrations
must use the gate at their recording sites. Filtering a whole metric export batch is not equivalent,
because it may already contain measurements from several sessions. For asynchronous instruments,
capture the session when the measurement is taken, not when the instrument is created.

Session access refreshes inactivity. When there is no unexpired session, concurrent callers wait
for the new decision. During reset, an unexpired outgoing session remains available with its
original decision until the replacement is ready. Telemetry emitted synchronously by the sampler
itself proceeds without session attribution when no active session exists, which avoids recursive
session creation. The opt-in filters drop new spans and unattributed logs in that case because no
decision exists yet. Custom samplers should return promptly, must not perform network or other
unbounded work, and must not call session APIs that create or reset sessions.

Lifecycle logs carry their own saved decision in `SessionConstants.sessionSamplingDecision`
(`session.sampling_decision`), alongside `session.id`. This SDK-specific attribute is not an
OpenTelemetry semantic convention. It contains `sampled` or `notSampled` and stays with the event
across reset, expiry, queued delivery and the end event for a persisted previous session after
restart. Read it instead of calling the manager from a lifecycle log filter:

```swift
// Inside the session.start/session.end branch of a log processor:
guard case let .string(value)? = logRecord.attributes[SessionConstants.sessionSamplingDecision],
      let decision = SessionSamplingDecision(rawValue: value),
      decision.isSampled else { return }
nextProcessor.onEmit(logRecord: logRecord)
```

This example drops lifecycle events with a missing or invalid decision. Older or custom events
need an explicit fallback policy; the current session's decision is not a substitute. Other
historical logs and measurements must retain their original session decision in their integration.

### Session Timeout Behavior

- Sessions expire after the configured timeout since the most recent access
- `getSession()` and automatic span and log attribution extend the inactivity deadline
- The periodic `app.vitals` event of the [Vitals](../Vitals/README.md#periodic-appvitals-events) instrumentation is the exception, as the SDK emits it on a timer. The log record processors give it the current session's attributes without extending the deadline, so it can carry a session up to `sessionTimeout` after that session's last activity
- Once the session has expired, an `app.vitals` event gets no session and starts none. `SessionSamplingLogRecordProcessor` then drops it
- A `device.app.lifecycle` event other than `foreground` is passive in the same way: it describes the app, not someone using it. `foreground` is the app coming back and extends the deadline like any other signal. A lifecycle event that arrives before anything in the process has accessed the session starts the first one, as a cold start does
- Sessions can also expire after `maxLifetime`, even if access continues to extend inactivity
- `resetSession()` ends the current session and persists one linked replacement
- Set `restorePersistedSession` to `false` to start a new session on each clean application start while linking the persisted session as `previous_id`
- When `restorePersistedSession` is `false`, the persisted session's `session.end` uses its last known activity time, capped at the new session start time
- Expired sessions trigger `session.end` events and create new sessions with `previous_id` links

## Session Events

Emits OpenTelemetry log records following semantic conventions:

### Session Start

A `session.start` log record is created when a new session begins.

**Example session.start Event**:

```json
{
  "eventName": "session.start",
  "timestamp": 1692123456789000000,
  "attributes": {
    "session.id": "550e8400-e29b-41d4-a716-446655440000",
    "session.previous_id": "71260ACC-5286-455F-9955-5DA8C5109A07"
  }
}
```

**Session Start Attributes**:

| Attribute             | Type   | Description                                   | Example                                  |
| --------------------- | ------ | ---------------------------------------------- | ---------------------------------------- |
| `session.id`          | string | Unique identifier for the current session     | `"550e8400-e29b-41d4-a716-446655440000"` |
| `session.previous_id` | string | Identifier of the previous session (if any)   | `"71260ACC-5286-455F-9955-5DA8C5109A07"`                  |

The session's start time is carried on the log record's `timestamp` field, not as an attribute.

### Session End

A `session.end` log record is created when a session expires, is reset, or is explicitly ended.

**Example session.end Event**:

```json
{
  "eventName": "session.end",
  "timestamp": 1692125256789000000,
  "attributes": {
    "session.id": "550e8400-e29b-41d4-a716-446655440000",
    "session.previous_id": "71260ACC-5286-455F-9955-5DA8C5109A07"
  }
}
```

**Session End Attributes**:

| Attribute             | Type   | Description                                   | Example                                  |
| --------------------- | ------ | --------------------------------------------- | ---------------------------------------- |
| `session.id`          | string | Unique identifier for the ended session       | `"550e8400-e29b-41d4-a716-446655440000"` |
| `session.previous_id` | string | Identifier of the previous session (if any)   | `"71260ACC-5286-455F-9955-5DA8C5109A07"` |

The session's end time is carried on the log record's `timestamp` field, not as an attribute.

## Span and Log Attribution

`SessionSpanProcessor` and `SessionLogRecordProcessor` automatically add session attributes to all spans and log records:

| Attribute             | Type   | Description                                  | Example                                  |
| --------------------- | ------ | -------------------------------------------- | ---------------------------------------- |
| `session.id`          | string | Current active session identifier            | `"550e8400-e29b-41d4-a716-446655440000"` |
| `session.previous_id` | string | Previous session identifier (when available) | `"71260ACC-5286-455F-9955-5DA8C5109A07"`                  |

**Special Handling**: For `session.start` and `session.end` log records, the processors preserve the existing session attributes rather than overriding them with current session data, ensuring historical accuracy of session events.

## Best Practices

1. **Use SessionManagerProvider** - Register your session manager as a singleton for consistent access
2. **Configure Appropriate Timeouts** - Set session timeouts based on your app's usage patterns
3. **Add Span Processor Early** - Register the SessionSpanProcessor before creating spans
4. **Handle Session Events** - Set up SessionEventInstrumentation to capture session lifecycle

## Persistence

Sessions are automatically persisted and can be resumed on app restart:

- By default, active persisted sessions continue from their previous state
- Set `restorePersistedSession` to `false` to start a new session on clean start while linking and ending the persisted session
- Expired sessions create new sessions with proper `previous_id` linking
- The built-in storage implementation stores one versioned `Data` record instead of separate fields
- With the default configuration, existing `otel-session-*` fields in `UserDefaults.standard` are migrated on first read
- Unknown future records are preserved and disable writes for that manager, preventing an older SDK from replacing newer data
- Malformed records are cleared so persistence can recover on the next write
- Session starts and resets attempt an immediate save; rejected writes are retried
- `endSession()` attempts to clear the saved session so it is not restored or linked on restart; rejected removals are retried
- Access updates are coalesced and saved on a 30-second timer to minimize disk I/O

Migration only reads legacy fields in the configured `UserDefaults` suite and namespace. Changing either does not copy the previous session or remove its old keys. Unless a session already exists in the new location, the manager starts a new session chain.

### Ownership

The default manager uses `UserDefaults.standard` and is intended to be the only writer in its process. Use `SessionManagerProvider` instead of creating multiple default managers. App extensions use their own standard defaults container and therefore start an independent session chain.

`UserDefaultsSessionPersistence` accepts a suite and namespace, including an App Group suite, but one app or extension must own that record at a time. Requesting `.shared` access is currently rejected for every storage implementation because a session transition requires an atomic cross-process read, update, and write. Use separate namespaces for independent processes until shared transitions have an explicit coordination API.

## Thread Safety

All components are designed for concurrent access:

- `SessionManager` uses locks for thread-safe session access
- Concurrent lifecycle effects are published in session order without making one caller wait on another thread's exporter or observer callbacks
- `SessionManagerProvider` provides thread-safe singleton access
- `SessionStore` handles concurrent persistence operations safely
