# Users

Status: experimental. Names may change in any release. `user.hash` is at `development` stability in the [semantic conventions](https://opentelemetry.io/docs/specs/semconv/registry/attributes/user/).

The **`UserManager`** class tells users apart without exporting who they are. It holds one hash, stores it across launches, and two processors stamp it as `user.hash` on spans and log records. Until the app sets a user, the hash is a random value, so telemetry from one installation correlates before anyone signs in.

![A timeline of one installation. The first launch generates and stores random hash A, and a restart restores it. Calling setRawUserHash with an id and an email stores their HMAC in its place, and reset stores a new random hash B. A span that starts before setRawUserHash and ends after it keeps A. The id and email are never stored, stamped or logged.](img/user-timeline.svg)

Register both processors, ahead of the exporter:

```swift
import Users

let tracerProvider = TracerProviderBuilder()
  .add(spanProcessor: UserSpanProcessor())
  .add(spanProcessor: BatchSpanProcessor(spanExporter: spanExporter))
  .build()
let loggerProvider = LoggerProviderBuilder()
  .with(processors: [
    UserLogRecordProcessor(nextProcessor: BatchLogRecordProcessor(logRecordExporter: logExporter))
  ])
  .build()
```

Set the user at sign-in and at each signed-in launch, one of two ways, and reset at sign-out:

```swift
let user = UserManagerProvider.getInstance()

user.setRawUserHash([accountId, email]) // this module hashes them
user.setUserHash(hashFromServer)        // the app already hashed them
user.reset()
```

> [!WARNING]
> `setRawUserHash(_:)` receives personal data. The hash it makes is a pseudonym, not anonymous data: it still links one user's telemetry, and whoever holds the key can test guesses at an identifier. Pass only what you may process for this purpose. If you can hash on a server, use `setUserHash(_:)`, which hashes nothing and exports exactly what it is given.

## Instance properties

<dl>
<dt><code>userHash</code> <em>Read only</em></dt>
<dd>The current hash. Never empty.</dd>
</dl>

### `user.hash`

<dl>
<dt>On a span</dt>
<dd>The hash current when the span started. A span that outlives a sign-in keeps the user who started it.</dd>
<dt>On a log record</dt>
<dd>The hash current when the record was emitted.</dd>
</dl>

A span that already carries `user.hash` when it starts, or a record that already carries it, is left alone. The SDK's limits apply: a span already at its attribute count limit gets no `user.hash`, and a length limit under 64 truncates it.

### Hashing

`setRawUserHash(_:)` computes HMAC-SHA256 and writes it as 64 lowercase hexadecimal digits. A plain SHA-256 would not hide an email address: anyone with the telemetry could hash a list of addresses and compare. The key prevents that, so where the key lives decides what the hash protects.

| `hashKey`         | Same user on two devices                                          | Who can test a guess at an identifier                                                |
| ----------------- | ----------------------------------------------------------------- | ------------------------------------------------------------------------------------ |
| None, the default | Different hashes, unless one was restored from the other's backup | Whoever holds that installation's storage or a backup of it, where its random key is |
| Given by the app  | The same hash                                                     | Whoever holds the key, or extracts it from the app                                   |

To get one hash per user without shipping a key, compute it on a server and pass it to `setUserHash(_:)`.

Order matters. Each identifier is length-prefixed, so `["ab", "c"]` and `["a", "bc"]` differ, and composed to Unicode NFC, so equal strings hash alike. Normalize case and whitespace before the call.

### Lifecycle

| Event                          | Hash                                                                                                                        | Source                                                                                                      |
| ------------------------------ | --------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------- |
| First launch                   | Random, stored                                                                                                              | This module                                                                                                 |
| Relaunch                       | Restored                                                                                                                    | [`UserDefaults`][defaults]: "a persistent store for app-specific and system-wide settings"                  |
| `setRawUserHash(_:)`           | HMAC, stored                                                                                                                | [`UserDefaults`][defaults]: "updates its in-memory version", then "writes the value to disk asynchronously" |
| `setUserHash(_:)`              | The one given, stored                                                                                                       | As above                                                                                                    |
| `reset()`                      | New random, stored                                                                                                          | This module. The installation's key stays, so a returning user gets the same hash                           |
| Device backup                  | Included, with the key                                                                                                      | [`UserDefaults`][defaults]: "includes any persistent defaults databases in the backup data"                 |
| App deleted and reinstalled    | New random, and new key                                                                                                     | Not documented                                                                                              |
| Launch before the first unlock | If storage is unreadable, a new random hash overwrites the stored one, and the next `setRawUserHash(_:)` overwrites the key | Not documented; not verified                                                                                |

<dl>
<dt>Gaps</dt>
<dd>The installation's key is in <code>UserDefaults</code>, which Apple says <a href="https://developer.apple.com/documentation/foundation/userdefaults">"stores information on disk in an unencrypted format"</a>. A crash reported on the next launch carries the user current then, not the one who crashed. Each manager reads storage only when created, so use one per storage key, in one process: the last to write wins. A new <code>hashKey</code> takes effect at the next <code>setRawUserHash(_:)</code>. Metrics carry no <code>user.hash</code>.</dd>
<dt>Opting out</dt>
<dd>Leave the processors out. Nothing is generated or stored until a manager is created; a processor creates one at its first span or record.</dd>
<dt>Privacy manifest</dt>
<dd>Apps must declare <code>UserDefaults</code> in <code>PrivacyInfo.xcprivacy</code>, <a href="https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api">as a required-reason API</a>. This package ships no manifest.</dd>
</dl>

[defaults]: https://developer.apple.com/documentation/foundation/userdefaults

## Instance methods

### `UserManager`

<dl>
<dt><code>init(hashKey:userDefaults:storageKey:)</code></dt>
<dd>Restores the stored hash, or generates and stores a random one. <code>hashKey</code> keys <code>setRawUserHash(_:)</code>; an empty one counts as none. Storage defaults to <code>.standard</code>, under <code>otel-user-hash</code>.</dd>
<dt><code>setRawUserHash(_:)</code></dt>
<dd>Takes a list of raw identifiers, such as an account ID and an email address, hashes them and sets the result. The identifiers are never stored, stamped or logged. A list with nothing in it, or only empty strings, changes nothing. Needs CryptoKit.</dd>
<dt><code>setUserHash(_:)</code></dt>
<dd>Sets a hash the app has already made safe to export, stamped exactly as given. An empty string changes nothing.</dd>
<dt><code>reset()</code></dt>
<dd>Replaces the hash with a new random value.</dd>
</dl>

Each change posts `UserManager.didChangeNotification`, with the manager as its object.

### `UserManagerProvider`

<dl>
<dt><code>register(userManager:)</code> <em>Static</em></dt>
<dd>Shares a manager, such as one with a <code>hashKey</code>. Processors read it at each span or record, so one registered later still reaches them.</dd>
<dt><code>getInstance()</code> <em>Static</em></dt>
<dd>Returns the shared manager, creating a default one on first use.</dd>
</dl>

## Specifications

| Name        | Kind      | Specification                                                                                                                                   |
| ----------- | --------- | ----------------------------------------------------------------------------------------------------------------------------------------------- |
| `user.hash` | Attribute | [OpenTelemetry semantic conventions](https://opentelemetry.io/docs/specs/semconv/registry/attributes/user/), as `SemanticConventions.User.hash` |

The convention describes `user.hash` as a "unique user hash to correlate information for a user in anonymized form". The random value that stands in before sign-in is this module's own use.

## Compatibility

| Platform                                      | Minimum         | Stamps `user.hash` | `setRawUserHash(_:)` | Tested on                                   |
| --------------------------------------------- | --------------- | :----------------: | :------------------: | ------------------------------------------- |
| iOS                                           | 15              | ✓                  | ✓                    | Simulator: unit tests and integration tests |
| macOS                                         | 12              | ✓                  | ✓                    | Unit tests                                  |
| iPadOS, tvOS, watchOS, visionOS, Mac Catalyst | 15, 15, 8, 1, — | ✓                  | ✓                    | —                                           |
| Linux, Windows                                | —               | ✓                  | —, no CryptoKit      | —                                           |

Untested rows describe the code, not observed telemetry. The integration tests cover the generated hash; unit tests cover `setRawUserHash(_:)`.

## See also

- [Sessions](../Sessions/README.md): `session.id`, which changes while `user.hash` persists
- [Resource extension](../SDKResourceExtension/README.md): `app.installation.id`, which the app cannot set
- [Crash](../Crash/README.md): crash logs reported on the next launch
- [`HMAC`](https://developer.apple.com/documentation/cryptokit/hmac) and [`UserDefaults`](https://developer.apple.com/documentation/foundation/userdefaults)
- [AwsOtelSwift `AwsUIDManager`](https://github.com/aws-observability/aws-otel-swift/blob/main/Sources/AwsOpenTelemetryCore/User/AwsUIDManager.swift): the design this module started from, which stamps a raw `user.id`
