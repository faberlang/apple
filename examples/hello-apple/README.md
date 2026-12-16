# hello-apple

A minimal, cross-platform **macOS 15+ & iOS 18+** SwiftUI example powered by a multi-module Faber package (`src/apple.fab`, `src/greeter.fab`, `src/main.fab`), `FaberRuntime`, and `FaberApple`.

## What It Demonstrates

- **Multi-module Faber package:** `main.fab` imports `./apple` and `./greeter` and emits a single library file with `--library`.
- **Zero-boilerplate Apple host:** `extension FaberAppleHost: FaberHost {}` satisfies the generated `FaberHost` protocol for `apple:os/*` and `apple:defaults/*`.
- **Bidirectional Swift ↔ Faber calls:**
  - SwiftUI calls exported Faber functions (`greeting_summary(name:)`, `record_tap()`).
  - SwiftUI invokes a Faber-served `answer 'app:status'` route via `FaberSermo.answer("@faberlang/hello-apple:status")`.
  - Faber calls back into Swift `FaberAppleHost` via `apple:os/*` and `apple:defaults/*`.

## Emit & Build

```bash
# Type-check the Faber package
faber check src/main.fab

# Emit a Swift 6 library file for your Xcode/SwiftPM app target
faber emit --package -t swift --library . -o host/GeneratedFaber.swift
```

Then add `host/GeneratedFaber.swift` and `host/HelloAppleApp.swift` to a macOS or iOS SwiftUI app target that depends on `FaberRuntime` and `FaberApple` from `https://github.com/faberlang/apple.git`.
