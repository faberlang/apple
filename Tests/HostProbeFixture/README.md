# Host Probe Fixture

Reusable Swift 6 CLI probe that verifies generated Faber Swift bindings and dynamic `FaberAppleHost.dispatch` routing against the real `FaberRuntime` and `FaberApple` SwiftPM products.

All generated Swift files, SwiftPM scratch artifacts, and payload files live in a temporary directory created by `./scripta/host-probe` and deleted on exit.

## Running

```bash
# Run all route cases (uses $FABER if set, otherwise `faber` from PATH)
./scripta/host-probe

# Run a single case
./scripta/host-probe --case apple:fs/read_text

# Negative controls: verify an absent or misrouted generated binding fails even with wrapper fallback
./scripta/host-probe --fault absent --case apple:fs/read_text
./scripta/host-probe --fault misrouted --case apple:fs/read_text
```

## What Each Case Verifies

Process-wide `FaberSermo` state is reset before and after every check so one registration path cannot mask another:

1. `generated-wrapper`: Installs `faberInstallRoutes()` and `installFaberHost(host)` (without `host.install()`), invokes the generated Faber wrapper, and asserts the unique expected payload.
2. `generated-answer`: Calls the generated Faber-served `answer` route via `FaberSermo.answer(...)` and asserts the unique expected payload.
3. `generated-wrong-opener`: Installs only `installFaberHost(host)` and asserts the wrong opener throws `FaberSermoFault(kind: "wrong_type")`.
4. `dynamic-short`: Installs only `host.install()`, opens the short `apple:` route name, and asserts the unique expected payload.
5. `dynamic-canonical`: Installs only `host.install()`, opens the canonical `@faberlang/apple:` route name, and asserts the unique expected payload.
6. `dynamic-wrong-opener-short` & `dynamic-wrong-opener-canonical`: Asserts `FaberAppleHost.dispatch` throws `FaberSermoFault(kind: "wrong_type")` for both spellings.
7. `dynamic-unknown-route`: Asserts an unknown route throws `FaberSermoFault(kind: "unavailable")`.
8. `absent-host-fails-closed`: Installs only `faberInstallRoutes()` (no host), asserts direct `FaberSermo.open` throws `FaberSermoFault(kind: "unavailable")`, and confirms the wrapper fallback differs from the unique expected payload.

## Adding a Route Case

1. Declare the external route contract and wrapper function (with fallback) in `src/apple.fab`, mirroring `src/*.fab` and `examples/hello-apple/src/apple.fab`.
2. Export a `probe_<name>` wrapper and matching `answer 'probe:<name>'` handler in `src/main.fab`.
3. Add a `RouteProbeCase` entry to `makeRouteCases()` in `host/HostProbeMain.swift` using a unique non-fallback expected payload (for example, a UUID-bearing temporary file or isolated `UserDefaults` suite) and a wrong-typed opener value.
4. Run `./scripta/host-probe --case <route>` and confirm both the normal run passes and `--fault absent` / `--fault misrouted` fail.
