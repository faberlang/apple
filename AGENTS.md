# `faberlang/apple` — Agent Guide

Swift 6 runtime (`FaberRuntime`), Apple platform host library (`FaberApple`), and `@faberlang/apple` Faber route contracts (`src/*.fab`) targeting **macOS 15+**, **iOS 18+**, **tvOS 18+**, **watchOS 11+**, and **visionOS 2+**. See [README.md](README.md) for route contracts and callbacks, [docs/ios-device-deployment.md](docs/ios-device-deployment.md) for signed device deployment, and [docs/json-read-benchmark.md](docs/json-read-benchmark.md) for `apple:json/batch` benchmarks.

## Repository Layout

| Path | Role |
| --- | --- |
| `Package.swift` | SwiftPM manifest exporting `FaberRuntime` and `FaberApple` libraries + unit test targets |
| `faber.toml` | Faber library manifest (`provider = "apple"`, `routes.apple = "@faberlang/apple"`, `src/`) |
| `Sources/FaberRuntime/` | Runtime required by emitted Swift (`Sermo`, `Clock`, `Console`, `Magnus`, `Matrix`, `Tensor`, `Regex`, `LaneLaunch`) |
| `Sources/FaberApple/` | `FaberAppleHost` and Swift 6 platform adapters (`FaberAppleApp`, `FaberAppleURL`, `FaberAppleKeychain`, `FaberAppleNet`, `FaberAppleWebSocket`, `FaberAppleBiometrics`, `FaberAppleWebAuth`, etc.) |
| `src/*.fab` | 21 route contracts: core (`os`, `fs`, `defaults`, `keychain`, `clipboard`, `url`, `json`, `http`, `ws`, `net`, `app`, `notify`), macOS (`menubar`, `window`, `hotkey`, `windows`, `process`), iOS (`share`, `haptics`, `ios_biometrics`, `web_auth`) |
| `Tests/` | SwiftPM tests (`FaberRuntimeTests/`, `FaberAppleTests/`), generated-binding CLI probe (`HostProbeFixture/`), and device/URL fixtures (`URLSchemeFixture/`, `BiometricsFixture/`, `WebAuthDeviceFixture/`) |
| `examples/` | Multi-module SwiftUI/Faber sample apps: `hello-apple/` (macOS + iOS) and `hello-ios/` (lifecycle, persistence, smoke tests) |
| `scripta/` | Pinned toolchain bootstrap (`bootstrap-toolchain`, `toolchain.lock.json`), verification (`check`, `host-probe`, `hello-ios-probe`), Simulator/app scripts, `scaffold-ios-app`, `bench-json`, and `tests/` |
| `docs/` | Deep-dive guides: `ios-device-deployment.md` and `json-read-benchmark.md` |

## Architecture & Safety Invariants

- **Bidirectional callbacks (Host → Faber):** Asynchronous and UI host events dispatch via `FaberAppleEvents.dispatch`, which serializes onto `@MainActor` (inline when already on main thread) and invokes `FaberSermo.answer(route, opener: payload)`. Use `FaberAppleEvents.notifyUI` (`apple:app/notify_ui`) for SwiftUI invalidation.
- **Lockstep contracts, dispatch, and tests:** Compile strictly under Swift 6 (`-swift-version 6`). Keep `src/*.fab` contracts, `FaberAppleHost.dispatch` (accepting both short `apple:*` and canonical `@faberlang/apple:*` names), and `Tests/` (`FaberAppleTests` + `Tests/HostProbeFixture`) in lockstep.
- **Wrapper fallback vs. fail-closed `FaberSermo`:** `src/*.fab` wrappers provide explicit no-host fallbacks (e.g. `false` or `"error\nhost unavailable"` for `apple:fs/read_text_checked`), while direct `FaberSermo.open` with no host fails closed with `FaberSermoFault(kind: "unavailable")`.
- **Platform gating:** Gate AppKit/Carbon/SMAppService APIs with `#if os(macOS)` and UIKit/LocalAuthentication/ASWebAuthenticationSession APIs with `#if os(iOS)`; all targets must compile cleanly across macOS, iOS, and iOS Simulator SDKs.
- **Security & log hygiene:** Never log secrets, keychain values, or full inbound URLs/query tokens. Set `redactErrorDetails: true` on `FaberAppleEvents.dispatch` for sensitive callbacks, and keep non-`errSecItemNotFound` keychain failures (`locked`, `denied`, etc.) as `status: "error"`, never `"missing"`.

## Verification Commands

- **Toolchain & fast Faber loop:**
  - `./scripta/bootstrap-toolchain` — fetch/verify the pinned `faber` with its bundled Swift emitter from `scripta/toolchain.lock.json` into `.faber-tools/` (pass `--exec -- <cmd>` to run inside the isolated toolchain)
  - `for f in src/*.fab; do faber check "$f"; done && faber check --package examples/hello-apple && faber check --package examples/hello-ios`
  - `faber test --forbid-only examples/hello-ios`
- **Local & strict verification (`./scripta/check`):**
  - `./scripta/check` — convenience mode (SwiftPM tests, Swift 6 SDK compiles, and Faber checks when `faber` is in `PATH`)
  - `./scripta/bootstrap-toolchain --exec -- ./scripta/check --strict` — CI mode (zero skips: SwiftPM tests, `macosx`/`iphoneos`/`iphonesimulator` Swift 6 builds, `src/*.fab` + example checks, `hello-ios` Faber tests, fresh Swift emission, `./scripta/host-probe`, `./scripta/hello-ios-probe`)
  - `./scripta/host-probe` / `./scripta/hello-ios-probe` — standalone Swift 6 probes (`host-probe` also supports `--fault absent|misrouted --case <route>`)
- **Simulator, script tests, & CI (`.github/workflows/ci.yml`):**
  - `python3 -m unittest discover -s scripta/tests -v`
  - `SIM_ID="$(./scripta/select-ios-simulator)"`
  - `xcodebuild test -scheme FaberApple-Package -destination "platform=iOS Simulator,id=$SIM_ID"`
  - `./scripta/bootstrap-toolchain --exec -- ./scripta/build-hello-ios --target device`
  - `./scripta/bootstrap-toolchain --exec -- ./scripta/smoke-hello-ios-simulator --udid "$SIM_ID"`
  - `./scripta/bootstrap-toolchain --exec -- ./scripta/verify-external-ios-app --udid "$SIM_ID"`
  - `./scripta/bootstrap-toolchain --exec -- ./scripta/verify-url-scheme-simulator --udid "$SIM_ID"`
- **Opt-in benchmark:** `./scripta/bench-json --iterations 100 --warmup 15` (not part of `check`)

## Public Repo Boundary

`faberlang/apple` is a **public** repository. Never commit local machine paths, hostnames, signing identities/Team IDs, or private repo/internal orchestration references.
