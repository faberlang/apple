import SwiftUI
import FaberApple
import FaberRuntime

/// Conform `FaberAppleHost` directly to the generated `FaberHost` protocol:
/// every `apple_*` route is already implemented.
extension FaberAppleHost: FaberHost {}

@main
struct HelloAppleApp: App {
    init() {
        faberInstallRoutes()
        installFaberHost(FaberAppleHost(logSubsystem: "org.faberlang.hello-apple"))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    @State private var name: String = "Faber"
    @State private var summary: String = ""
    @State private var routeStatus: String = ""

    var body: some View {
        VStack(spacing: 16) {
            Text("Faber on Apple")
                .font(.title2.bold())

            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 320)

            Text(summary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            Button("Record Tap in Faber") {
                _ = record_tap()
                refresh()
            }
            .buttonStyle(.borderedProminent)

            if !routeStatus.isEmpty {
                Text("Route app:status -> \(routeStatus)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .onAppear(perform: refresh)
        .onChange(of: name) { _, _ in refresh() }
    }

    private func refresh() {
        summary = greeting_summary(name: name)
        routeStatus = (try? FaberSermo.answer("@faberlang/hello-apple:status") as? String) ?? ""
    }
}
