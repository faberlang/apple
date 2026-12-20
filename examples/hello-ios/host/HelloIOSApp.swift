import SwiftUI
import FaberApple
import FaberRuntime

/// Conform `FaberAppleHost` directly to the generated `FaberHost` protocol:
/// every `apple_*` route required by `examples/hello-ios` is implemented here.
extension FaberAppleHost: FaberHost {}

@MainActor
private enum HelloIOSBootstrap {
    private static var installed = false

    static func installIfNeeded() {
        guard !installed else { return }
        faberInstallRoutes()
        installFaberHost(FaberAppleHost(logSubsystem: APP_STORAGE_DIR))
        installed = true
    }
}

@main
struct HelloIOSApp: App {
    init() {
        HelloIOSBootstrap.installIfNeeded()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    private let initialStore = new_store()

    var body: some View {
        VStack(spacing: 12) {
            Text("Hello iOS")
                .font(.title2.bold())

            Text("Host ready · \(initialStore.load_state)")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Text(APP_STORAGE_DIR)
                .font(.footnote.monospaced())
                .foregroundStyle(.tertiary)
        }
        .padding()
    }
}
