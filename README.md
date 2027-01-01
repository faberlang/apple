# Apple for Faber (`faberlang/apple`)

Swift runtime (`FaberRuntime`), cross-Apple platform host library (`FaberApple`), and Faber route contracts (`apple:*`) for building native **macOS 15+**, **iOS 18+**, **tvOS 18+**, **watchOS 11+**, and **visionOS 2+** applications with Faber and Swift 6.

**Starting an iOS project?** [Generate the SwiftUI shell](#starting-an-ios-app) with Faber 1.45.0. The generated project includes a tested Faber core, a SwiftUI store, a Simulator launcher and local archive tooling.

## What's Inside

- **`FaberRuntime`** (SwiftPM library): The Swift runtime required by Faber-generated Swift code (`FaberSermo`, `FaberRuntimeError`, `FaberConsole`, `FaberClock`, `FaberTensor`, `FaberMatrix`, `FaberRegex`, `Magnus`, `FaberLaneLaunch`).
- **`FaberApple`** (SwiftPM library): Swift 6 concurrency-safe Apple host helpers and `FaberAppleHost`, implementing standard `@faberlang/apple:*` routes across Apple platforms:
  - `apple:os/*` & `apple:macos/power/*`: `home_dir`, `env`, `now_secs`, `now_ms`, `log`, `platform`, `device_model`, `power/source`
  - `apple:fs/*`: `read_text`, `read_text_checked`, `write_text`, `exists`, `documents_dir`, `caches_dir`, `app_support_dir`, `list_dir`, `is_dir`, `mkdir_all`, `remove`
  - `apple:defaults/*`: `get_string`, `set_string`, `get_bool`, `set_bool`, `get_int`, `set_int`, `remove`
  - `apple:keychain/*`: encrypted `Security.framework` secret storage (`get_checked`, `exists_checked`, `set`, `delete`; legacy blocking `get`, `exists`)
  - `apple:clipboard/*`: `get_text`, `set_text` (macOS `NSPasteboard` / iOS `UIPasteboard`)
  - `apple:url/*`: outbound system URL opening (`open`) and removable inbound custom URL / Universal Link callback subscriptions (`subscribe_inbound`, `unsubscribe_inbound`)
  - `apple:json/*`: Foundation-backed dot-path JSON inspection, ordered parse-once batching, and quoting (`has`, `get`, `len`, `raw`, `quote`, `batch`)
  - `apple:http/*`: asynchronous `URLSession` HTTP client with cancellation (`request`, `cancel`)
  - `apple:ws/*`: persistent bidirectional `URLSessionWebSocketTask` client (`connect`, `send`, `ping`, `close`, `state`)
  - `apple:net/*`: advisory `NWPathMonitor` subscriptions with ordered snapshots (`subscribe`, `unsubscribe`, `current`) — never gates requests or auto-reconnects
  - `apple:app/*`: app runloop (`run`), activation policy (`set_policy`), `activate`, `quit`, named timers (`start_timer`, `stop_timer`), shared lifecycle subscriptions (`subscribe_lifecycle`, `unsubscribe_lifecycle`), Launch at Login (`launch_at_login_status`, `set_launch_at_login` via `SMAppService.mainApp`), and SwiftUI state invalidation (`notify_ui`)
  - `apple:notify/*`: `UNUserNotificationCenter` non-prompting async status lookup (`get_status`), authorization request (`request_auth`), deprecated nonblocking snapshot (`is_allowed`), local notification posting with click callbacks (`post`), and removal (`remove`)
  - `apple:macos/menubar/*`: `NSStatusItem` button (`set_button`), declarative JSON `NSMenu` with click/open callbacks (`set_menu`), and `remove`
  - `apple:macos/window/*`: native `NSWindow` / floating utility & HUD `NSPanel` with `WKWebView` (JS→Faber `window.webkit.messageHandlers.faber.postMessage`) or native text mode (`open`, `set_content`, `set_title`, `set_frame`, `show`, `hide`, `close`, `is_visible`)
  - `apple:macos/hotkey/*`: global shortcuts via Carbon `RegisterEventHotKey` (`register`, `unregister`, `unregister_all`, `list`) and live `modifier_flags`
  - `apple:macos/accessibility/*` & `apple:macos/windows/*`: Accessibility trust (`is_trusted`, `request_trust`), top-left-normalized `NSScreen` geometry (`screens`), and `AXUIElement` window inspection, focusing, moving, and resizing (`focused`, `list`, `set_frame`, `set_focused_frame`, `focus`)
  - `apple:macos/process/*`: managed child process groups with isolated pgid, line-buffered stdout/stderr streaming, stdin piping, group signaling, and automatic shutdown on `quit` (`spawn`, `write_stdin`, `close_stdin`, `signal`, `is_running`, `list`)
  - `apple:ios/share`: iOS-only `UIActivityViewController` share sheet for text and `http`/`https` URLs, anchored strictly to the originating scene (with valid iPad popover anchor) and returning correlated completion events via `FaberAppleEvents`
  - `apple:ios/haptics/*`: iOS-only UIKit feedback generators (`selection`, `impact`, `notification`) invoked on `@MainActor`, returning explicit acceptance vs invalid/unsupported results without implying perceptible hardware vibration
  - `apple:ios/biometrics/*`: iOS-only biometric capability query (`availability`) and cancellable biometric authentication (`authenticate`, `cancel`) backed by `LocalAuthentication` (`LAContext`) without silently substituting passcode-only verification
  - `apple:ios/web_auth/*`: iOS-only cancellable `ASWebAuthenticationSession` adapter anchored to the requesting scene with strict callback destination validation, distinct completion/cancellation/unavailable/error events via `FaberAppleEvents`, and sanitized diagnostics (`start`, `cancel`)
- **`src/*.fab`**: Reference Faber route contracts (`os.fab`, `fs.fab`, `defaults.fab`, `keychain.fab`, `clipboard.fab`, `url.fab`, `json.fab`, `http.fab`, `ws.fab`, `net.fab`, `app.fab`, `notify.fab`, `menubar.fab`, `window.fab`, `hotkey.fab`, `windows.fab`, `process.fab`, `share.fab`, `haptics.fab`, `ios_biometrics.fab`, `web_auth.fab`) under route namespace `@faberlang/apple`.
- **`examples/hello-apple/`**: Complete multi-module Faber package + cross-platform macOS & iOS SwiftUI app demonstrating bidirectional Swift ↔ Faber integration.
- **`Tests/HostProbeFixture/`**: Reusable Swift 6 CLI probe exercising freshly emitted `FaberHost` bindings and dynamic `FaberAppleHost.dispatch` routing against the real `FaberRuntime` and `FaberApple` products.

## Bidirectional Events (Host → Faber Callbacks)

Following the same callback-route convention as `faberlang/cloudflare`, asynchronous and UI host routes accept a Faber `answer` route name (e.g. `"@owner/app:hotkey"`, `"@owner/app:menu_action"`, `"@owner/app:timer"`). When an event fires—app launch/termination, timer tick, menu item click, window close/WebView message, notification click, or global hotkey—`FaberAppleEvents.dispatch` serializes delivery onto `@MainActor` (inline when already on the main thread) and invokes `FaberSermo.answer(route, opener: payload)`. After mutating shared state, Faber can call `apple:app/notify_ui` with a topic string to trigger SwiftUI observers registered via `FaberAppleEvents.onUIInvalidated` or `FaberAppleEvents.addUIInvalidationObserver`.

For turnkey macOS menubar or background utility apps without SwiftUI boilerplate, `FaberAppleApp.run(...)` starts `NSApplication`, applies the activation policy, invokes your launch route, and keeps the app running:

```swift
import FaberApple
import FaberRuntime

extension FaberAppleHost: FaberHost {}

faberInstallRoutes()
FaberAppleApp.run(
    host: FaberAppleHost(logSubsystem: "com.example.myapp"),
    policy: "accessory",
    launchRoute: "@example/myapp:launch",
    terminateRoute: "@example/myapp:terminate"
)
```

## Shared Lifecycle Callbacks (`apple:app/subscribe_lifecycle`, `apple:app/unsubscribe_lifecycle`)

Available on **macOS 15+**, **iOS 18+**, **tvOS 18+**, **watchOS 11+**, and **visionOS 2+** via `src/app.fab`, `FaberAppleApp`, `FaberAppleEvents`, and `FaberAppleHost` (both short `apple:app/...` and canonical `@faberlang/apple:app/...` names).

| Route | Opener payload | Return | Faber wrapper (`src/app.fab`) |
| --- | --- | --- | --- |
| `apple:app/subscribe_lifecycle` | `[name, callback_route]` (`list<string>`) | `bool` | `subscribe_lifecycle(string name, string callback_route) → bool` |
| `apple:app/unsubscribe_lifecycle` | `name` (`string`) | `bool` | `unsubscribe_lifecycle(string name) → bool` |

- **Callback payload & threading:** Registered `answer` routes receive the exact lowercase phase string `"active"`, `"inactive"`, or `"background"` as their string opener, delivered serially on `@MainActor` through `FaberAppleEvents.dispatch`. Faults thrown by a callback route are logged via `FaberAppleOS.log` without crashing the host.
- **Initial delivery & deduplication:** Subscribing before the application shell reports a real phase registers silently (no synthetic `"active"` is emitted). Subscribing or replacing a subscription after a phase has been reported immediately delivers the current aggregate phase as the initial event. Duplicate consecutive phase reports are suppressed.
- **Replacement, removal, & late events:** Re-subscribing with the same trimmed `name` replaces the route and invalidates the previous token; unsubscribing removes it and returns `true` once (`false` if absent or blank). Late or out-of-order queued deliveries for replaced, removed, reset, or superseded sequences are dropped on `@MainActor` before invoking `FaberSermo.answer`.
- **Failure behavior:** Wrong opener types throw `FaberSermoFault(kind: "wrong_type")`; lists with fewer than two elements throw `FaberSermoFault(kind: "invalid_argument")`; blank/whitespace `name` or `callback_route` returns `false` without mutating existing subscriptions. With no host installed, the `src/app.fab` wrappers fall back to `false` and direct `FaberSermo.open` fails closed with `FaberSermoFault(kind: "unavailable")`. Unknown tokens passed to `FaberAppleApp.reportLifecyclePhase(_:)` return `false` and are ignored.

### SwiftUI & macOS Integration

- **SwiftUI (iOS, macOS, tvOS, watchOS, visionOS):** Attach a single app-level `.onChange(of: scenePhase, initial: true)` observer on your root `Scene` and forward the real `"active"`, `"inactive"`, or `"background"` token to `FaberAppleApp.reportLifecyclePhase(_:)`. Do not create duplicate observers or synthesize `"active"` on launch.
- **macOS AppKit (`FaberAppleApp.run`):** `applicationDidFinishLaunching` and `applicationWillTerminate` continue dispatching `launchRoute` and `terminateRoute` unchanged, while `applicationDidBecomeActive`, `applicationDidResignActive`, and `applicationDidHide` forward `.active`, `.inactive`, and `.background` to `FaberAppleApp.reportLifecyclePhase(_:)`.

### Reconciling `apple:ws/state` on Resume

Mobile OSes can suspend and drop background WebSocket connections without delivering a timely close frame before suspension. A socket-using app should track desired connection IDs in Faber, subscribe via `apple:app/subscribe_lifecycle`, and on `"active"` check `apple:ws/state` for each desired socket:

```faber
answer 'app:lifecycle' (string phase) → bool {
    if phase ≡ "active" {
        let string current ← ws.state("stream")
        if current ≡ "closed" or current ≡ "none" {
            let bool ? ← ws.connect("stream", "wss://example.com/ws", "", "@owner/app:ws_msg", "@owner/app:ws_state")
        }
    }
    return true
}
```

Connections reporting `"open"` or `"connecting"` are left untouched; any connection dropped while suspended (`"closed"` or `"none"`) is reconnected once on resume.

## Inbound Custom URLs and Universal Links (`apple:url/subscribe_inbound`, `apple:url/unsubscribe_inbound`)

Available on **macOS 15+**, **iOS 18+**, **tvOS 18+**, **watchOS 11+**, and **visionOS 2+** via `src/url.fab`, `FaberAppleURL`, `FaberAppleEvents`, and `FaberAppleHost` (both short `apple:url/...` and canonical `@faberlang/apple:url/...` names). Outbound `apple:url/open` is preserved unchanged. URL interpretation and routing decisions stay in the application.

| Route | Opener payload | Return | Faber wrapper (`src/url.fab`) |
| --- | --- | --- | --- |
| `apple:url/open` | `url` (`string`) | `bool` | `open(string url) → bool` |
| `apple:url/subscribe_inbound` | `[name, callback_route]` (`list<string>`) | `bool` | `subscribe_inbound(string name, string callback_route) → bool` |
| `apple:url/unsubscribe_inbound` | `name` (`string`) | `bool` | `unsubscribe_inbound(string name) → bool` |

- **Callback payload & threading:** Registered `answer` routes receive a deterministic sorted-key JSON string (`FaberAppleInboundURLEvent`, decodable via `FaberAppleURL.decodeInboundEvent(_:)` or `apple:json/*`) delivered serially on `@MainActor` through `FaberAppleEvents.dispatch`:
  ```json
  {"cold_start":true,"source":"open_url","url":"faberappleurl://item/a%20b?token=x%3Dy#frag%202"}
  ```
  - `url`: raw URL string preserved verbatim (percent-encoding, query string, and fragment are never decoded, stripped, or normalized; slashes are not escaped).
  - `source`: originating shell hook — `"open_url"`, `"universal_link"`, or `"app_delegate"`.
  - `cold_start`: `true` if the event was buffered before the first subscription registered, `false` if delivered to an active subscription.
- **Startup ordering & cold-start buffering:**
  - Events arriving before any subscription has ever been registered are buffered in arrival order (bounded at 64 entries, dropping oldest if exceeded) with `cold_start: true`.
  - The first valid subscription drains and clears that buffer **once** in arrival order. Subsequent subscriptions and replacements never replay stale cold-start events.
  - Once at least one subscription has been registered, events arriving with zero active subscriptions are dropped (returning `false`) rather than buffered into cold-start state.
  - Call `FaberAppleURL.resetInbound()` on teardown or between tests to clear subscriptions, buffered cold-start events, and deduplication history while suppressing late queued callbacks.
- **Cross-hook deduplication vs. intentional repeated opens:**
  - When no `eventID` is supplied, identical URL strings arriving from a *different* `FaberAppleURLSource` within the dedup window (`0.75s`) are suppressed as cross-hook duplicates (for example, the same event firing both `reportUserActivity` and SwiftUI `.onOpenURL`, or AppKit `application(_:open:)` and `.onOpenURL`).
  - Repeated opens of the same URL from the *same* source (or from any source after the window expires) are delivered as intentional repeated opens.
  - Callers that know an explicit event identifier may pass `eventID:` to `reportInboundURL(_:source:eventID:)` or `reportUserActivity(_:eventID:)`: matching `eventID`s are suppressed within the window, while distinct non-empty `eventID`s always deliver.
- **Replacement, removal, & late events:** Re-subscribing with the same trimmed `name` replaces the route and invalidates the previous token so queued late callbacks are dropped on `@MainActor`. Unsubscribing removes the route and returns `true` once (`false` if absent or blank).
- **Validation & failure behavior:**
  - Wrong opener types throw `FaberSermoFault(kind: "wrong_type")`; lists with fewer than two elements throw `FaberSermoFault(kind: "invalid_argument")`; blank/whitespace `name` or `callback_route` returns `false` without mutating existing subscriptions.
  - Malformed inbound URLs (empty, leading/trailing whitespace, ASCII control characters, missing scheme, or invalid `URL(string:)`) return `false` without buffering or dispatching.
  - `reportUserActivity(_:)` accepts only `NSUserActivityTypeBrowsingWeb` with a valid `http`/`https` `webpageURL` containing a non-empty host; all other activities return `false`.
  - With no host installed, direct `FaberSermo.open` fails closed with `FaberSermoFault(kind: "unavailable")` and `src/url.fab` wrappers fall back to `false`.
- **Log hygiene:** `FaberAppleURL` and `FaberAppleInboundURLRegistry` never log full URLs. Inbound URL callback delivery uses `FaberAppleEvents.dispatch(..., redactErrorDetails: true)` so faults thrown by a callback route omit the error description from OS logs instead of leaking query tokens or fragments. Application handlers must likewise avoid logging full inbound URLs.

### Shell Forwarding Hooks

- **SwiftUI (iOS, macOS, tvOS, watchOS, visionOS):**
  ```swift
  .onOpenURL { url in
      FaberAppleURL.reportInboundURL(url, source: .openURL)
  }
  .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
      FaberAppleURL.reportUserActivity(activity)
  }
  ```
- **macOS AppKit (`FaberAppleApp.run`):** `FaberAppleAppDelegate` automatically forwards `application(_:open:)` with `source: .appDelegate` and `application(_:continue:restorationHandler:)` through `FaberAppleURL.reportUserActivity(_:)`.

### Custom URL Scheme Fixture (`simctl openurl`)

Register custom schemes under `CFBundleURLTypes` in `Info.plist` (or `info.properties.CFBundleURLTypes` in XcodeGen). Run the included unsigned Simulator fixture to verify cold-start delivery, running-app delivery, intentional repeats, percent-encoding/query/fragment fidelity, and log hygiene:

```bash
./scripta/bootstrap-toolchain --exec -- ./scripta/verify-url-scheme-simulator --udid "$SIM_ID"
```

### Universal Links: Associated-Domain Setup & Signed Verification

Automated tests and Simulator runs exercise `FaberAppleURL.reportUserActivity(_:)` with synthetic `NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)` objects. **Synthetic browsing activities do not prove Apple Associated Domains CDN fetching or OS link claiming.** Complete signed verification separately:

1. Host an `apple-app-site-association` (AASA) JSON file at `https://<domain>/.well-known/apple-app-site-association` over HTTPS with `Content-Type: application/json`, no redirects, and your `<TEAM_ID>.<BUNDLE_ID>` app ID and allowed paths.
2. Add the **Associated Domains** capability (`com.apple.developer.associated-domains` entitlement) containing `applinks:<domain>` to your signed app target and regenerate provisioning profiles.
3. Build and install the signed app on a physical device (or a Simulator configured with a live AASA server and `applinks:<domain>?mode=developer` during development).
4. Confirm link association with `swcutil` / `xcrun simctl spawn <udid> swcutil` or on-device Settings diagnostics, then open an `https://<domain>/...` link from Messages/Notes/Safari (both cold start and running app) and verify the app opens and delivers a single `FaberAppleInboundURLEvent` with `source: "universal_link"`, intact percent-encoding/query/fragment, and no sensitive URL contents in logs.

## Advisory Network Path Monitoring (`apple:net/*`)

Available on **macOS 15+**, **iOS 18+**, **tvOS 18+**, **watchOS 11+**, and **visionOS 2+** via `src/net.fab`, `FaberAppleNet`, `FaberAppleEvents`, and `FaberAppleHost` (both short `apple:net/...` and canonical `@faberlang/apple:net/...` names).

| Route | Opener payload | Return | Faber wrapper (`src/net.fab`) |
| --- | --- | --- | --- |
| `apple:net/subscribe` | `[name, callback_route]` (`list<string>`) | `bool` | `subscribe(string name, string callback_route) → bool` |
| `apple:net/unsubscribe` | `name` (`string`) | `bool` | `unsubscribe(string name) → bool` |
| `apple:net/current` | none | `string` (JSON) | `current() → string` |

- **Advisory only:** `apple:net/*` never gates `apple:http/*` or `apple:ws/*` requests and never triggers automatic reconnection. Apps decide how to react to path updates.
- **Start/stop lifecycle & initial delivery:** Registering the first active subscription starts a single shared `NWPathMonitor` on a background queue. Removing the last active subscription cancels the monitor and resets cached state back to unobserved (`"pending"`).
  - Subscribing **before** the first observation arrives registers silently and emits no synthetic `"unsatisfied"` (offline) event.
  - Subscribing or replacing a subscription **after** an observation has been recorded immediately delivers the latest snapshot as the initial event with a new `subscription_id` and strictly advancing `sequence`.
- **Event payload JSON (`FaberAppleNetEvent`, delivered serially on `@MainActor` via `FaberAppleEvents`):**
  ```json
  {"interfaces":["cellular","wifi"],"is_constrained":false,"is_expensive":true,"name":"main","sequence":2,"status":"satisfied","subscription_id":"550E8400-E29B-41D4-A716-446655440000"}
  ```
  - `name`: trimmed caller subscription name.
  - `subscription_id`: unique UUID string regenerated on each `subscribe` call (including replacements and restarts).
  - `sequence`: monotonically increasing integer (`UInt64`, starting at `1`) guaranteeing ordered delivery and stale-event rejection.
  - `status`: `"satisfied"`, `"unsatisfied"`, `"requires_connection"`, `"unavailable"` (when `Network` or monitor provider is unavailable), or `"unknown"` (`@unknown default`). Modeled independently from `interfaces` and cost flags.
  - `interfaces`: sorted, deduplicated array of active interface types (`"wifi"`, `"cellular"`, `"wired_ethernet"`, `"loopback"`, `"other"`, or `"unknown"` for future `@unknown default` types).
  - `is_expensive` / `is_constrained`: booleans from `NWPath`. Cost-only changes (same `status` and `interfaces` with flipped `is_expensive` or `is_constrained`) emit a new ordered update; exact duplicates are collapsed.
- **Current snapshot JSON (`apple:net/current`, `FaberAppleNetCurrentSnapshot`):**
  ```json
  {"interfaces":[],"is_constrained":false,"is_expensive":false,"observed":false,"sequence":0,"status":"pending"}
  ```
  - Distinguishes **no first observation** (`observed: false, status: "pending"`), **confirmed offline** (`observed: true, status: "unsatisfied"`), **unavailable monitor** (`observed: true, status: "unavailable"`), and **no-host wrapper fallback** (`observed: false, status: "unavailable"`).
- **Replacement, teardown & late-event suppression:** Replacing a subscription with the same trimmed `name` issues a new `subscription_id`, stops deliveries to the previous route, and drops queued late events for the replaced token on `@MainActor`. Unsubscribing removes the subscription (`true` once, `false` if absent or blank), and removing the last subscription cancels the monitor so late callbacks from the stopped monitor are rejected even across restarts. Call `FaberAppleNet.reset()` on teardown or between tests.
- **Failure behavior:** Wrong opener types throw `FaberSermoFault(kind: "wrong_type")`; lists with fewer than two elements passed to `apple:net/subscribe` throw `FaberSermoFault(kind: "invalid_argument")`; blank or whitespace-only `name` / `callback_route` values return `false` synchronously without starting the monitor or mutating existing subscriptions. With no host installed, direct `FaberSermo.open` fails closed with `FaberSermoFault(kind: "unavailable")`, while `src/net.fab` wrappers fall back to `false` (or the `observed: false, status: "unavailable"` JSON snapshot for `current()`).

## Checked File Reads (`apple:fs/read_text_checked`)

`apple:fs/read_text_checked` (available on macOS 15+, iOS 18+, tvOS 18+, watchOS 11+, and visionOS 2+) performs a single file read without an existence preflight, strictly decodes UTF-8 (`String(data:encoding: .utf8)`), and returns an unambiguous string payload:

| Payload | Meaning |
| --- | --- |
| `"ok\n" + text` | Readable UTF-8 file. Empty files return `"ok\n"`; line breaks, delimiters, Unicode, and literal strings such as `"missing"` or `"error\n..."` round-trip verbatim after the first 3 bytes. |
| `"missing"` | Confirmed no-file error only (`ENOENT`, or bare `CocoaError.fileReadNoSuchFile`). |
| `"error\n" + reason` | Any other failure: invalid path (`""` or NUL byte), invalid UTF-8 bytes, directory (`EISDIR`), non-directory path component (`ENOTDIR`), permission denial (`EACCES` / `fileReadNoPermission`), or any other I/O error. |

- **No-host fallback:** `read_text_checked` in `src/fs.fab` falls back to `"error\nhost unavailable"` when no host is installed or the route faults, so callers never mistake an unavailable host for an empty or missing file.
- **Swift helper:** `FaberAppleFSReadResult.parse(_:)` decodes the canonical wire payload and returns `nil` for malformed or ambiguous strings (such as `""`, `"ok"`, `"missing\n"`, or `"error"`).
- **Legacy compatibility:** `apple:fs/read_text` (returns `""` on failure) and atomic `apple:fs/write_text` are preserved unchanged.

## Checked Async Keychain Lookups (`apple:keychain/get_checked`, `apple:keychain/exists_checked`)

Available on **macOS 15+**, **iOS 18+**, **tvOS 18+**, **watchOS 11+**, and **visionOS 2+** via `src/keychain.fab`, `FaberAppleKeychain`, `FaberAppleEvents`, and `FaberAppleHost` (both short `apple:keychain/...` and canonical `@faberlang/apple:keychain/...` names).

| Route | Opener payload | Return | Faber wrapper (`src/keychain.fab`) |
| --- | --- | --- | --- |
| `apple:keychain/get_checked` | `[id, service, account, callback_route]` (`list<string>`) | `bool` | `get_checked(string id, string service, string account, string callback_route) → bool` |
| `apple:keychain/exists_checked` | `[id, service, account, callback_route]` (`list<string>`) | `bool` | `exists_checked(string id, string service, string account, string callback_route) → bool` |

- **Non-blocking worker execution & `@MainActor` delivery:** Both routes construct and execute `Security.framework` queries on a concurrent background worker queue (never blocking the UI or main actor), then deliver exactly one correlated reply per accepted request serially on `@MainActor` through `FaberAppleEvents.dispatch`. `exists_checked` never sets `kSecReturnData` and never decodes secret bytes.
- **Request correlation & lossless JSON payload:** Callback routes receive a deterministic sorted-key JSON string (`FaberAppleKeychainLookupResponse`, decodable via `FaberAppleKeychain.decodeLookupResponse(_:)` or `apple:json/*`). Overlapping requests (even with identical caller `id` values) are tracked by unique internal tokens so each preserves its `id` and delivers exactly once.
  - `get_checked` found (including empty `""`): `{"id":"...","operation":"get","status":"ok","value":"..."}` (`"value":""` is preserved and distinct from missing; newlines, tabs, quotes, backslashes, NUL bytes, Unicode, and literal `"missing"` / `"error"` round-trip verbatim).
  - `get_checked` missing (`errSecItemNotFound` only): `{"id":"...","operation":"get","status":"missing"}` (`value` omitted).
  - `exists_checked` found: `{"exists":true,"id":"...","operation":"exists","status":"ok"}` (`value` omitted).
  - `exists_checked` missing (`errSecItemNotFound` only): `{"exists":false,"id":"...","operation":"exists","status":"missing"}` (`value` omitted).
  - Either route on failure: `{"error":"<non-secret>","error_kind":"<kind>","id":"...","operation":"get|exists","os_status":<int>,"status":"error"}` (`os_status` omitted when no `OSStatus` applies; `value` and `exists` always omitted).
- **Failure classification & secret hygiene:**
  - `error_kind` values are `invalid_query`, `unavailable`, `locked`, `denied`, `invalid_data`, and `status`. **Only `errSecItemNotFound` produces `status: "missing"`.** Locked (`errSecInteractionNotAllowed`, `errSecInteractionRequired`), permission/entitlement (`errSecAuthFailed`, `errSecMissingEntitlement`, `errSecUserCanceled`), decode/invalid UTF-8, and provider errors always produce `status: "error"` and must never be treated as logout or absence.
  - Wrong opener types throw `FaberSermoFault(kind: "wrong_type")`; lists with fewer than four elements throw `FaberSermoFault(kind: "invalid_argument")`; blank/whitespace `id` or `callback_route` returns `false` synchronously without scheduling work or emitting a callback.
  - Blank/whitespace `service` or `account` with a valid `id` and `callback_route` returns `true` and delivers `status: "error"`, `error_kind: "invalid_query"` asynchronously.
  - With no host installed, direct `FaberSermo.open` fails closed with `FaberSermoFault(kind: "unavailable")` and `src/keychain.fab` wrappers fall back to `false`.
  - Secret bytes are never embedded in error messages, JSON error envelopes, or `FaberAppleEvents` fault logs. Callback handlers must likewise avoid logging their payload or echoing secret values in thrown errors.
- **Teardown & late-event suppression:** Call `FaberAppleKeychain.resetPendingLookups()` on sign-out, teardown, or between tests. In-flight lookups are prevented from enqueueing replies after reset, and replies already queued onto `@MainActor` are dropped before invoking `FaberSermo.answer`.
- **Legacy synchronous deprecation:** `apple:keychain/get` and `apple:keychain/exists` remain implemented for source compatibility, but are deprecated for blocking UI / main-actor use (`@ faber deprecated` in `src/keychain.fab`, `@available(*, deprecated, ...)` on `FaberAppleKeychain.get` / `exists`, and deprecation notes on `FaberAppleHost`). Migrate UI/main-actor reads to `get_checked` / `exists_checked`.

### Simulation vs. Signed-Device Lock-State Verification

- **Simulated / automated evidence (`FaberAppleKeychainTests`, `HostProbeFixture`, CI):** Unit tests and the macOS/Simulator suites exercise delayed worker execution, non-blocking main-actor progress, overlapping correlation IDs, empty/Unicode/control-character fidelity, strict UTF-8 rejection, `errSecInteractionNotAllowed` / `errSecMissingEntitlement` / `errSecNotAvailable` classification via the injectable `QueryExecutor` seam, malformed input handling, unavailable-host behavior, deterministic teardown/late-event suppression, and a live disposable round trip when the host environment permits Keychain writes. **Injected status codes and Simulator runs do not prove physical device Secure Enclave or lock-state enforcement.**
- **Signed physical device verification (manual release/device check):**
  1. Build and sign a minimal iOS test app linking `FaberApple` and `FaberRuntime` with a provisioning profile that enables Keychain access.
  2. Write a disposable item using `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` (for testing lock state) under a dedicated test `service`/`account`.
  3. While unlocked, invoke `apple:keychain/exists_checked` and `apple:keychain/get_checked` and confirm `status: "ok"` with the expected `exists: true` / `value`.
  4. Lock the device and trigger a background task or delayed lookup while locked (no user interaction allowed). Confirm both routes deliver `status: "error"`, `error_kind: "locked"`, `os_status: -25308` (`errSecInteractionNotAllowed`) without blocking the UI, logging the secret, or transitioning app state to signed-out/missing.
  5. Unlock the device, repeat both lookups, confirm `status: "ok"` returns the intact secret, and delete the disposable item afterward (confirming `status: "missing"`).
  6. For pre-first-unlock verification on `kSecAttrAccessibleAfterFirstUnlock` items (used by `FaberAppleKeychain.set`), reboot the signed device without entering the passcode and verify background behavior similarly reports `error_kind: "locked"` rather than `"missing"`.

## Notification Authorization Status (`apple:notify/get_status`)

Available on **macOS 15+**, **iOS 18+**, **tvOS 18+**, **watchOS 11+**, and **visionOS 2+** via `src/notify.fab`, `FaberAppleNotify`, `FaberAppleEvents`, and `FaberAppleHost` (both short `apple:notify/...` and canonical `@faberlang/apple:notify/...` names).

| Route | Opener payload | Return | Faber wrapper (`src/notify.fab`) |
| --- | --- | --- | --- |
| `apple:notify/get_status` | `callback_route` (`string`) | `bool` | `get_status(string callback_route) → bool` |
| `apple:notify/is_allowed` *(deprecated)* | none | `bool` | `is_allowed() → bool` |

- **Non-prompting async lookup & `@MainActor` delivery:** `get_status` inspects `UNUserNotificationCenter.getNotificationSettings` without prompting and without any semaphore or synchronous wait. Every accepted lookup (including unbundled or missing-center environments) delivers **exactly one** serialized reply on `@MainActor` through `FaberAppleEvents.dispatch`.
- **Callback status payload:** Registered `answer` routes receive one lowercase string token (`FaberAppleNotificationStatus.rawValue`):
  - `"authorized"` — notifications permitted (`is_allowed` snapshot becomes `true`).
  - `"provisional"` — quiet/provisional notifications permitted (`is_allowed` snapshot becomes `true`).
  - `"ephemeral"` — temporary App Clip authorization on **iOS** (`#if os(iOS)`, `is_allowed` snapshot becomes `true`).
  - `"denied"` — user denied notifications (`is_allowed` snapshot becomes `false`).
  - `"not_determined"` — user has not yet been prompted (`is_allowed` snapshot becomes `false`).
  - `"unavailable"` — unbundled CLI/test process (fails the `.app` / `.appex` bundle guard), missing notification center, unknown future status, or platform without `UserNotifications` (`is_allowed` snapshot becomes `false`).
- **Deprecated nonblocking `is_allowed` snapshot:** `apple:notify/is_allowed` is preserved for source compatibility but deprecated (`@ faber deprecated` in `src/notify.fab`, `@available(*, deprecated, ...)` on `FaberAppleNotify.isAllowed()`). It never blocks or queries `UNUserNotificationCenter`:
  - **Cold start:** returns `false` (`FaberAppleNotify.lastKnownStatus == nil`) until a `get_status` or `request_auth` call completes.
  - **Refresh & monotonic ordering:** overlapping delayed `get_status` replies use monotonic generation numbers so an older reply never overwrites a newer cached snapshot, and duplicate completions are suppressed.
  - **Authorization changes:** `request_auth` updates the snapshot on grant (`"authorized"`) or clean non-error denial (`"denied"`), superseding earlier in-flight lookups. Changes made in System Settings / Settings are not pushed automatically; call `get_status` on launch and on lifecycle resume (`"active"` via `apple:app/subscribe_lifecycle`).
- **Failure behavior & teardown:** Wrong opener types throw `FaberSermoFault(kind: "wrong_type")`; blank or whitespace-only `callback_route` values return `false` synchronously without querying settings or emitting a callback. With no host installed, direct `FaberSermo.open` fails closed with `FaberSermoFault(kind: "unavailable")` and `src/notify.fab` wrappers fall back to `false`. Call `FaberAppleNotify.resetPendingLookups()` on teardown or between tests to drop in-flight and queued late callbacks and reset the cached snapshot.
- **Unchanged routes:** `apple:notify/request_auth`, `apple:notify/post` (including action click callbacks via `FaberAppleEvents`), and `apple:notify/remove` continue working with the same unbundled guard.

## Parse-Once JSON Batch Reads (`apple:json/batch`)

Available on **macOS 15+**, **iOS 18+**, **tvOS 18+**, **watchOS 11+**, and **visionOS 2+** via `src/json.fab`, `FaberAppleJSON.batch(json:queries:)`, and `FaberAppleHost` (both short `apple:json/batch` and canonical `@faberlang/apple:json/batch` names). No global document cache is retained across calls.

| Route | Opener payload | Return | Faber wrapper (`src/json.fab`) |
| --- | --- | --- | --- |
| `apple:json/batch` | `[json_str, op0, dot_path0, op1, dot_path1, ...]` (`list<string>`) | `list<string>` | `batch(string json_str, list<string> ops_and_paths) → list<string>` |

- **Result encoding (exact UTF-8 parity with single reads):** Returns one string per query in exact input order, preserving duplicates. Valid `op` values are `"has"` (`"true"` / `"false"`), `"get"` (extracted scalar/subtree string, or `""` for missing/`null`), `"len"` (decimal element/key count, or `"0"` for missing/scalar), and `"raw"` (re-serialized JSON subtree with sorted keys, `"null"` for JSON null, or `""` for missing).
- **Empty & miss behavior:** An empty query list (`[json_str]`) returns `[]` without parsing `json_str`. Invalid JSON or absent paths return per-item miss defaults (`"false"`, `""`, `"0"`, `""`) matching legacy single-read helpers byte-for-byte.
- **Malformed openers & legacy compatibility:** Missing `json_str`, odd-length `ops_and_paths`, or unknown/wrong-case ops throw `FaberSermoFault(kind: "invalid_argument")` before parsing; wrong opener types throw `FaberSermoFault(kind: "wrong_type")`. When no host is installed, the `src/json.fab` wrapper falls back to `[]`. Legacy single-read `apple:json/{has,get,len,raw,quote}` routes remain unchanged.
- **Measured benefit:** See [docs/json-read-benchmark.md](docs/json-read-benchmark.md) for `#30` selection data and `#31` before/after shipped results (`~11×` faster on 50-query walks including cold never-repeated documents, with `0 B` retained memory).

## iOS Scene Presentation Anchors

iOS adapters that present system UI (such as share sheets and web authentication sessions) need the `UIWindow` and presenting `UIViewController` belonging to the **requesting** scene. `FaberApple` exposes a small `@MainActor`, iOS-only registration hook (`FaberApplePresentation`, compiled only under `#if os(iOS)` so macOS and other non-iOS targets remain free of UIKit references) without adding a separate SwiftUI library product:

- **Deterministic scene identity:** Callers pass an explicit, non-empty `sceneID` (for example, `window.windowScene?.session.persistentIdentifier` or an app-owned identifier stored per window scene). Empty or whitespace-only IDs are rejected, and resolution never scans `UIApplication.shared.connectedScenes` to pick an arbitrary window when another scene is active.
- **Weak ownership & lifecycle safety:** Stored references to the `UIWindow`, `UIWindowScene`, and optional presenting `UIViewController` are always weak. `UIScene.didDisconnectNotification` automatically removes matching entries, and stale deallocated entries are pruned on access.
- **Token-checked removal:** `register(sceneID:window:presenter:)` returns a `FaberApplePresentationToken?`. Passing that token to `unregister(token:)` ensures late teardown from a replaced view cannot clear a newer anchor registered for the same `sceneID`. Use `unregister(sceneID:)` when explicitly tearing down a scene.
- **Explicit outcomes:** The internal scene resolver (`FaberApplePresentationRegistry`) reports either a ready `(window, presenter)` anchor on `@MainActor`, `.unavailable(...)` (invalid/missing/stale anchor, disconnected/inactive/background/mismatched scene, hidden window, missing or detached presenter), or `.busy(...)` (existing modal presentation or active transition on the presenter or its parent container) without redirecting to another window or hanging.

Attach a minimal `#if os(iOS)` `UIViewRepresentable` window reader in your SwiftUI app shell (navigation and SwiftUI state remain in your app):

```swift
#if os(iOS)
import SwiftUI
import UIKit
import FaberApple

struct ScenePresentationAnchorReader: UIViewRepresentable {
    let sceneID: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isHidden = true
        view.isUserInteractionEnabled = false
        view.onWindowChange = { [weak coordinator = context.coordinator] window in
            coordinator?.update(sceneID: sceneID, window: window)
        }
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        uiView.onWindowChange = { [weak coordinator = context.coordinator] window in
            coordinator?.update(sceneID: sceneID, window: window)
        }
        context.coordinator.update(sceneID: sceneID, window: uiView.window)
    }

    static func dismantleUIView(_ uiView: AnchorView, coordinator: Coordinator) {
        uiView.onWindowChange = nil
        coordinator.clear()
    }

    @MainActor
    final class Coordinator {
        private var token: FaberApplePresentationToken?
        private weak var registeredWindow: UIWindow?

        func update(sceneID: String, window: UIWindow?) {
            guard let window else {
                clear()
                return
            }
            if token?.sceneID == sceneID, registeredWindow === window {
                return
            }
            clear()
            token = FaberApplePresentation.register(sceneID: sceneID, window: window)
            registeredWindow = window
        }

        func clear() {
            if let token {
                FaberApplePresentation.unregister(token: token)
            }
            token = nil
            registeredWindow = nil
        }
    }

    final class AnchorView: UIView {
        var onWindowChange: ((UIWindow?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChange?(window)
        }
    }
}
#endif
```

Place `.background(ScenePresentationAnchorReader(sceneID: sceneID).frame(width: 0, height: 0))` inside each scene's root view.

## iOS Share Sheet (`apple:ios/share`)

`apple:ios/share` (canonical `@faberlang/apple:ios/share`, contract in `src/share.fab`, helper `FaberAppleShare`) presents a system `UIActivityViewController` for text and/or `http`/`https` URL content from the originating scene registered via `FaberApplePresentation`. File items and custom activity extensions are intentionally out of scope for this route.

- **Availability:** Supported on **iOS 18+** (compiled with `#if os(iOS)` guards so macOS and other targets remain free of UIKit references). On **macOS**, tvOS, watchOS, and visionOS, inputs are still validated and valid requests synchronously return `"rejected\nunsupported"` with no callback dispatched.
- **Request arguments (`list<string>` of length 5):** `[id, scene_id, text, url, callback_route]`
  - `id`: non-empty (trimmed) request identifier correlated to the completion event. Rejects duplicate active IDs until the prior request terminates.
  - `scene_id`: non-empty (trimmed) identifier passed to the scene anchor registry. Never falls back to another connected window if the scene is missing, inactive, backgrounded, hidden, busy, or disconnected.
  - `text`: optional string content (whitespace-only treated as omitted).
  - `url`: optional `http`/`https` URL string with a non-empty host (whitespace-only treated as omitted). Non-HTTP schemes (including `file://`), relative paths, and malformed URLs are rejected as `invalid_url`. At least one of `text` or `url` must be non-empty.
  - `callback_route`: non-empty (trimmed) Faber `answer` route invoked once on `@MainActor` via `FaberAppleEvents.dispatch`.
  - Passing anything other than a 5-element string list throws `FaberSermoFault(kind: "invalid_argument")` (or `wrong_type` for non-list openers).
- **Synchronous return payload (`FaberAppleShareResult`):**
  - `"accepted"`: Presentation started. Exactly **one** terminal completion event is guaranteed to be delivered to `callback_route` on `@MainActor`.
  - `"rejected\n<reason>"`: Request was rejected synchronously; **no** callback is dispatched and no scene/window/presenter is retained. Defined reasons:
    - Input validation: `invalid_id`, `invalid_scene_id`, `invalid_callback_route`, `empty_content`, `invalid_url`
    - Platform / host: `unsupported` (non-iOS targets), `host_unavailable` (`src/share.fab` fallback when no host is installed)
    - Scene & presenter state: `duplicate_request`, `missing_anchor`, `stale_anchor`, `scene_disconnected`, `scene_mismatch`, `scene_inactive`, `scene_in_background`, `window_hidden`, `missing_presenter`, `presenter_detached`, `busy_existing_presentation`, `busy_transition_in_progress`, `presentation_error`
- **Completion callback JSON payload (`FaberAppleShareEvent`):**
  ```json
  {"activity_type":"com.apple.UIKit.activity.CopyToPasteboard","completed":true,"error":"","id":"share-1","outcome":"completed","scene_id":"main"}
  ```
  - `outcome`: `"completed"` (`completed: true`), `"cancelled"` (user dismissed sheet without completing), or `"failed"` (asynchronous presentation/activity error, or originating scene disconnected while active).
  - Duplicate UIKit completions and late events after scene disconnect or `FaberAppleShare.cancelAll()` are dropped so callers receive strictly one terminal reply per accepted request.
- **iPad popover anchor:** When `popoverPresentationController` is present (iPad), `sourceView` is set to the originating presenter's loaded view (or its window), `sourceRect` is set to a valid centered `1×1` rect inside `sourceView.bounds`, and `permittedArrowDirections` is `[]` so presentation never crashes.

## iOS Haptic Feedback (`apple:ios/haptics/*`)

`apple:ios/haptics/*` (canonical `@faberlang/apple:ios/haptics/*`, contract in `src/haptics.fab`, helper `FaberAppleHaptics`) exposes UIKit feedback generators on `@MainActor`.

| Route | Opener payload | Return | Faber wrapper (`src/haptics.fab`) |
| --- | --- | --- | --- |
| `apple:ios/haptics/selection` | none | `string` | `selection() → string` |
| `apple:ios/haptics/impact` | `style` (`string`: `"light"`, `"medium"`, `"heavy"`, `"soft"`, `"rigid"`) | `string` | `impact(string style) → string` |
| `apple:ios/haptics/notification` | `kind` (`string`: `"success"`, `"warning"`, `"error"`) | `string` | `notification(string kind) → string` |

- **Availability:** Supported on **iOS 18+** (all `UIKit` imports and feedback generator types are guarded with `#if os(iOS)`). On **macOS**, tvOS, watchOS, and visionOS, inputs are still validated first; valid requests synchronously return `"rejected\nunsupported"` with **zero** feedback triggered (no `NSHapticFeedbackManager` or other macOS feedback API is used).
- **Main-actor marshalling:** Calls made from background threads are marshalled synchronously onto `@MainActor` before invoking `UISelectionFeedbackGenerator`, `UIImpactFeedbackGenerator`, or `UINotificationFeedbackGenerator`.
- **Synchronous return payload (`FaberAppleHapticsResult`):**
  - `"accepted"`: The UIKit feedback generator was invoked on `@MainActor`. **Important:** `"accepted"` does **not** guarantee perceptible hardware vibration (for example on Simulator, devices without a Taptic Engine, disabled system haptics, silent/muted states, or Low Power Mode).
  - `"rejected\n<reason>"`:
    - `invalid_style`: empty, whitespace-padded, mixed-case, or unknown style/kind token (validated before platform dispatch; produces zero generator calls on iOS).
    - `unsupported`: valid request on a non-iOS platform (macOS, tvOS, watchOS, visionOS).
    - `host_unavailable`: `src/haptics.fab` wrapper fallback when no host is installed (direct `FaberSermo.open` fails closed with `FaberSermoFault(kind: "unavailable")`).
  - Dynamic dispatch throws `FaberSermoFault(kind: "wrong_type")` when a non-string opener is passed to `apple:ios/haptics/impact` or `apple:ios/haptics/notification`.
- **Limits of Simulator evidence:** iOS Simulator executes the real `UISelectionFeedbackGenerator`, `UIImpactFeedbackGenerator`, and `UINotificationFeedbackGenerator` API paths on `@MainActor`, proving compilation, main-actor marshalling, and absence of runtime crashes. Simulator does **not** have a Taptic Engine and cannot verify physical actuation, relative intensity, or tactile distinction between styles.
- **Physical-device sensory check (required for tactile sign-off):**
  1. Run on a physical iPhone with **Settings → Sounds & Haptics → System Haptics** enabled and Low Power Mode disabled.
  2. Trigger `selection()` — confirm a crisp, subtle tick.
  3. Trigger `impact("light")`, `impact("medium")`, `impact("heavy")`, `impact("soft")`, and `impact("rigid")` in sequence — confirm distinct intensity and sharpness differences (especially `soft` vs `rigid` and `light` vs `heavy`).
  4. Trigger `notification("success")`, `notification("warning")`, and `notification("error")` — confirm the three distinct multi-pulse UIKit patterns.
  5. Repeat with **System Haptics** disabled (or on an iPad without a Taptic Engine) — confirm requests still return `"accepted"` without crashing and document that callers must not treat `"accepted"` as proof of physical vibration.

## iOS Biometrics (`apple:ios/biometrics/*`)

Available on **iOS 18+** via `src/ios_biometrics.fab`, `FaberAppleBiometrics`, `FaberAppleEvents`, and `FaberAppleHost` (both short `apple:ios/biometrics/...` and canonical `@faberlang/apple:ios/biometrics/...` names). On **macOS**, tvOS, watchOS, and visionOS, `availability` returns status `"unsupported"`, `authenticate` returns `"rejected\nunsupported"` with zero callback, and `cancel` returns `false`.

| Route | Opener payload | Return | Faber wrapper (`src/ios_biometrics.fab`) |
| --- | --- | --- | --- |
| `apple:ios/biometrics/availability` | none | `string` (JSON) | `availability() → string` |
| `apple:ios/biometrics/authenticate` | `[id, reason, callback_route]` (`list<string>`) | `string` | `authenticate(string id, string reason, string callback_route) → string` |
| `apple:ios/biometrics/cancel` | `id` (`string`) | `bool` | `cancel(string id) → bool` |

- **Capability, never authentication (`availability`):** Checks `LAContext.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error:)` without calling `evaluatePolicy`, never shows a prompt, and always sets `"authenticated": false`.
- **Consuming app requirement (`NSFaceIDUsageDescription`):** Any iOS app that evaluates Face ID must include `NSFaceIDUsageDescription` in its `Info.plist` explaining why biometric authentication is requested. Without it, Face ID evaluation fails at runtime on iOS.
- **Availability canonical JSON payload** (sorted keys, optional `error_code` omitted when `nil`):

```json
{"authenticated":false,"available":true,"biometry_type":"face_id","reason":"","status":"available"}
```

| Field | Type | Values / Meaning |
| --- | --- | --- |
| `available` | `bool` | `true` only when `status == "available"` and `biometry_type != "none"`. Never indicates the user has authenticated. |
| `status` | `string` | `"available"`, `"not_available"` (no hardware), `"not_enrolled"`, `"passcode_not_set"`, `"lockout"`, `"unavailable"` (other `LAError` or evaluation failure), or `"unsupported"` (non-iOS platforms). |
| `biometry_type` | `string` | `"none"`, `"touch_id"`, `"face_id"`, `"optic_id"`, or `"unknown"`. Read only after `canEvaluatePolicy(_:error:)`. |
| `authenticated` | `bool` | Always `false` for capability queries. |
| `error_code` | `int` (optional) | Platform error code (for example `LAError.Code.rawValue`) when unavailable. |
| `reason` | `string` | Human-readable detail when unavailable or unsupported; `""` when available. |

- **Cancellable authentication (`authenticate`, `cancel`):**
  - **Explicit biometric-only policy:** Every accepted request allocates a fresh request-scoped `LAContext` from `biometricsContextFactory`, checks `canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error:)`, and evaluates `.deviceOwnerAuthenticationWithBiometrics` exclusively. Passcode fallback is **never** silently substituted.
  - **Synchronous return (`FaberAppleBiometricsAuthStartResult`):**
    - `"accepted"`: Request accepted and tracked under trimmed `id`; guarantees **strictly one** terminal `@MainActor` event dispatched to `callback_route` via `FaberAppleEvents.dispatch(..., redactErrorDetails: true)`.
    - `"rejected\n<reason>"`: Synchronously rejected with no context retained and no callback emitted. Defined reasons: `invalid_id`, `invalid_reason`, `invalid_callback_route`, `duplicate_request` (while an active request with the same trimmed `id` is in-flight), `unsupported` (non-iOS default host), and `host_unavailable` (`src/ios_biometrics.fab` no-host fallback).
  - **Terminal callback JSON payload (`FaberAppleBiometricsAuthEvent`, sorted keys, optional `availability_status` and `error_code` omitted when `nil`):**
    ```json
    {"authenticated":true,"biometry_type":"face_id","error":"","id":"auth-1","outcome":"authenticated"}
    ```
    - `outcome`: `"authenticated"` (`authenticated: true` **only** for this outcome), `"mismatch"` (`LAError.authenticationFailed`), `"lockout"` (`LAError.biometryLockout`), `"unavailable"` (not available, not enrolled, passcode not set, non-interactive, or missing hardware), `"user_cancelled"` (`LAError.userCancel`), `"system_cancelled"` (`LAError.systemCancel`), `"app_cancelled"` (`LAError.appCancel` or `cancel(id)`), `"fallback_requested"` (`LAError.userFallback` — **never** treated as authenticated), or `"error"`.
    - `availability_status`: populated when preflight or evaluation reports a capability status (`"not_available"`, `"not_enrolled"`, `"passcode_not_set"`, `"lockout"`, `"unavailable"`).
    - `error`: non-sensitive diagnostic text (`""` when `outcome == "authenticated"`). Callback delivery uses `redactErrorDetails: true`, and no biometric material or prompt reasons are logged.
  - **Cancellation, invalidation, late replies, & retry:** `cancel(id)` invalidates and releases the active context immediately, removes the active request identity so a fresh retry (even reusing `id`) can start immediately with a new `LAContext`, and emits exactly one `"app_cancelled"` terminal event. Late or duplicate `evaluatePolicy` replies after `invalidate()` or completion are dropped silently. Contexts are also invalidated and released on completion and on teardown (`FaberAppleHost.resetPendingBiometricAuthentications()`, `FaberAppleHost.deinit`, or `FaberAppleBiometrics.resetPendingAuthentications()`), which drops queued and late callbacks.
- **Failure behavior & validation:**
  - **No-host fallback:** `availability()` falls back to `{"authenticated":false,"available":false,"biometry_type":"none","reason":"host unavailable","status":"unavailable"}`, `authenticate()` falls back to `"rejected\nhost_unavailable"`, and `cancel()` falls back to `false` when no host is installed. Direct `FaberSermo.open` fails closed with `FaberSermoFault(kind: "unavailable")`.
  - **Malformed openers:** `FaberAppleHost.dispatch` rejects any non-nil opener on `availability` with `wrong_type`, non-list or non-3-element openers on `authenticate` with `wrong_type` / `invalid_argument`, and non-string openers on `cancel` with `wrong_type`.
  - **Swift helpers:** `FaberAppleBiometricsAvailability.parse(_:)`, `FaberAppleBiometricsAuthStartResult.parse(_:)`, and `FaberAppleBiometricsAuthEvent.parse(_:)` reject malformed or contradictory JSON payloads. `FaberAppleHost(biometricsContextFactory:)` accepts an injectable `FaberAppleBiometricsContext` factory for deterministic testing.
- **Opt-in fixture & verification boundary:**
  - See [Tests/BiometricsFixture/README.md](Tests/BiometricsFixture/README.md) for the opt-in unsigned iOS Simulator fixture declaring `NSFaceIDUsageDescription`, interactive **Features → Face ID** match/non-match instructions (since `xcrun simctl` has no enrollment or match toggle), and the separate signed physical-device verification procedure.
  - Automated tests and CI prove the coordinator state machine via deterministic fakes (macOS and iOS Simulator) and live API compilation/guards. Physical **Face ID**, **Touch ID**, and **Optic ID** hardware matching, lockout timing, and cancellation require separate signed-device runs and are documented as unverified until run on hardware.
- **Fresh-context evaluation (enrollment changes):** Every query and authentication request allocates a fresh `LAContext` from `contextFactory` with no capability caching, so enrollment changes are reflected on the next call.
- **Platform guards:** `LocalAuthentication` is imported only inside `#if os(iOS)`, and `UIKit` is not imported. Non-iOS platforms return `"unsupported"` / `"rejected\nunsupported"` cleanly without touching iOS frameworks.

## iOS Web Authentication (`apple:ios/web_auth/start`, `apple:ios/web_auth/cancel`)

`apple:ios/web_auth/start` and `apple:ios/web_auth/cancel` (canonical `@faberlang/apple:ios/web_auth/*`, contract in `src/web_auth.fab`, helper `FaberAppleWebAuth`) adapt `ASWebAuthenticationSession` on iOS 18+ with strict scene-anchor ownership via `FaberApplePresentation`. Token exchange and credential storage remain the responsibility of the app.

- **Availability:** Supported on **iOS 18+** (`AuthenticationServices` and `UIKit` remain behind `#if os(iOS)` guards). On **macOS**, tvOS, watchOS, and visionOS, inputs are still validated and valid requests synchronously return `"rejected\nunsupported"` (for `start`) or `"unsupported"` (for `cancel`) with no callback dispatched.
- **Start arguments (`list<string>` of length 6):** `[id, scene_id, url, callback_destination, prefers_ephemeral, callback_route]`
  - `id`: non-empty (trimmed) request identifier correlated to the terminal callback and explicit cancellation. Duplicate active IDs are rejected with `duplicate_request` until the prior request reaches a terminal state.
  - `scene_id`: non-empty (trimmed) identifier resolved through `FaberApplePresentation`. Never falls back to another connected window if missing, stale, inactive, backgrounded, hidden, busy, or disconnected.
  - `url`: non-empty `https://` URL with a non-empty host. Non-HTTPS schemes and malformed URLs are rejected as `invalid_url` without echoing the URL.
  - `callback_destination`: accepted return destination — either a bare custom scheme (e.g. `"myapp"`), a custom URL destination (e.g. `"myapp://oauth/callback"`), or an `https://` universal-link destination with host and path (e.g. `"https://auth.example.com/callback"`). Rejects `http://`, forbidden schemes (`file`, `javascript`, `data`, `about`, `blob`, `ws`, `wss`), bare `http`/`https`, credentials, query strings, fragments, whitespace, and control characters as `invalid_callback_destination`.
  - `prefers_ephemeral`: `"true"`/`"1"`/`"yes"` or `"false"`/`"0"`/`"no"`/`""` (mapped to `prefersEphemeralWebBrowserSession`). Any other value returns `invalid_ephemeral_flag`.
  - `callback_route`: non-empty (trimmed) Faber `answer` route invoked strictly once on `@MainActor` via `FaberAppleEvents.dispatch(..., logCategory: "web_auth", redactErrorDetails: true)`, so a throwing callback's error text (which may embed the completed `callback_url` with its `code`/`state`) is omitted from OS logs.
  - Wrong list length throws `FaberSermoFault(kind: "invalid_argument")`; non-list openers throw `FaberSermoFault(kind: "wrong_type")`.
- **Start synchronous return (`FaberAppleWebAuthResult`):**
  - `"accepted"`: Session started and retained alongside its weak-window `ASWebAuthenticationPresentationContextProviding` adapter until completion, cancellation, disconnect, or `cancelAll()`. Exactly **one** terminal event is delivered to `callback_route` on `@MainActor`.
  - `"rejected\n<reason>"`: Request rejected synchronously with **no** callback dispatched and no session/window retained:
    - Input validation: `invalid_id`, `invalid_scene_id`, `invalid_callback_route`, `invalid_url`, `invalid_callback_destination`, `invalid_ephemeral_flag`
    - Platform / host: `unsupported` (non-iOS), `host_unavailable` (`src/web_auth.fab` fallback when no host is installed)
    - Scene / session state: `duplicate_request`, `start_refused`, `missing_anchor`, `stale_anchor`, `scene_disconnected`, `scene_mismatch`, `scene_inactive`, `scene_in_background`, `window_hidden`, `missing_presenter`, `presenter_detached`, `busy_existing_presentation`, `busy_transition_in_progress`
- **Cancel route (`apple:ios/web_auth/cancel`):** Accepts `id` (`string`, throwing `wrong_type` for non-strings) and returns `"cancelled"` (cancelling the active session, releasing ownership, and dispatching a single terminal `"cancelled"` event with `reason: "app_cancelled"`), `"not_found"`, `"invalid_id"`, `"unsupported"` (non-iOS), or `"host_unavailable"` (no-host fallback in `src/web_auth.fab`).
- **Terminal callback JSON payload (`FaberAppleWebAuthEvent`):**
  ```json
  {"callback_url":"faber-auth://callback?code=abc&state=xyz","error":"","id":"auth-1","outcome":"completed","reason":"","scene_id":"scene-main"}
  ```
  - `outcome`: one of four distinct terminal values:
    - `"completed"`: `callback_url` matched `callback_destination` (scheme, and host/path when specified); `reason` and `error` are `""`.
    - `"cancelled"`: `callback_url` is `""`; `reason` is `"user_cancelled"` or `"app_cancelled"`.
    - `"unavailable"`: `callback_url` is `""`; `reason` is `"scene_disconnected"`, `"presentation_context_not_provided"`, or `"presentation_context_invalid"`.
    - `"error"`: `callback_url` is `""`; `reason` is `"unexpected_callback_url"`, `"missing_callback_url"`, or `"session_error"`. `error` contains only sanitized codes (`session_error:<domain>:<code>`, never raw URLs, query parameters, fragments, or `localizedDescription`).
  - Late completions after app cancel, duplicate completions, completions from a prior request after restarting with the same `id`, and events after `FaberAppleWebAuth.cancelAll()` are dropped so each accepted operation produces strictly one terminal reply.
- **Focused device fixture & opt-in hardware testing:** See [Tests/WebAuthDeviceFixture/README.md](Tests/WebAuthDeviceFixture/README.md) for the standalone iOS 18 probe app, controlled-redirect test runbook, opt-in signed-device commands, and separate evidence template distinguishing fake/unit tests, Simulator verification, and signed physical hardware runs.

## Adding to Xcode or SwiftPM

Add this repository as a Swift Package dependency:

```swift
dependencies: [
    .package(url: "https://github.com/faberlang/apple.git", branch: "main"),
]
```

Link both products to your app target:

```swift
.target(
    name: "MyApp",
    dependencies: [
        .product(name: "FaberRuntime", package: "apple"),
        .product(name: "FaberApple", package: "apple"),
    ]
)
```

In Xcode, add `https://github.com/faberlang/apple.git` via **File → Add Package Dependencies…** and select `FaberRuntime` and `FaberApple`.

## Building a macOS or iOS App with Faber

1. **Declare Apple routes in your Faber package (`faber.toml` + `src/apple.fab`):**

   ```toml
   [routes]
   apple = "@faberlang/apple"
   ```

   Declare only the `answer 'apple:...' (...) external → ...` routes your app uses (see `src/*.fab` and `examples/hello-apple/src/apple.fab`).

2. **Emit your Faber package as a Swift library:**

   ```bash
   faber emit --package -t swift --library ./my-app -o ./host/Sources/MyApp/GeneratedFaber.swift
   ```

   `--library` emits `public` declarations, `public func faberInstallRoutes()`, `public protocol FaberHost`, and `public func installFaberHost(_:)` with no top-level executable entry point so the generated file drops directly into a SwiftUI `@main` app target.

3. **Wire `FaberAppleHost` in your SwiftUI `@main` App:**

   ```swift
   import SwiftUI
   import FaberApple
   import FaberRuntime

   // Every `apple_*` route is already implemented by `FaberAppleHost`.
   extension FaberAppleHost: FaberHost {}

   @main
   struct MyApp: App {
       init() {
           faberInstallRoutes()
           installFaberHost(FaberAppleHost(logSubsystem: "com.example.myapp"))
       }

       var body: some Scene {
           WindowGroup {
               ContentView()
           }
       }
   }
   ```

   If your app also defines custom routes (for example `answer 'myapp:notify' (string msg) external → void`), subclass `FaberAppleHost` and implement only your app-specific methods:

   ```swift
   final class MyAppHost: FaberAppleHost, FaberHost, @unchecked Sendable {
       func myapp_notify(_ msg: String) throws {
           // Custom host logic
       }
   }
   ```

## Starting an iOS app

Use Xcode with an iOS 18+ Simulator, XcodeGen and Python 3.11+. On Apple Silicon, the bootstrap command verifies the pinned Faber 1.45.0 compiler and its bundled Swift emitter. Choose one dependency form below. For a repeatable build, pin a revision containing the shell APIs.

```bash
./scripta/bootstrap-toolchain --verify-example
export FABER="$PWD/.faber-tools/bin/aarch64-apple-darwin/faber"
SIM_ID="$(./scripta/select-ios-simulator)"

# Remote SwiftPM dependency from a published checkout of main
./scripta/scaffold-ios-app \
  --out "/tmp/My App" \
  --name "My App" \
  --route-namespace @example/my-app \
  --bundle-id com.example.my-app \
  --apple-url https://github.com/faberlang/apple.git \
  --apple-revision "$(git rev-parse HEAD)"

# Or a relative local checkout path (resolved relative to host/; absolute paths are rejected)
./scripta/scaffold-ios-app \
  --out ../my-app \
  --name "My App" \
  --route-namespace @example/my-app \
  --bundle-id com.example.my-app \
  --apple-path ../../apple
```

Generated projects contain a single `host/project.yml` resolving both `FaberRuntime` and `FaberApple` by dependency, with no checked-in generated Swift, no absolute checkout paths, and no signing defaults. The generator refuses to overwrite non-empty directories, files, or symlinks and produces deterministic output across destinations (including paths with spaces).

From the generated project, run the fast loop and rehearse the Release archive. Use `cd ../my-app` for the local dependency example.

```bash
cd "/tmp/My App"
"$FABER" test --forbid-only .
./scripta/run "$SIM_ID"
./scripta/archive --output ./build/Rehearsal.xcarchive --version 1.0.0 --build 1
```

### Where to implement a feature

1. Put state transitions and their tests in `src/main.fab`. Add host contracts to `src/apple.fab` as needed. Keep route names and payloads aligned with this library's `src/`.
2. Expose one projection and one intent per interaction in the generated `Store.swift` file. `FaberAppleBootstrap` installs the generated routes and host once. `FaberAppleSession` owns observer registration, subscription retry and teardown. Use distinct subscription names for independent sessions.
3. Replace the sample `ContentView` in the generated `App.swift` file with native SwiftUI views. Keep the app-level phase observer and `.faberAppleScene()` on the root. The modifier forwards URLs and user activities and registers the attached window for presentation. Read `@Environment(\.faberAppleSceneID)` in a child view and wait for a non-nil ID before requesting a share sheet or web authentication.
4. Edit `host/project.yml` for capabilities and usage descriptions. The build regenerates the Xcode project and Swift bindings. Run the Simulator loop again after each change.

### Release handoff

The default archive is unsigned. The generated README covers icon setup, signing with existing profiles via `--team`, and the app-specific review checklist. The archive command never provisions devices or uploads a build. See [device deployment](docs/ios-device-deployment.md) for physical-device verification.

The Swift package includes [its own privacy manifest](Sources/FaberApple/PrivacyInfo.xcprivacy) for the defaults wrapper and elapsed-time checks used to deduplicate inbound URLs. Review [Apple's required reasons](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype) separately for code and SDKs you add.

**Optional runtime Metal shaders:** The generated `host/project.yml` excludes `*.metal`, `**/*.metal`, `Shaders`, and `Shaders/**` from default compilation so builds require no Metal compiler toolchain. To bundle runtime-compiled `.metal` sources later, attach a non-`Resources` folder reference (such as `Shaders/` or `AppAssets/`) with `type: folder` and `buildPhase: resources`—never name a top-level iOS `.app` folder reference `Resources/`.

## Supported Platforms

| Platform | Minimum OS |
| --- | --- |
| macOS | 15.0 |
| iOS | 18.0 |
| tvOS | 18.0 |
| watchOS | 11.0 |
| visionOS | 2.0 |

## Verification

Verification is split into three tiers depending on how fast you want feedback versus how much of the Apple stack you want to exercise:

| Tier | Command | What it proves | Prerequisites |
| --- | --- | --- | --- |
| **1. Fast Faber loop** | `faber check --package examples/hello-ios && faber test examples/hello-ios` | Type-checks Faber route contracts/modules and runs co-located Faber unit tests in seconds. | `faber` CLI only (no Xcode or Simulator required) |
| **2. Local strict checks** | `./scripta/bootstrap-toolchain --exec -- ./scripta/check --strict` | Runs macOS SwiftPM tests, Swift 6 strict-concurrency SDK builds (`macosx`, `iphoneos`, `iphonesimulator`), Faber contract/package checks, `hello-ios` Faber tests (`--forbid-only`), fresh Swift library emission for both examples, `./scripta/host-probe`, and `./scripta/hello-ios-probe` with zero skips allowed. | macOS with Xcode SDKs and `python3` (uses isolated pinned toolchain from `scripta/toolchain.lock.json`) |
| **3. Full Simulator round trip** | `FaberApple-Package` tests, unsigned `iphoneos` build, and `./scripta/smoke-hello-ios-simulator` | Everything in CI: selects an available iOS 18+ Simulator UDID, runs `FaberApple-Package` tests on Simulator, builds the unsigned generic `iphoneos` app bundle, builds/installs the unsigned Simulator app, and runs all unattended `hello-ios` smoke phases (live heartbeat & background/resume timer ownership, add/save/relaunch persistence, and byte-for-byte corrupt-file preservation). | Xcode (`xcodebuild`), `xcrun simctl`, `xcodegen`, `python3`, and an installed iOS 18+ Simulator runtime |

### 1. Fast Faber Loop

Use this loop while iterating on Faber contracts or app logic:

```bash
# Type-check all route contracts and example packages
for f in src/*.fab; do faber check "$f"; done
faber check --package examples/hello-apple
faber check --package examples/hello-ios

# Run co-located Faber tests
faber test --forbid-only examples/hello-ios
```

### 2. Local Strict Checks (No Skips)

```bash
# Local convenience mode (skips unavailable SDKs or faber CLI)
./scripta/check

# Strict mode with the isolated pinned toolchain (no skips allowed)
./scripta/bootstrap-toolchain --exec -- ./scripta/check --strict

# Strict mode with an explicit faber binary override
FABER=/path/to/faber ./scripta/check --strict
```

Both modes reject unknown flags, run inside temporary build paths (leaving the checkout clean), and support the `FABER` environment override:

- **macOS SwiftPM tests** (`swift test` using a temporary `--scratch-path`)
- **Swift 6 strict-concurrency SDK compiles** for macOS (`macosx`), iOS (`iphoneos`), and iOS Simulator (`iphonesimulator`)
- **Faber checks & emitter execution** (required in `--strict`; skipped in convenience mode only when `faber` is absent from `PATH`): verifies `faber targets` and the selected Swift emitter plugin's `capabilities` (when external), runs `faber check` on every `src/*.fab` contract and `faber check --package` on `examples/hello-apple` and `examples/hello-ios`, executes `faber test --forbid-only examples/hello-ios` (requiring a nonzero passing inventory with zero failed, blocked, or skipped tests), emits fresh Swift 6 libraries for both examples into temporary directories with declaration/freshness checks and Swift 6 typechecking against `FaberRuntime`, and runs `./scripta/host-probe` and `./scripta/hello-ios-probe`.

To run the generated host probe directly (or verify negative controls for absent/misrouted bindings):

```bash
./scripta/host-probe
./scripta/host-probe --fault absent --case apple:fs/read_text
./scripta/host-probe --fault misrouted --case apple:fs/read_text
```

See [Tests/HostProbeFixture/README.md](Tests/HostProbeFixture/README.md) for how to add a route case.

To run the opt-in JSON read benchmark (comparing baseline `FaberAppleJSON` single reads, a benchmark-only `Data`-keyed LRU cache reference prototype, and the shipped `FaberAppleJSON.batch` / `@faberlang/apple:json/batch` implementation; not part of `./scripta/check`):

```bash
./scripta/bench-json --iterations 100 --warmup 15
```

See [docs/json-read-benchmark.md](docs/json-read-benchmark.md) for methodology, byte-parity checks, before/after measured results, and design rationale.

### 3. Full iOS Simulator Round Trip (and CI)

Running the full Simulator suite requires Xcode (`xcodebuild`), `xcrun simctl`, `xcodegen`, `python3`, and an installed iOS 18+ Simulator runtime with an available iPhone simulator device. No signing identities, provisioning profiles, or physical devices are required. For explicit opt-in physical-device deployment and capabilities requiring hardware verification, see [docs/ios-device-deployment.md](docs/ios-device-deployment.md).

```bash
# Run unit tests for the simulator selector and smoke orchestration (no simulator required)
python3 -m unittest discover -s scripta/tests -v

# Select an available iOS 18+ Simulator deterministically by UDID (fails if absent)
SIM_ID="$(./scripta/select-ios-simulator)"

# Run SwiftPM package tests on the selected Simulator
xcodebuild test \
  -scheme FaberApple-Package \
  -destination "platform=iOS Simulator,id=$SIM_ID"

# Build the unsigned generic iPhoneOS reference app
./scripta/bootstrap-toolchain --exec -- ./scripta/build-hello-ios --target device

# Run the unattended hello-ios Simulator smoke round trip (builds, installs, and verifies all phases)
./scripta/bootstrap-toolchain --exec -- ./scripta/smoke-hello-ios-simulator \
  --udid "$SIM_ID" \
  --artifacts-dir /tmp/hello-ios-smoke

# Verify a second generated iOS app completely outside the checkout
# (isolated candidate snapshot clone of HEAD; tests, emit, XcodeGen, build, launch, Faber-only edit + rerun)
./scripta/bootstrap-toolchain --exec -- ./scripta/verify-external-ios-app \
  --udid "$SIM_ID" \
  --artifacts-dir /tmp/external-ios-app

# Or verify against the public remote SwiftPM dependency (consumer invocation)
./scripta/bootstrap-toolchain --exec -- ./scripta/verify-external-ios-app \
  --udid "$SIM_ID" \
  --apple-url https://github.com/faberlang/apple.git \
  --apple-branch main \
  --artifacts-dir /tmp/external-ios-app-remote
```

See [examples/hello-ios/README.md](examples/hello-ios/README.md) for details on each smoke phase, negative controls, and artifact paths.

**Apple CI (`.github/workflows/ci.yml`):** On every push and pull request to `main`, the `macos-15` runner provisions the pinned toolchain (cached by `scripta/toolchain.lock.json`) and `xcodegen`, prints runner/Xcode/Swift/Python/runtime versions, runs `scripta/tests`, runs `./scripta/check --strict`, selects an iOS 18+ Simulator via `./scripta/select-ios-simulator`, runs `FaberApple-Package` tests with `-resultBundlePath`, builds the unsigned generic iPhoneOS `hello-ios` app, runs the full `hello-ios` Simulator smoke round trip, and runs `./scripta/verify-external-ios-app` against an isolated candidate snapshot clone outside the checkout (including a Faber-only edit and rebuild with zero manual project changes). On any failure, CI captures diagnostic logs, the `.xcresult` bundle, Simulator runtime/device listings, generated specs/reports, and screenshots as a workflow artifact (`retention-days: 5`).

### Pinned Toolchain Bootstrap

`scripta/toolchain.lock.json` pins the [Faber 1.45.0 release](https://github.com/faberlang/releases/releases/tag/faber-v1.45.0), its archive and binary digests, and HIR schema 173. Bootstrap verifies both SHA-256 digests, isolates the compiler from your local `~/.faber` and rolling channels, and checks that Swift package emission resolves to `in-process://faber-emit-swift`.

```bash
# Bootstrap the pinned toolchain and verify examples/hello-apple end-to-end
./scripta/bootstrap-toolchain --verify-example

# Emit Generated.swift to an explicit path and print a JSON report
./scripta/bootstrap-toolchain --verify-example --emit-out /tmp/Generated.swift --format json

# Run an arbitrary command with the isolated pinned toolchain
./scripta/bootstrap-toolchain --exec -- faber check --package examples/hello-apple
```

- **Cache & isolation:** Downloads, extracted binaries (keyed by version and digest prefix), and the isolated `HOME` (including `faber`'s runtime cache) live under `--tools-dir` (default: `$FABER_TOOLS_DIR` or `.faber-tools/`, gitignored). Pre-installed plugins in `~/.faber/emitters` and rolling channels are never read or modified. Repeat runs reuse the warm cache while still verifying binary digests and plugin discovery. Pass `--offline` to forbid network downloads, or `--archive-dir <dir>` to extract from pre-downloaded release tarballs (still strictly digest-verified).
- **Refreshing pins:** Inspect the candidate release assets and `.identity.json` receipts in `faberlang/releases`:
  ```bash
  gh release view faber-v<ver> -R faberlang/releases --json assets
  curl -fsSL https://github.com/faberlang/releases/releases/download/faber-v<ver>/faber-v<ver>-aarch64-apple-darwin.identity.json
  ```
  Update `version`, `tag`, `commit`, `asset`, `url`, `sha256`, `binarySha256`, `identityAsset`, `identitySha256`, and `schema.hir` (from `faber targets --json`) in `scripta/toolchain.lock.json`, then verify from a fresh `--tools-dir` with `./scripta/bootstrap-toolchain --tools-dir <fresh-dir> --verify-example`.

## License

Dual-licensed under MIT ([LICENSE-MIT](LICENSE-MIT)) and Apache-2.0 ([LICENSE-APACHE](LICENSE-APACHE)).
