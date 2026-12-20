import FaberApple
import FaberRuntime
import SwiftUI
import UIKit

@main
struct WebAuthProbeApp: App {
    @StateObject private var model = WebAuthProbeModel()

    var body: some Scene {
        WindowGroup {
            WebAuthProbeView(model: model)
                .background(
                    WebAuthSceneAnchorReader(sceneID: model.sceneID)
                        .frame(width: 0, height: 0)
                )
        }
    }
}

@MainActor
final class WebAuthProbeModel: ObservableObject {
    static let callbackRoute = "@faberlang/web-auth-probe:done"

    let sceneID = "web-auth-probe-main"
    let host = FaberAppleHost(logSubsystem: "org.faberlang.web-auth-probe", logCategory: "web_auth")

    @Published var startURL: String
    @Published var callbackDestination: String
    @Published var prefersEphemeral = true
    @Published private(set) var activeRequestID = ""
    @Published private(set) var attemptCount = 0
    @Published private(set) var lastStartResult = "idle"
    @Published private(set) var lastCancelResult = "idle"
    @Published private(set) var lastOutcome = "none"
    @Published private(set) var lastReason = ""
    @Published private(set) var lastError = ""
    @Published private(set) var lastCallbackSummary = ""
    @Published private(set) var eventCount = 0

    init() {
        let env = ProcessInfo.processInfo.environment
        self.startURL = env["WEB_AUTH_START_URL"] ?? "https://example.com/authorize"
        self.callbackDestination = env["WEB_AUTH_CALLBACK_DEST"] ?? "faber-web-auth-probe://callback"

        FaberSermo.reset()
        host.install()
        FaberSermo.registerRoute(Self.callbackRoute) { [weak self] opener in
            guard let json = opener as? String,
                  let data = json.data(using: .utf8),
                  let event = try? JSONDecoder().decode(FaberAppleWebAuthEvent.self, from: data)
            else {
                return nil
            }
            MainActor.assumeIsolated {
                self?.record(event: event)
            }
            return nil
        }
    }

    func startOrRetry() {
        attemptCount += 1
        let requestID = "probe-\(attemptCount)-\(UUID().uuidString.prefix(8))"
        activeRequestID = requestID
        lastCancelResult = "idle"
        lastOutcome = "pending"
        lastReason = ""
        lastError = ""
        lastCallbackSummary = ""

        let result = FaberAppleWebAuth.start(
            id: requestID,
            sceneID: sceneID,
            url: startURL,
            callbackDestination: callbackDestination,
            prefersEphemeral: prefersEphemeral ? "true" : "false",
            callbackRoute: Self.callbackRoute
        )
        lastStartResult = result
        if result != "accepted" {
            lastOutcome = "rejected"
            activeRequestID = ""
        }
    }

    func cancelActive() {
        let targetID = activeRequestID.isEmpty ? "none-active" : activeRequestID
        lastCancelResult = FaberAppleWebAuth.cancel(id: targetID)
    }

    func sanitizedSummary() -> String {
        [
            "attempt=\(attemptCount)",
            "start=\(lastStartResult.replacingOccurrences(of: "\n", with: ":"))",
            "cancel=\(lastCancelResult)",
            "outcome=\(lastOutcome)",
            "reason=\(lastReason)",
            "error=\(lastError)",
            "callback=\(lastCallbackSummary)",
            "events=\(eventCount)",
        ].joined(separator: " | ")
    }

    private func record(event: FaberAppleWebAuthEvent) {
        eventCount += 1
        lastOutcome = event.outcome
        lastReason = event.reason
        lastError = event.error
        lastCallbackSummary = Self.redactCallbackURL(event.callbackURL)
        if activeRequestID == event.id {
            activeRequestID = ""
        }
    }

    /// Keep only scheme, host, and path for display/copying so query tokens never appear in evidence logs.
    private static func redactCallbackURL(_ raw: String) -> String {
        guard !raw.isEmpty, let components = URLComponents(string: raw) else {
            return ""
        }
        let scheme = components.scheme ?? ""
        let host = components.host ?? ""
        let path = components.path
        let hasQuery = components.query != nil
        return "\(scheme)://\(host)\(path)\(hasQuery ? "?<redacted>" : "")"
    }
}

private struct WebAuthProbeView: View {
    @ObservedObject var model: WebAuthProbeModel

    var body: some View {
        NavigationStack {
            Form {
                Section("Controlled Session") {
                    TextField("Start URL (https://...)", text: $model.startURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("webAuth.startURL")
                    TextField("Callback Destination", text: $model.callbackDestination)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("webAuth.callbackDestination")
                    Toggle("Ephemeral Browser Session", isOn: $model.prefersEphemeral)
                        .accessibilityIdentifier("webAuth.ephemeral")
                }

                Section("Actions") {
                    Button(model.attemptCount == 0 ? "Start Auth Session" : "Retry Auth Session") {
                        model.startOrRetry()
                    }
                    .accessibilityIdentifier("webAuth.start")

                    Button("Cancel Active Session", role: .destructive) {
                        model.cancelActive()
                    }
                    .accessibilityIdentifier("webAuth.cancel")

                    Button("Copy Sanitized Summary") {
                        UIPasteboard.general.string = model.sanitizedSummary()
                    }
                    .accessibilityIdentifier("webAuth.copySummary")
                }

                Section("Sanitized State") {
                    LabeledContent("Active ID", value: model.activeRequestID.isEmpty ? "none" : model.activeRequestID)
                    LabeledContent("Start Result", value: model.lastStartResult.replacingOccurrences(of: "\n", with: ":"))
                    LabeledContent("Cancel Result", value: model.lastCancelResult)
                    LabeledContent("Outcome", value: model.lastOutcome)
                    LabeledContent("Reason", value: model.lastReason.isEmpty ? "none" : model.lastReason)
                    LabeledContent("Error", value: model.lastError.isEmpty ? "none" : model.lastError)
                    LabeledContent("Callback", value: model.lastCallbackSummary.isEmpty ? "none" : model.lastCallbackSummary)
                    LabeledContent("Event Count", value: String(model.eventCount))
                }
            }
            .navigationTitle("Web Auth Probe")
        }
    }
}

private struct WebAuthSceneAnchorReader: UIViewRepresentable {
    let sceneID: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.onWindowChange = { window in
            context.coordinator.update(sceneID: sceneID, window: window)
        }
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        uiView.onWindowChange = { window in
            context.coordinator.update(sceneID: sceneID, window: window)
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
        private weak var lastWindow: UIWindow?

        func update(sceneID: String, window: UIWindow?) {
            guard let window else {
                clear()
                return
            }
            if lastWindow === window, token?.sceneID == sceneID {
                return
            }
            clear()
            lastWindow = window
            token = FaberApplePresentation.register(sceneID: sceneID, window: window)
        }

        func clear() {
            if let token {
                FaberApplePresentation.unregister(token: token)
            }
            token = nil
            lastWindow = nil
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
