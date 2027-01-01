# hello-ios

A Faber note-store and lifecycle package (`src/models.fab`, `src/store.fab`, `src/lifecycle.fab`, `src/apple.fab`, `src/main.fab`) paired with a thin Swift 6 XcodeGen iOS app shell (`host/project.yml`, `host/HelloIOSStore.swift`, `host/HelloIOSApp.swift`).

## Record Format

- **Valid empty document:** `""` (0 bytes).
- **Non-empty document:** header line `v1`, followed by `\n`-separated rows (at most one trailing `\n` is accepted on decode).
- **Row shape:** `<id>\t<escaped_title>\t<escaped_body>` where `<id>` is a canonical non-negative ASCII integer (unique within the document) and field escapes are strictly `\\`, `\n`, `\r`, and `\t`.
- **Whole-document validation:** any malformed row, unknown escape, stray control character, blank line, bad header, or duplicate ID rejects the entire document and enters the protected `error` load state.

## Load & Write Rules

- **`"missing"` (confirmed absence):** seeds the default note in the `seeded` state and requests an initial write.
- **`"ok"` with valid empty or non-empty text:** enters `loaded` without seeding and never requests a write.
- **`"error"`, unknown status, or malformed payload:** enters the protected `error` state; edits, write acknowledgements, and background flush events cannot replace the source.
- **Dirty tracking & retries:** real edits bump `revision` and mark the store dirty; no-op edits stay clean. Successful writes clear `dirty` only when acknowledging the latest revision; failed writes preserve `dirty` and retry with the same payload.

## Scene Phase, Timer Ownership & Stale Ticks

- **Real initial phase:** `start_app` and `transition_phase` accept `"active"`, `"inactive"`, or `"background"` (unknown tokens stay unset with no actions). Only `"active"` starts the heartbeat timer; no synthetic active phase or premature tick is emitted.
- **Generation-tagged timers:** each activation allocates a unique `heartbeat-<generation>` timer name matching the payload carried by `FaberAppleTimerRegistry`. Transitions derive `start_timer`, `stop_timer`, and `flush_save` actions while keeping `timer_running` consistent, and duplicate phase events emit no duplicate actions.
- **Stale tick rejection & purity:** `receive_tick` accepts a tick only while `active` with `timer_running == true` and an exact match on `active_timer_name`. Wrong-name, paused, and late ticks from earlier activations are rejected, and accepted ticks never dirty the note store.
- **Background flush:** transitioning into `background` (including after `inactive`) delegates `flush_save` to `background_save_intent` so clean, unloaded, and protected error stores never emit writes.

## Apple Host Boundary

- **Route aliases (`faber.toml`):** `apple = "@faberlang/apple"` and `app = "@faberlang/hello-ios"`.
- **Minimal matching contracts (`src/apple.fab`):** `apple:fs/app_support_dir`, `apple:fs/read_text_checked`, `apple:fs/write_text`, `apple:app/start_timer`, `apple:app/stop_timer`, `apple:app/notify_ui`, `apple:app/subscribe_lifecycle`, `apple:app/unsubscribe_lifecycle`, `apple:defaults/get_string`, and `apple:defaults/set_string`. `FaberAppleHost` conforms directly to the generated `FaberHost` protocol.
- **App-owned storage:** resolves `<app_support_dir>/org.faberlang.hello-ios/notes.v1`; empty or failed base directory calls enter the protected `error` state without reading or writing.
- **Registered lifecycle & tick answers:** `answer 'app:lifecycle'` (`@faberlang/hello-ios:lifecycle`) subscribes under `hello-ios.lifecycle` via `apple:app/subscribe_lifecycle`, executes `lifecycle.apply_phase` and timer start/stop transitions in Faber, persists lifecycle state/errors, and notifies Swift via `apple:app/notify_ui("phase")`. `answer 'app:tick'` (`@faberlang/hello-ios:tick`) runs `lifecycle.apply_tick` in Faber, rejects stale/paused/wrong-name callbacks with zero UI invalidations, persists accepted ticks, and notifies Swift via `apple:app/notify_ui("tick")`.
- **Swift-facing session operations:** `open_session`, `sync_session_lifecycle`, `subscribe_app_lifecycle`, `unsubscribe_app_lifecycle`, `load_session`, `bootstrap_app`, `reload_session`, `session_phase`, `session_add_note`, `session_edit_note`, `session_delete_note`, `session_save`, and `session_snapshot`.

## SwiftUI Host Shell & Accessibility Identifiers

- **One-time process bootstrap (`host/HelloIOSStore.swift`):** `HelloIOSProcessBootstrap.shared` installs `faberInstallRoutes()` and `installHelloIOSHost(FaberAppleHost(logSubsystem: APP_STORAGE_DIR))` strictly once per process before callbacks. Production code never calls `FaberSermo.reset()` or `removeAllUIInvalidationObservers()`.
- **Shared `@MainActor @Observable` store (`HelloIOSStore.shared`):** projects `session_snapshot(session:)` directly with no Swift-side storage or timer decisions. Registers a single UI invalidation token via `FaberAppleEvents.addUIInvalidationObserver` and a single shared lifecycle subscription (`hello-ios.lifecycle`) via `subscribe_app_lifecycle()`, removing only its own token and subscription on explicit `teardown()` (or deallocation). When `handleInvalidation(topic: "phase")` runs, it calls `sync_session_lifecycle(session:)` to update lifecycle state and perform background flush under the existing store rules.
- **Single app-level `scenePhase` observer (`host/HelloIOSApp.swift`):** attaches `.onChange(of: scenePhase, initial: true)` once on `WindowGroup`, forwarding real initial and updated phases to `store.handleScenePhase(_:)`, which forwards them to `FaberAppleApp.reportLifecyclePhase(_:)`.

| Control / Label | Accessibility Identifier |
| --- | --- |
| Current scene phase | `lifecycle.phase` |
| Live heartbeat tick count | `lifecycle.tickCount` |
| Timer status & active timer name | `lifecycle.timerStatus` |
| Load state | `store.loadState` |
| Save acknowledgement / dirty summary | `store.saveStatus` |
| Current / saved revision / dirty / count | `store.revision`, `store.lastSavedRevision`, `store.dirtyState`, `store.noteCount` |
| Storage path | `store.storagePath` |
| Protected-load / save / host errors | `error.protectedLoad`, `error.save`, `error.host` |
| Save / Add Note / Reload buttons | `action.save`, `action.addNote`, `action.reload` |
| Empty state | `notes.empty` |
| Per-note row, title, body, delete | `notes.row.<id>`, `notes.title.<id>`, `notes.body.<id>`, `notes.delete.<id>` |

## Fast Loop

```bash
# Type-check and run co-located tests (primary fast loop)
faber check examples/hello-ios/src/main.fab && faber test examples/hello-ios

# Emit a Swift 6 library file outside Git (keep generated output untracked)
faber emit --package -t swift --library examples/hello-ios -o /tmp/GeneratedHelloIOS.swift

# Run the generated Swift 6 host, callback, timer, and byte-preservation test
./scripta/hello-ios-probe
```

## XcodeGen & Unsigned iOS Build

`examples/hello-ios/host/project.yml` is the **only** project spec (generated `.xcodeproj`, generated Swift, products, and derived data are ignored by `.gitignore`).

### Exact Commands

```bash
# Build both generic iOS Simulator and generic unsigned iPhoneOS (Debug)
./scripta/build-hello-ios

# Use the pinned isolated toolchain pair
./scripta/bootstrap-toolchain --exec -- ./scripta/build-hello-ios

# Override faber binary explicitly
FABER=/path/to/faber ./scripta/build-hello-ios

# Build a single target or explicit Simulator destination
./scripta/build-hello-ios --target simulator
./scripta/build-hello-ios --target device
./scripta/build-hello-ios --target simulator --destination "platform=iOS Simulator,id=<UDID>"

# Optional configuration and DerivedData override
./scripta/build-hello-ios --configuration Release --derived-data /tmp/hello-ios-dd

# Optional bundle ID override (isolates app data from org.faberlang.hello-ios)
./scripta/build-hello-ios --target simulator --bundle-id org.faberlang.hello-ios.verify
```

## iOS 18+ Simulator Selection & Launch

`./scripta/select-ios-simulator` consumes `xcrun simctl list devices available -j`, parses CoreSimulator iOS runtime versions numerically (e.g. `18.10` > `18.2`), skips non-iOS and unavailable devices, resolves duplicate names deterministically by UDID, and validates explicit `--udid` overrides without falling back to an arbitrary booted device.

`./scripta/run-hello-ios-simulator` uses that single selected UDID for boot readiness (`simctl boot` + bounded `simctl bootstatus -b`), build destination (`platform=iOS Simulator,id=<UDID>`), install, launch, and diagnostics. It never erases devices and propagates build, boot, install, and launch errors with non-zero exit codes.

### One CLI Invocation

```bash
./scripta/bootstrap-toolchain --exec -- ./scripta/run-hello-ios-simulator --isolated
```

Common options:

- `--udid <UDID>`: target and validate an explicit available iOS 18+ simulator (fails clearly if missing, unavailable, non-iOS, or below `--min-ios`).
- `--isolated` / `--bundle-id <id>`: install under `org.faberlang.hello-ios.verify` (or a custom reverse-DNS bundle ID) so test data lives in a separate sandboxed container from any existing `org.faberlang.hello-ios` install.
- `--relaunch`: skip build and install, terminate if running, relaunch on the same selected simulator UDID, and verify the data container path is retained across launches.
- `--min-ios <ver>` / `--device-family <iphone|ipad|any>`: override automatic selection constraints (defaults: `18.0`, `iphone`).
- `--boot-timeout <sec>` / `--cmd-timeout <sec>` / `--build-timeout <sec>` / `--simctl-timeout <sec>`: bound waits (defaults: `120`, `60`, `600`, `30`).
- `--format <text|json>`: output UDID, device, runtime, bundle ID, app path, data container, container retention (on `--relaunch`), and launched PID.

```bash
# Relaunch an existing isolated install while verifying container retention
./scripta/run-hello-ios-simulator --isolated --relaunch

# Fixture tests for the selector, launch orchestration, and smoke assertions (no simulator required)
python3 -m unittest discover -s scripta/tests -v
```

## Unattended Simulator Smoke Verification

`./scripta/smoke-hello-ios-simulator` runs an unattended end-to-end verification pass against a single selected iOS 18+ simulator UDID under an isolated test bundle ID (default: `org.faberlang.hello-ios.smoke`). Pass/fail decisions are driven solely by bounded polling of actual generated-state snapshots (`HelloIOSSmokeBridge`, compiled strictly under `#if DEBUG && targetEnvironment(simulator)` and completely inert unless `HELLO_IOS_SMOKE_SUBDIR` and `HELLO_IOS_SMOKE_RUN_ID` are set) and exact on-disk byte comparisons — never screenshots or fixed sleeps.

```bash
# Full build + install + smoke verification
./scripta/bootstrap-toolchain --exec -- ./scripta/smoke-hello-ios-simulator

# Reuse an explicit simulator UDID and save per-phase artifacts to a chosen directory
./scripta/smoke-hello-ios-simulator --udid <UDID> --artifacts-dir /tmp/hello-ios-smoke-out

# Negative control (simulates a frozen heartbeat in Debug Simulator smoke mode)
./scripta/smoke-hello-ios-simulator --skip-build --fault frozen-tick --tick-timeout 5 --artifacts-dir /tmp/hello-ios-smoke-neg
```

Verified phases:

1. `01-live-heartbeat`: launches fresh isolated app, waits for `tickCount >= 1` and then a subsequent advance, asserts single live `heartbeat-1` ownership, and confirms ticks never dirty the store.
2. `02-background-resume`: backgrounds the app (`com.apple.Preferences`), asserts timer stops cleanly and seed flush completes, resumes the same PID, asserts the next timer generation owns the sole active timer, and waits for live ticks and UI invalidations to advance again.
3. `03-add-and-save-note`: runs the normal `HelloIOSStore.addNote` and `save` paths with a run-unique title/body token, awaits acknowledgement (`dirty == false`, `lastSavedRevision == revision`, `loadState == "loaded"`), and verifies the persisted `notes.v1` bytes on disk.
4. `04-relaunch-persistence`: terminates via `simctl`, confirms the data container is retained with no reinstall or reseeding, relaunches a new PID, and asserts `loadState == "loaded"` with the exact run-unique note.
5. `05-corrupt-utf8-preservation`: with the app stopped, injects raw `ff fe fd`, asserts protected error load, backgrounds and awaits processing, terminates and compares exact bytes, relaunches, asserts protected error load again, terminates, and compares exact bytes again.
6. `06-corrupt-mixed-preservation`: repeats the same exact-byte preservation cycle with a valid row followed by a malformed row (`v1\n1\tGood\tValid row\nmalformed-without-tabs\n`).

Each phase writes `state.json`, `events.jsonl`, `notes.v1.bin` (when present), and a best-effort diagnostic `screenshot.png` into `<artifacts-dir>/phases/<phase>/`; corrupt-file phases and any failure/timeout also capture `logs.txt` and `summary.json`.

### Scheme & Artifact Paths

| Item | Value |
| --- | --- |
| Project spec | `examples/hello-ios/host/project.yml` |
| Generated Xcode project | `examples/hello-ios/host/HelloIOS.xcodeproj` |
| Generated Faber Swift library | `examples/hello-ios/host/GeneratedFaber.swift` |
| Scheme | `HelloIOS` |
| Bundle identifier | `org.faberlang.hello-ios` |
| Deployment target / Swift mode | iOS `18.0`, `SWIFT_VERSION = 6.0` |
| Default DerivedData | `examples/hello-ios/DerivedData` |
| Simulator app bundle | `<derived-data>/Build/Products/<Configuration>-iphonesimulator/HelloIOS.app` |
| Unsigned device app bundle | `<derived-data>/Build/Products/<Configuration>-iphoneos/HelloIOS.app` |

### Build Behavior & Gotchas

- **Emit before discovery:** `./scripta/build-hello-ios` removes any prior `host/GeneratedFaber.swift`, runs `faber check --package examples/hello-ios`, emits into a temporary staging file, validates freshness and required declarations, atomically installs `host/GeneratedFaber.swift`, and only then runs `xcodegen generate`. An emission error always fails the build without reusing stale output.
- **Unsigned builds:** `xcodebuild` is invoked with `CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""`, so no GUI, Apple team, provisioning profile, or physical device is needed.
- **Optional runtime `.metal` shaders:** `host/project.yml` excludes `**/*.metal` and `Shaders/**` from default source discovery so Xcode does not invoke `CompileMetalFile`. If you add runtime-compiled Metal shaders later, attach them as a folder reference (`type: folder`, `buildPhase: resources`) under a name such as `Shaders/` or `AppAssets/`—never name a bundle folder reference `Resources/` at the `.app` root on iOS.

Generated Swift files such as `host/Generated*.swift`, generated `host/*.xcodeproj/`, `host/build/`, and `DerivedData/` are ignored by `.gitignore`.
