import Foundation
import SwiftUI
import FaberApple
import FaberRuntime

@MainActor
@Observable
final class BiometricsFixtureModel {
    var availabilityJSON: String = ""
    var lastStartResult: String = ""
    var events: [String] = []
    var activeRequestID: String = ""
    private var counter: Int = 0

    func refreshAvailability() {
        availabilityJSON = check_availability()
    }

    func startPrompt() {
        counter += 1
        let id = "bio-fixture-\(counter)"
        activeRequestID = id
        let result = request_auth(
            id: id,
            reason: "Verify your identity in the Faber Apple biometrics fixture."
        )
        lastStartResult = result
        if result != "accepted" {
            activeRequestID = ""
        }
    }

    func cancelPrompt() {
        guard !activeRequestID.isEmpty else { return }
        _ = cancel_auth(id: activeRequestID)
    }

    func recordEvent(_ payload: String) -> Bool {
        guard Thread.isMainThread else { return false }
        events.append(payload)
        if let parsed = FaberAppleBiometricsAuthEvent.parse(payload), parsed.id == activeRequestID {
            activeRequestID = ""
        }
        return true
    }
}

private final class BiometricsFixtureHost: FaberAppleHost, FaberHost, @unchecked Sendable {
    private let model: BiometricsFixtureModel

    init(model: BiometricsFixtureModel) {
        self.model = model
        super.init(logSubsystem: "org.faberlang.biometrics-fixture", logCategory: "fixture")
    }

    func biometrics_fixture_record_event(_ payload: String) throws -> Bool {
        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                model.recordEvent(payload)
            }
        }
        return false
    }
}

@main
struct BiometricsFixtureApp: App {
    @State private var model: BiometricsFixtureModel

    init() {
        let model = BiometricsFixtureModel()
        _model = State(initialValue: model)
        faberInstallRoutes()
        installFaberHost(BiometricsFixtureHost(model: model))
    }

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                Form {
                    Section("Capability") {
                        Text(model.availabilityJSON.isEmpty ? "Tap Refresh Availability" : model.availabilityJSON)
                            .font(.caption.monospaced())
                            .accessibilityIdentifier("biometrics-availability")
                        Button("Refresh Availability") {
                            model.refreshAvailability()
                        }
                        .accessibilityIdentifier("biometrics-refresh-button")
                    }

                    Section("Authentication") {
                        Button("Authenticate") {
                            model.startPrompt()
                        }
                        .accessibilityIdentifier("biometrics-auth-button")

                        Button("Cancel Active Request") {
                            model.cancelPrompt()
                        }
                        .disabled(model.activeRequestID.isEmpty)
                        .accessibilityIdentifier("biometrics-cancel-button")

                        if !model.lastStartResult.isEmpty {
                            Text("Last start: \(model.lastStartResult)")
                                .font(.caption.monospaced())
                                .accessibilityIdentifier("biometrics-start-result")
                        }
                    }

                    Section("Terminal Events (@MainActor)") {
                        if model.events.isEmpty {
                            Text("No events recorded yet.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(Array(model.events.enumerated()), id: \.offset) { index, payload in
                                Text("\(index + 1). \(payload)")
                                    .font(.caption2.monospaced())
                                    .accessibilityIdentifier("biometrics-event-\(index)")
                            }
                        }
                    }
                }
                .navigationTitle("Biometrics Fixture")
                .task {
                    model.refreshAvailability()
                }
            }
        }
    }
}
