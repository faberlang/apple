import Foundation
import SwiftUI
import FaberApple
import FaberRuntime

private final class URLSchemeFixtureHost: FaberAppleHost, FaberHost, @unchecked Sendable {
    private let lock = NSLock()
    private let logURL: URL

    override init(
        defaultsSuiteName: String? = nil,
        logSubsystem: String = "org.faberlang.url-scheme-fixture",
        logCategory: String = "fixture"
    ) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.logURL = docs.appendingPathComponent("inbound-events.jsonl")
        super.init(defaultsSuiteName: defaultsSuiteName, logSubsystem: logSubsystem, logCategory: logCategory)
    }

    func url_scheme_fixture_record_event(_ payload: String) throws -> Bool {
        guard Thread.isMainThread else {
            return false
        }
        lock.lock()
        defer { lock.unlock() }
        let line = Data((payload + "\n").utf8)
        if FileManager.default.fileExists(atPath: logURL.path) {
            let handle = try FileHandle(forWritingTo: logURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } else {
            try FileManager.default.createDirectory(
                at: logURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try line.write(to: logURL, options: .atomic)
        }
        return true
    }
}

@main
struct URLSchemeFixtureApp: App {
    @State private var didSubscribe = false

    init() {
        faberInstallRoutes()
        installFaberHost(URLSchemeFixtureHost())
    }

    var body: some Scene {
        WindowGroup {
            Text("URL Scheme Fixture")
                .task {
                    guard !didSubscribe else { return }
                    // Allow a cold-start openURL event to arrive before subscribing so the
                    // cold-start buffering path is exercised end-to-end on Simulator.
                    try? await Task.sleep(for: .milliseconds(250))
                    _ = subscribe_fixture_url(
                        name: "fixture",
                        callback_route: "@faberlang/url-scheme-fixture:on_url"
                    )
                    didSubscribe = true
                }
                .onOpenURL { url in
                    FaberAppleURL.reportInboundURL(url, source: .openURL)
                }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    FaberAppleURL.reportUserActivity(activity)
                }
        }
    }
}
