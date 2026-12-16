# Apple for Faber (`faberlang/apple`)

Swift runtime (`FaberRuntime`), cross-Apple platform host library (`FaberApple`), and Faber route contracts (`apple:*`) for building native **macOS 15+**, **iOS 18+**, **tvOS 18+**, **watchOS 11+**, and **visionOS 2+** applications with Faber and Swift 6.

## What's Inside

- **`FaberRuntime`** (SwiftPM library): The Swift runtime required by Faber-generated Swift code (`FaberSermo`, `FaberRuntimeError`, `FaberConsole`, `FaberClock`, `FaberTensor`, `FaberMatrix`, `FaberRegex`, `Magnus`, `FaberLaneLaunch`).
- **`FaberApple`** (SwiftPM library): Swift 6 concurrency-safe Apple host helpers and `FaberAppleHost`, implementing standard `@faberlang/apple:*` routes across Apple platforms:
  - `apple:os/*`: `home_dir`, `env`, `now_secs`, `log`, `platform`, `device_model`
  - `apple:fs/*`: `read_text`, `write_text`, `exists`, `documents_dir`, `caches_dir`
  - `apple:defaults/*`: `get_string`, `set_string`, `get_bool`, `set_bool`, `get_int`, `set_int`, `remove`
  - `apple:clipboard/*`: `get_text`, `set_text` (macOS `NSPasteboard` / iOS `UIPasteboard`)
  - `apple:url/open`: system URL opening (macOS `NSWorkspace` / iOS, tvOS, visionOS `UIApplication`)
- **`src/*.fab`**: Reference Faber route contracts (`os.fab`, `fs.fab`, `defaults.fab`, `clipboard.fab`, `url.fab`) under route namespace `@faberlang/apple`.
- **`examples/hello-apple/`**: Complete multi-module Faber package + cross-platform macOS & iOS SwiftUI app demonstrating bidirectional Swift ↔ Faber integration.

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

## Supported Platforms

| Platform | Minimum OS |
| --- | --- |
| macOS | 15.0 |
| iOS | 18.0 |
| tvOS | 18.0 |
| watchOS | 11.0 |
| visionOS | 2.0 |

## Verification

```bash
./scripta/check
```

Runs `swift test` on macOS, Swift 6 strict-concurrency SDK checks for macOS, iOS (`iphoneos`), and iOS Simulator (`iphonesimulator`), and (when `faber` is installed) `faber check` on `src/*.fab` and `examples/hello-apple`.

## License

Dual-licensed under MIT ([LICENSE-MIT](LICENSE-MIT)) and Apache-2.0 ([LICENSE-APACHE](LICENSE-APACHE)).
