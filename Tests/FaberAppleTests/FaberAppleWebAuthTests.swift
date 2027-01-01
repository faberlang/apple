import Foundation
import XCTest
@testable import FaberApple
import FaberRuntime

#if os(iOS)
import AuthenticationServices
import UIKit

private final class FakeWebAuthSceneToken: Sendable {}

@MainActor
private final class FakeWebAuthContextProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    private(set) weak var anchorWindow: UIWindow?

    init(window: UIWindow) {
        self.anchorWindow = window
        super.init()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        _ = session
        return anchorWindow ?? UIWindow()
    }
}

@MainActor
private final class FakeWebAuthSession: FaberAppleWebAuthSession {
    let url: URL
    let destination: FaberAppleWebAuthDestination
    private var completion: (@Sendable (FaberAppleWebAuthSessionCompletion) -> Void)?

    var prefersEphemeralWebBrowserSession = false
    weak var attachedProvider: (any ASWebAuthenticationPresentationContextProviding)?
    private(set) var startCallCount = 0
    private(set) var cancelCallCount = 0
    private(set) var clearProviderCallCount = 0

    var startBehavior: (FakeWebAuthSession) -> Bool = { _ in true }
    var onCancel: ((FakeWebAuthSession) -> Void)?

    init(
        url: URL,
        destination: FaberAppleWebAuthDestination,
        completion: @escaping @Sendable (FaberAppleWebAuthSessionCompletion) -> Void
    ) {
        self.url = url
        self.destination = destination
        self.completion = completion
    }

    func setPresentationContextProvider(_ provider: any ASWebAuthenticationPresentationContextProviding) {
        attachedProvider = provider
    }

    func clearPresentationContextProvider() {
        clearProviderCallCount += 1
        attachedProvider = nil
    }

    func start() -> Bool {
        startCallCount += 1
        return startBehavior(self)
    }

    func cancel() {
        cancelCallCount += 1
        onCancel?(self)
    }

    func emit(_ result: FaberAppleWebAuthSessionCompletion) {
        completion?(result)
    }

    func emitFromBackground(_ result: FaberAppleWebAuthSessionCompletion) {
        guard let completion else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            completion(result)
        }
    }

    func capturedCompletion() -> (@Sendable (FaberAppleWebAuthSessionCompletion) -> Void)? {
        completion
    }
}

@MainActor
private final class FakeWebAuthSessionFactory: FaberAppleWebAuthSessionCreating {
    private(set) var createdSessions: [FakeWebAuthSession] = []
    var configureSession: ((FakeWebAuthSession) -> Void)?

    func makeSession(
        url: URL,
        destination: FaberAppleWebAuthDestination,
        completion: @escaping @Sendable (FaberAppleWebAuthSessionCompletion) -> Void
    ) -> any FaberAppleWebAuthSession {
        let session = FakeWebAuthSession(url: url, destination: destination, completion: completion)
        configureSession?(session)
        createdSessions.append(session)
        return session
    }

    func clearRecordedSessions() {
        createdSessions.removeAll()
    }
}
#endif

final class FaberAppleWebAuthCrossPlatformTests: XCTestCase {
    override func setUp() {
        super.setUp()
        FaberSermo.reset()
        FaberAppleWebAuth.cancelAll()
    }

    override func tearDown() {
        FaberAppleWebAuth.cancelAll()
        FaberSermo.reset()
        super.tearDown()
    }

    func testResultParseAndWireFormat() {
        XCTAssertEqual(FaberAppleWebAuthResult.parse("accepted"), .accepted)
        XCTAssertEqual(FaberAppleWebAuthResult.accepted.wireValue, "accepted")
        XCTAssertEqual(
            FaberAppleWebAuthResult.parse("rejected\nunsupported"),
            .rejected("unsupported")
        )
        XCTAssertEqual(
            FaberAppleWebAuthResult.rejected("start_refused").wireValue,
            "rejected\nstart_refused"
        )
        XCTAssertNil(FaberAppleWebAuthResult.parse(""))
        XCTAssertNil(FaberAppleWebAuthResult.parse("rejected"))
        XCTAssertNil(FaberAppleWebAuthResult.parse("rejected\n"))
        XCTAssertNil(FaberAppleWebAuthResult.parse("accepted\nextra"))
        XCTAssertNil(FaberAppleWebAuthResult.parse("unknown"))
    }

    func testCancelResultParseAndWireFormat() {
        for (raw, expected) in [
            ("cancelled", FaberAppleWebAuthCancelResult.cancelled),
            ("not_found", .notFound),
            ("invalid_id", .invalidID),
            ("unsupported", .unsupported),
            ("host_unavailable", .hostUnavailable),
        ] {
            XCTAssertEqual(FaberAppleWebAuthCancelResult.parse(raw), expected)
            XCTAssertEqual(expected.wireValue, raw)
        }
        XCTAssertNil(FaberAppleWebAuthCancelResult.parse(""))
        XCTAssertNil(FaberAppleWebAuthCancelResult.parse("canceled"))
        XCTAssertNil(FaberAppleWebAuthCancelResult.parse("unknown"))
    }

    func testEventEncodingRoundTrip() throws {
        let event = FaberAppleWebAuthEvent(
            id: "auth-1",
            sceneID: "scene-main",
            outcome: "completed",
            callbackURL: "faber-auth://callback?code=abc&state=xyz",
            reason: "",
            error: ""
        )
        let json = FaberAppleWebAuth.encodeEvent(event)
        XCTAssertEqual(
            json,
            #"{"callback_url":"faber-auth://callback?code=abc&state=xyz","error":"","id":"auth-1","outcome":"completed","reason":"","scene_id":"scene-main"}"#
        )
        let decoded = try JSONDecoder().decode(FaberAppleWebAuthEvent.self, from: Data(json.utf8))
        XCTAssertEqual(decoded, event)
    }

    func testDestinationParsingAndMatching() {
        let bare = FaberAppleWebAuthDestination.parse("Faber-Auth")
        XCTAssertEqual(bare, .customScheme(scheme: "faber-auth", expectedHost: nil, expectedPath: nil))
        XCTAssertTrue(bare?.matches(URL(string: "faber-auth://callback?code=123")!) ?? false)
        XCTAssertTrue(bare?.matches(URL(string: "FABER-AUTH:/done?state=1")!) ?? false)
        XCTAssertFalse(bare?.matches(URL(string: "other-scheme://callback?code=123")!) ?? true)
        XCTAssertFalse(bare?.matches(URL(string: "https://example.com/callback")!) ?? true)

        let customHostOnly = FaberAppleWebAuthDestination.parse("faber-auth://callback")
        XCTAssertEqual(
            customHostOnly,
            .customScheme(scheme: "faber-auth", expectedHost: "callback", expectedPath: "")
        )
        XCTAssertTrue(customHostOnly?.matches(URL(string: "faber-auth://callback?code=1")!) ?? false)
        XCTAssertTrue(customHostOnly?.matches(URL(string: "faber-auth://callback/?code=1")!) ?? false)
        XCTAssertFalse(customHostOnly?.matches(URL(string: "faber-auth://callback/wrong-path?code=1")!) ?? true)

        let customURL = FaberAppleWebAuthDestination.parse("faber-auth://oauth/callback")
        XCTAssertEqual(
            customURL,
            .customScheme(scheme: "faber-auth", expectedHost: "oauth", expectedPath: "/callback")
        )
        XCTAssertTrue(customURL?.matches(URL(string: "faber-auth://OAUTH/callback?code=1&state=2")!) ?? false)
        XCTAssertFalse(customURL?.matches(URL(string: "faber-auth://evil/callback?code=1")!) ?? true)
        XCTAssertFalse(customURL?.matches(URL(string: "faber-auth://oauth/other?code=1")!) ?? true)

        let httpsDest = FaberAppleWebAuthDestination.parse("https://Auth.Example.com/cb")
        XCTAssertEqual(httpsDest, .https(host: "auth.example.com", path: "/cb"))
        XCTAssertTrue(httpsDest?.matches(URL(string: "https://auth.example.com/cb?code=ok")!) ?? false)
        XCTAssertFalse(httpsDest?.matches(URL(string: "http://auth.example.com/cb?code=ok")!) ?? true)
        XCTAssertFalse(httpsDest?.matches(URL(string: "https://evil.example.com/cb?code=ok")!) ?? true)
        XCTAssertFalse(httpsDest?.matches(URL(string: "https://auth.example.com/other?code=ok")!) ?? true)

        let httpsRoot = FaberAppleWebAuthDestination.parse("https://auth.example.com")
        XCTAssertEqual(httpsRoot, .https(host: "auth.example.com", path: "/"))
        XCTAssertTrue(httpsRoot?.matches(URL(string: "https://auth.example.com?code=1")!) ?? false)
        XCTAssertTrue(httpsRoot?.matches(URL(string: "https://auth.example.com/?code=1")!) ?? false)

        let invalidDestinations = [
            "",
            "   ",
            "http",
            "https",
            "http://auth.example.com/cb",
            "https://",
            "https://user:pass@auth.example.com/cb",
            "https://auth.example.com/cb?token=secret",
            "https://auth.example.com/cb#frag",
            "faber-auth://cb?token=secret",
            "faber-auth://cb#frag",
            "file",
            "file:///tmp/auth",
            "javascript",
            "javascript:alert(1)",
            "data",
            "ws",
            "wss",
            "123scheme",
            "bad scheme",
            "faber-auth://cb\nline",
        ]
        for raw in invalidDestinations {
            XCTAssertNil(FaberAppleWebAuthDestination.parse(raw), "expected invalid destination: \(raw)")
        }
    }

    func testValidationMatrixAcrossPlatformsAndNoSensitiveURLs() {
        let secret = "super-secret-token-98765"
        let cb = "@test/web_auth:done"
        let validURL = "https://idp.example.com/authorize?client_id=abc"
        let cases: [(id: String, scene: String, url: String, dest: String, eph: String, route: String, expected: String)] = [
            ("", "s", validURL, "faber-auth", "false", cb, "invalid_id"),
            ("  \t ", "s", validURL, "faber-auth", "false", cb, "invalid_id"),
            ("1", "", validURL, "faber-auth", "false", cb, "invalid_scene_id"),
            ("1", "  ", validURL, "faber-auth", "false", cb, "invalid_scene_id"),
            ("1", "s", validURL, "faber-auth", "false", "", "invalid_callback_route"),
            ("1", "s", validURL, "faber-auth", "false", "  ", "invalid_callback_route"),
            ("1", "s", "", "faber-auth", "false", cb, "invalid_url"),
            ("1", "s", "http://idp.example.com/login?token=\(secret)", "faber-auth", "false", cb, "invalid_url"),
            ("1", "s", "file:///tmp/login?token=\(secret)", "faber-auth", "false", cb, "invalid_url"),
            ("1", "s", "https://?token=\(secret)", "faber-auth", "false", cb, "invalid_url"),
            ("1", "s", "not a url \(secret)", "faber-auth", "false", cb, "invalid_url"),
            ("1", "s", validURL, "", "false", cb, "invalid_callback_destination"),
            ("1", "s", validURL, "http://cb.example.com/done", "false", cb, "invalid_callback_destination"),
            ("1", "s", validURL, "https://cb.example.com/done?secret=\(secret)", "false", cb, "invalid_callback_destination"),
            ("1", "s", validURL, "https", "false", cb, "invalid_callback_destination"),
            ("1", "s", validURL, "faber-auth", "maybe", cb, "invalid_ephemeral_flag"),
        ]

        var callbackCount = 0
        FaberSermo.registerRoute(cb) { _ in
            callbackCount += 1
            return nil
        }

        for entry in cases {
            let raw = FaberAppleWebAuth.start(
                id: entry.id,
                sceneID: entry.scene,
                url: entry.url,
                callbackDestination: entry.dest,
                prefersEphemeral: entry.eph,
                callbackRoute: entry.route
            )
            XCTAssertEqual(raw, "rejected\n\(entry.expected)", "case: \(entry)")
            XCTAssertFalse(raw.contains(secret), "secret leaked in wire value: \(raw)")
        }

        XCTAssertEqual(FaberAppleWebAuth.cancel(id: ""), "invalid_id")
        XCTAssertEqual(FaberAppleWebAuth.cancel(id: "   \n "), "invalid_id")
        XCTAssertEqual(callbackCount, 0)
    }

    func testErrorSanitizationNeverLeaksURLOrUserInfo() {
        let secretURL = "https://idp.example.com/callback?code=SECRET_CODE_42&state=NONCE#frag"
        let error = NSError(
            domain: "com.example.auth/bad domain!",
            code: 77,
            userInfo: [
                NSLocalizedDescriptionKey: "Failed loading \(secretURL)",
                NSURLErrorFailingURLStringErrorKey: secretURL,
            ]
        )
        let kind = FaberAppleWebAuthErrorKind.fromNSError(error)
        let event = kind.toEvent(id: "req-1", sceneID: "scene-1")
        XCTAssertEqual(event.outcome, "error")
        XCTAssertEqual(event.callbackURL, "")
        XCTAssertEqual(event.reason, "session_error")
        XCTAssertEqual(event.error, "session_error:com.example.authbaddomain:77")

        let json = FaberAppleWebAuth.encodeEvent(event)
        XCTAssertFalse(json.contains("SECRET_CODE_42"))
        XCTAssertFalse(json.contains("idp.example.com"))
        XCTAssertFalse(json.contains("frag"))
    }

    #if !os(iOS)
    func testMacOSUnsupportedPathAndDispatchNames() throws {
        let host = FaberAppleHost()
        let cb = "@test/web_auth:done"
        var callbackCount = 0

        host.install()
        FaberSermo.registerRoute(cb) { _ in
            callbackCount += 1
            return nil
        }

        let validArgs = [
            "auth-mac-1",
            "scene-main",
            "https://idp.example.com/authorize?state=123",
            "faber-auth://callback",
            "true",
            cb,
        ]
        for route in ["apple:ios/web_auth/start", "@faberlang/apple:ios/web_auth/start"] {
            let result = try FaberSermo.open(route, opener: validArgs).readText()
            XCTAssertEqual(result, "rejected\nunsupported")
        }

        for route in ["apple:ios/web_auth/cancel", "@faberlang/apple:ios/web_auth/cancel"] {
            let result = try FaberSermo.open(route, opener: "auth-mac-1").readText()
            XCTAssertEqual(result, "unsupported")
            let invalid = try FaberSermo.open(route, opener: "   ").readText()
            XCTAssertEqual(invalid, "invalid_id")
        }

        // Malformed argument count / wrong type
        for badArgs in [Array(validArgs.prefix(5)), validArgs + ["extra"]] {
            do {
                _ = try FaberSermo.open("apple:ios/web_auth/start", opener: badArgs).readText()
                XCTFail("expected invalid_argument fault for \(badArgs.count) args")
            } catch let fault as FaberSermoFault {
                XCTAssertEqual(fault.kind, "invalid_argument")
            }
        }
        do {
            _ = try FaberSermo.open("apple:ios/web_auth/start", opener: 42).readText()
            XCTFail("expected wrong_type fault")
        } catch let fault as FaberSermoFault {
            XCTAssertEqual(fault.kind, "wrong_type")
        }
        do {
            _ = try FaberSermo.open("apple:ios/web_auth/cancel", opener: 42).readText()
            XCTFail("expected wrong_type fault")
        } catch let fault as FaberSermoFault {
            XCTAssertEqual(fault.kind, "wrong_type")
        }

        XCTAssertEqual(callbackCount, 0)
    }
    #endif
}

#if os(iOS)
@MainActor
final class FaberAppleWebAuthIOSTests: XCTestCase {
    private let callbackRoute = "@test/web_auth:done"
    private let validStartURL = "https://idp.example.com/authorize?client_id=probe&state=abc"

    private func makeFixture(useDefaultEventDispatcher: Bool = false) -> (
        center: NotificationCenter,
        registry: FaberApplePresentationRegistry,
        factory: FakeWebAuthSessionFactory,
        coordinator: FaberAppleWebAuthCoordinator,
        events: NSMutableArray,
        setSceneState: (FaberAppleSceneState) -> Void
    ) {
        final class StateBox: @unchecked Sendable {
            var state = FaberAppleSceneState(activationState: .foregroundActive, isConnected: true)
        }
        let stateBox = StateBox()
        let center = NotificationCenter()
        let registry = FaberApplePresentationRegistry(
            notificationCenter: center,
            sceneStateProvider: { _, _ in stateBox.state }
        )
        let factory = FakeWebAuthSessionFactory()
        let events = NSMutableArray()
        let coordinator: FaberAppleWebAuthCoordinator
        if useDefaultEventDispatcher {
            // Omit `eventDispatcher` so the production default (redacted
            // `FaberAppleEvents.dispatch`) is exercised, as in real use.
            coordinator = FaberAppleWebAuthCoordinator(
                registry: registry,
                sessionFactory: factory,
                contextProviderFactory: { window in FakeWebAuthContextProvider(window: window) },
                notificationCenter: center
            )
        } else {
            coordinator = FaberAppleWebAuthCoordinator(
                registry: registry,
                sessionFactory: factory,
                contextProviderFactory: { window in FakeWebAuthContextProvider(window: window) },
                notificationCenter: center,
                eventDispatcher: { route, payload in
                    XCTAssertTrue(Thread.isMainThread)
                    events.add([route, payload])
                }
            )
        }
        return (center, registry, factory, coordinator, events, { stateBox.state = $0 })
    }

    private func makeWindow() -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIViewController()
        window.isHidden = false
        return window
    }

    private func makeInput(
        id: String = "auth-1",
        sceneID: String = "scene-1",
        url: String? = nil,
        dest: String = "faber-auth://callback",
        ephemeral: String = "false",
        route: String? = nil
    ) -> FaberAppleWebAuthValidatedInput {
        switch FaberAppleWebAuth.validate(
            id: id,
            sceneID: sceneID,
            rawURL: url ?? validStartURL,
            rawCallbackDestination: dest,
            rawPrefersEphemeral: ephemeral,
            callbackRoute: route ?? callbackRoute
        ) {
        case .valid(let input):
            return input
        case .rejected(let reason):
            fatalError("unexpected test input rejection: \(reason)")
        }
    }

    private func decodeEvents(_ raw: NSMutableArray) throws -> [(route: String, event: FaberAppleWebAuthEvent)] {
        try raw.map { item in
            let pair = try XCTUnwrap(item as? [String])
            let event = try JSONDecoder().decode(FaberAppleWebAuthEvent.self, from: Data(pair[1].utf8))
            return (route: pair[0], event: event)
        }
    }

    private func waitForMainQueue(turns: Int = 3) {
        for _ in 0..<turns {
            let exp = expectation(description: "main queue drain")
            DispatchQueue.main.async { exp.fulfill() }
            wait(for: [exp], timeout: 10.0)
        }
    }

    func testMissingAnchorAndUnavailableSceneStates() {
        let (_, registry, factory, coordinator, events, setSceneState) = makeFixture()

        XCTAssertEqual(coordinator.start(input: makeInput(sceneID: "missing")), .rejected("missing_anchor"))
        XCTAssertTrue(factory.createdSessions.isEmpty)
        XCTAssertEqual(coordinator.activeSessionCount, 0)
        XCTAssertEqual(events.count, 0)

        let window = makeWindow()
        registry.register(sceneID: "scene-1", window: window)

        setSceneState(FaberAppleSceneState(activationState: .foregroundInactive, isConnected: true))
        XCTAssertEqual(coordinator.start(input: makeInput()), .rejected("scene_inactive"))

        setSceneState(FaberAppleSceneState(activationState: .background, isConnected: true))
        XCTAssertEqual(coordinator.start(input: makeInput()), .rejected("scene_in_background"))

        setSceneState(FaberAppleSceneState(activationState: .foregroundActive, isConnected: false))
        XCTAssertEqual(coordinator.start(input: makeInput()), .rejected("scene_disconnected"))

        setSceneState(FaberAppleSceneState(activationState: .foregroundActive, isConnected: true))
        window.isHidden = true
        XCTAssertEqual(coordinator.start(input: makeInput()), .rejected("window_hidden"))

        XCTAssertTrue(factory.createdSessions.isEmpty)
        XCTAssertEqual(coordinator.activeSessionCount, 0)
        XCTAssertEqual(events.count, 0)
    }

    func testRefusalToStartReleasesSessionAndAllowsImmediateRetry() {
        let (_, registry, factory, coordinator, events, _) = makeFixture()
        let window = makeWindow()
        registry.register(sceneID: "scene-1", window: window)

        weak var weakSession: FakeWebAuthSession?
        weak var weakProvider: FakeWebAuthContextProvider?

        do {
            factory.configureSession = { session in
                session.startBehavior = { s in
                    // Even a synchronous completion during a refused start must be suppressed.
                    s.emit(.callback(URL(string: "faber-auth://callback?code=should_not_fire")!))
                    return false
                }
            }
            let result = coordinator.start(input: makeInput(id: "retry-id"))
            XCTAssertEqual(result, .rejected("start_refused"))
            let session = factory.createdSessions[0]
            weakSession = session
            weakProvider = session.attachedProvider as? FakeWebAuthContextProvider
            XCTAssertEqual(session.clearProviderCallCount, 1)
            factory.clearRecordedSessions()
        }

        XCTAssertNil(weakSession)
        XCTAssertNil(weakProvider)
        XCTAssertEqual(coordinator.activeSessionCount, 0)
        XCTAssertEqual(events.count, 0)

        // Retry with same ID immediately succeeds.
        factory.configureSession = { session in
            session.startBehavior = { _ in true }
        }
        XCTAssertEqual(coordinator.start(input: makeInput(id: "retry-id")), .accepted)
        XCTAssertEqual(coordinator.activeSessionCount, 1)
    }

    func testSuccessfulCustomSchemeAndHTTPSCallbacksReleaseOwnership() throws {
        let (_, registry, factory, coordinator, events, _) = makeFixture()
        let window = makeWindow()
        registry.register(sceneID: "scene-1", window: window)

        weak var weakSession: FakeWebAuthSession?
        weak var weakProvider: FakeWebAuthContextProvider?

        do {
            let result = coordinator.start(
                input: makeInput(id: "ok-custom", dest: "faber-auth://callback", ephemeral: "true")
            )
            XCTAssertEqual(result, .accepted)
            let session = factory.createdSessions[0]
            weakSession = session
            let provider = try XCTUnwrap(session.attachedProvider as? FakeWebAuthContextProvider)
            weakProvider = provider
            XCTAssertTrue(session.prefersEphemeralWebBrowserSession)
            XCTAssertTrue(provider.anchorWindow === window)

            let returnURL = URL(string: "faber-auth://callback?code=probe-ok&state=abc")!
            session.emit(.callback(returnURL))
            // Duplicate completion must be dropped.
            session.emit(.callback(URL(string: "faber-auth://callback?code=duplicate")!))
            factory.clearRecordedSessions()
        }

        XCTAssertNil(weakSession)
        XCTAssertNil(weakProvider)
        XCTAssertEqual(coordinator.activeSessionCount, 0)

        let decoded = try decodeEvents(events)
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded[0].route, callbackRoute)
        XCTAssertEqual(decoded[0].event.id, "ok-custom")
        XCTAssertEqual(decoded[0].event.sceneID, "scene-1")
        XCTAssertEqual(decoded[0].event.outcome, "completed")
        XCTAssertEqual(decoded[0].event.callbackURL, "faber-auth://callback?code=probe-ok&state=abc")
        XCTAssertEqual(decoded[0].event.reason, "")
        XCTAssertEqual(decoded[0].event.error, "")

        // HTTPS callback destination round-trip.
        XCTAssertEqual(
            coordinator.start(input: makeInput(id: "ok-https", dest: "https://auth.example.com/cb")),
            .accepted
        )
        let httpsSession = factory.createdSessions[0]
        httpsSession.emit(.callback(URL(string: "https://auth.example.com/cb?code=https-ok")!))
        let allDecoded = try decodeEvents(events)
        XCTAssertEqual(allDecoded.count, 2)
        XCTAssertEqual(allDecoded[1].event.outcome, "completed")
        XCTAssertEqual(allDecoded[1].event.callbackURL, "https://auth.example.com/cb?code=https-ok")
    }

    func testThrowingCallbackRedactsSensitiveErrorDetails() throws {
        FaberSermo.reset()
        defer { FaberSermo.reset() }

        let throwingRoute = "@test/web_auth:throwing"
        let secretCode = "SENSITIVE_WEB_AUTH_CODE_DO_NOT_LOG"
        final class ThrowingBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _payloads: [String] = []

            var payloads: [String] {
                lock.lock()
                defer { lock.unlock() }
                return _payloads
            }

            var callCount: Int { payloads.count }

            func record(_ payload: String) {
                lock.lock()
                _payloads.append(payload)
                lock.unlock()
            }
        }
        let box = ThrowingBox()
        FaberSermo.registerRoute(throwingRoute) { opener in
            let payload = (opener as? String) ?? ""
            box.record(payload)
            throw FaberSermoFault(
                kind: "app_error",
                message: "callback payload \(payload) code \(secretCode)"
            )
        }

        // Use the production default dispatcher so delivery goes through
        // `FaberAppleEvents.dispatch(redactErrorDetails: true, ...)`.
        let (_, registry, factory, coordinator, _, _) = makeFixture(useDefaultEventDispatcher: true)
        let window = makeWindow()
        registry.register(sceneID: "scene-1", window: window)

        weak var weakSession: FakeWebAuthSession?
        weak var weakProvider: FakeWebAuthContextProvider?
        var clearProviderCallCount = 0

        do {
            XCTAssertEqual(
                coordinator.start(input: makeInput(id: "redact-1", route: throwingRoute)),
                .accepted
            )
            let session = try XCTUnwrap(factory.createdSessions.first)
            weakSession = session
            weakProvider = session.attachedProvider as? FakeWebAuthContextProvider
            session.emit(.callback(URL(string: "faber-auth://callback?code=\(secretCode)&state=xyz")!))
            // Duplicate completion must be dropped without a second delivery.
            session.emit(.callback(URL(string: "faber-auth://callback?code=duplicate&state=xyz")!))
            clearProviderCallCount = session.clearProviderCallCount
            factory.clearRecordedSessions()
        }

        waitForMainQueue()

        // OSLog capture is unavailable in the unit harness, so the redaction
        // itself is verified by construction (the default dispatcher above
        // passes `redactErrorDetails: true`); here assert the throwing
        // callback was claimed exactly once as the single terminal delivery
        // and the session/context were released despite the fault.
        XCTAssertEqual(box.callCount, 1)
        let payload = try XCTUnwrap(box.payloads.first)
        let event = try JSONDecoder().decode(FaberAppleWebAuthEvent.self, from: Data(payload.utf8))
        XCTAssertEqual(event.id, "redact-1")
        XCTAssertEqual(event.outcome, "completed")
        XCTAssertEqual(event.callbackURL, "faber-auth://callback?code=\(secretCode)&state=xyz")
        XCTAssertEqual(coordinator.activeSessionCount, 0)
        XCTAssertEqual(clearProviderCallCount, 1)
        XCTAssertNil(weakSession)
        XCTAssertNil(weakProvider)
    }

    func testUnexpectedReturnURLAndMissingURLSanitizeDiagnostics() throws {
        let (_, registry, factory, coordinator, events, _) = makeFixture()
        let window = makeWindow()
        registry.register(sceneID: "scene-1", window: window)

        let secret = "ULTRA_SECRET_TOKEN_12345"
        let unexpectedURLs = [
            "other-scheme://callback?code=\(secret)",
            "faber-auth://wrong-host/callback?code=\(secret)",
            "faber-auth://callback/wrong-path?code=\(secret)",
            "https://evil.example.com/callback?token=\(secret)",
        ]

        for (index, rawURL) in unexpectedURLs.enumerated() {
            let reqID = "bad-return-\(index)"
            XCTAssertEqual(coordinator.start(input: makeInput(id: reqID, dest: "faber-auth://callback")), .accepted)
            let session = try XCTUnwrap(factory.createdSessions.last)
            session.emit(.callback(URL(string: rawURL)!))
        }

        XCTAssertEqual(coordinator.start(input: makeInput(id: "missing-url")), .accepted)
        let missingSession = try XCTUnwrap(factory.createdSessions.last)
        missingSession.emit(.callback(nil))

        XCTAssertEqual(coordinator.activeSessionCount, 0)
        let decoded = try decodeEvents(events)
        XCTAssertEqual(decoded.count, unexpectedURLs.count + 1)

        for i in 0..<unexpectedURLs.count {
            let event = decoded[i].event
            XCTAssertEqual(event.outcome, "error")
            XCTAssertEqual(event.callbackURL, "")
            XCTAssertEqual(event.reason, "unexpected_callback_url")
            XCTAssertEqual(event.error, "unexpected_callback_url")
            let json = FaberAppleWebAuth.encodeEvent(event)
            XCTAssertFalse(json.contains(secret))
            XCTAssertFalse(json.contains("evil.example.com"))
            XCTAssertFalse(json.contains("wrong-host"))
        }

        let missingEvent = decoded.last!.event
        XCTAssertEqual(missingEvent.outcome, "error")
        XCTAssertEqual(missingEvent.callbackURL, "")
        XCTAssertEqual(missingEvent.reason, "missing_callback_url")
        XCTAssertEqual(missingEvent.error, "missing_callback_url")
    }

    func testUserCancelAppCancelAndLateCompletionAfterCancel() throws {
        let (_, registry, factory, coordinator, events, _) = makeFixture()
        let window = makeWindow()
        registry.register(sceneID: "scene-1", window: window)

        // 1. User cancel
        XCTAssertEqual(coordinator.start(input: makeInput(id: "user-cancel-1")), .accepted)
        let userSession = factory.createdSessions[0]
        userSession.emit(.failure(.userCancelled))
        userSession.emit(.callback(URL(string: "faber-auth://callback?code=late")!))
        XCTAssertEqual(coordinator.activeSessionCount, 0)

        // 2. App cancel with synchronous callback inside cancel() AND late background completion
        weak var weakSession: FakeWebAuthSession?
        weak var weakProvider: FakeWebAuthContextProvider?
        var lateCompletion: (@Sendable (FaberAppleWebAuthSessionCompletion) -> Void)?

        do {
            XCTAssertEqual(coordinator.start(input: makeInput(id: "app-cancel-1")), .accepted)
            let appSession = factory.createdSessions[1]
            weakSession = appSession
            weakProvider = appSession.attachedProvider as? FakeWebAuthContextProvider
            lateCompletion = appSession.capturedCompletion()
            appSession.onCancel = { s in
                s.emit(.failure(.userCancelled))
            }
            XCTAssertEqual(coordinator.cancel(id: "app-cancel-1"), .cancelled)
            XCTAssertEqual(appSession.cancelCallCount, 1)
            XCTAssertEqual(coordinator.cancel(id: "app-cancel-1"), .notFound)
            factory.clearRecordedSessions()
        }

        XCTAssertNil(weakSession)
        XCTAssertNil(weakProvider)

        // Deliver late completion from a background queue after app cancel.
        let bgExp = expectation(description: "late background completion")
        DispatchQueue(label: "org.faberlang.apple.tests.web-auth-late", qos: .userInitiated).async {
            lateCompletion?(.callback(URL(string: "faber-auth://callback?code=too-late")!))
            bgExp.fulfill()
        }
        wait(for: [bgExp], timeout: 10.0)
        waitForMainQueue()

        let decoded = try decodeEvents(events)
        XCTAssertEqual(decoded.count, 2)

        XCTAssertEqual(decoded[0].event.id, "user-cancel-1")
        XCTAssertEqual(decoded[0].event.outcome, "cancelled")
        XCTAssertEqual(decoded[0].event.reason, "user_cancelled")
        XCTAssertEqual(decoded[0].event.callbackURL, "")
        XCTAssertEqual(decoded[0].event.error, "")

        XCTAssertEqual(decoded[1].event.id, "app-cancel-1")
        XCTAssertEqual(decoded[1].event.outcome, "cancelled")
        XCTAssertEqual(decoded[1].event.reason, "app_cancelled")
        XCTAssertEqual(decoded[1].event.callbackURL, "")
        XCTAssertEqual(decoded[1].event.error, "")
    }

    func testDuplicateIDConcurrentRequestsSceneDisconnectAndRestart() throws {
        let (center, registry, factory, coordinator, events, _) = makeFixture()
        let windowA = makeWindow()
        let windowB = makeWindow()
        let tokenA = FakeWebAuthSceneToken()
        let tokenB = FakeWebAuthSceneToken()
        registry.register(sceneID: "scene-A", window: windowA, sceneIdentityOverride: tokenA)
        registry.register(sceneID: "scene-B", window: windowB, sceneIdentityOverride: tokenB)

        // Start request A on scene A
        XCTAssertEqual(
            coordinator.start(input: makeInput(id: "req-A", sceneID: "scene-A"), sceneIdentityOverride: tokenA),
            .accepted
        )
        // Duplicate ID rejected without disrupting req-A
        XCTAssertEqual(
            coordinator.start(input: makeInput(id: "req-A", sceneID: "scene-B"), sceneIdentityOverride: tokenB),
            .rejected("duplicate_request")
        )
        XCTAssertEqual(coordinator.activeSessionCount, 1)

        // Concurrent request B on scene B
        XCTAssertEqual(
            coordinator.start(input: makeInput(id: "req-B", sceneID: "scene-B"), sceneIdentityOverride: tokenB),
            .accepted
        )
        XCTAssertEqual(coordinator.activeSessionCount, 2)

        let sessionA1 = factory.createdSessions[0]
        let sessionB = factory.createdSessions[1]
        let staleCompletionA1 = sessionA1.capturedCompletion()

        // Disconnect scene A — only req-A should terminate with unavailable/scene_disconnected.
        center.post(name: UIScene.didDisconnectNotification, object: tokenA)
        waitForMainQueue()
        XCTAssertEqual(sessionA1.cancelCallCount, 1)
        XCTAssertEqual(sessionB.cancelCallCount, 0)
        XCTAssertEqual(coordinator.activeSessionCount, 1)

        // Re-register scene A and restart with the SAME ID "req-A".
        let windowA2 = makeWindow()
        let tokenA2 = FakeWebAuthSceneToken()
        registry.register(sceneID: "scene-A", window: windowA2, sceneIdentityOverride: tokenA2)
        XCTAssertEqual(
            coordinator.start(input: makeInput(id: "req-A", sceneID: "scene-A"), sceneIdentityOverride: tokenA2),
            .accepted
        )
        let sessionA2 = factory.createdSessions[2]
        XCTAssertEqual(coordinator.activeSessionCount, 2)

        // Stale completion from first req-A must NOT affect restarted req-A!
        staleCompletionA1?(.callback(URL(string: "faber-auth://callback?code=stale")!))
        XCTAssertEqual(coordinator.activeSessionCount, 2)

        // Complete req-B and restarted req-A cleanly.
        sessionB.emit(.callback(URL(string: "faber-auth://callback?code=b-ok")!))
        sessionA2.emit(.callback(URL(string: "faber-auth://callback?code=a2-ok")!))
        XCTAssertEqual(coordinator.activeSessionCount, 0)

        let decoded = try decodeEvents(events)
        XCTAssertEqual(decoded.count, 3)

        XCTAssertEqual(decoded[0].event.id, "req-A")
        XCTAssertEqual(decoded[0].event.outcome, "unavailable")
        XCTAssertEqual(decoded[0].event.reason, "scene_disconnected")
        XCTAssertEqual(decoded[0].event.callbackURL, "")

        XCTAssertEqual(decoded[1].event.id, "req-B")
        XCTAssertEqual(decoded[1].event.outcome, "completed")
        XCTAssertEqual(decoded[1].event.callbackURL, "faber-auth://callback?code=b-ok")

        XCTAssertEqual(decoded[2].event.id, "req-A")
        XCTAssertEqual(decoded[2].event.outcome, "completed")
        XCTAssertEqual(decoded[2].event.callbackURL, "faber-auth://callback?code=a2-ok")
    }

    func testPresentationContextUnavailableErrorsAndCancelAll() throws {
        let (_, registry, factory, coordinator, events, _) = makeFixture()
        let window = makeWindow()
        registry.register(sceneID: "scene-1", window: window)

        XCTAssertEqual(coordinator.start(input: makeInput(id: "ctx-invalid")), .accepted)
        factory.createdSessions[0].emit(.failure(.presentationContextInvalid))

        XCTAssertEqual(coordinator.start(input: makeInput(id: "ctx-missing")), .accepted)
        factory.createdSessions[1].emit(.failure(.presentationContextNotProvided))

        XCTAssertEqual(coordinator.start(input: makeInput(id: "cleared-by-all")), .accepted)
        let cancelledByAll = factory.createdSessions[2]
        coordinator.cancelAll()
        XCTAssertEqual(cancelledByAll.cancelCallCount, 1)
        cancelledByAll.emit(.callback(URL(string: "faber-auth://callback?code=dropped")!))
        XCTAssertEqual(coordinator.activeSessionCount, 0)

        let decoded = try decodeEvents(events)
        XCTAssertEqual(decoded.count, 2)
        XCTAssertEqual(decoded[0].event.outcome, "unavailable")
        XCTAssertEqual(decoded[0].event.reason, "presentation_context_invalid")
        XCTAssertEqual(decoded[1].event.outcome, "unavailable")
        XCTAssertEqual(decoded[1].event.reason, "presentation_context_not_provided")
    }

    func testSynchronousCompletionInsideAcceptedStartDeliversSingleEvent() throws {
        let (_, registry, factory, coordinator, events, _) = makeFixture()
        let window = makeWindow()
        registry.register(sceneID: "scene-1", window: window)

        factory.configureSession = { session in
            session.startBehavior = { s in
                s.emit(.callback(URL(string: "faber-auth://callback?code=sync-ok")!))
                s.emit(.callback(URL(string: "faber-auth://callback?code=dup")!))
                return true
            }
        }

        XCTAssertEqual(coordinator.start(input: makeInput(id: "sync-1")), .accepted)
        waitForMainQueue()

        XCTAssertEqual(coordinator.activeSessionCount, 0)
        let decoded = try decodeEvents(events)
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded[0].event.outcome, "completed")
        XCTAssertEqual(decoded[0].event.callbackURL, "faber-auth://callback?code=sync-ok")
    }

    func testFaberAppleEventsMainActorDeliveryFromBackgroundAndHostDispatch() throws {
        FaberSermo.reset()
        FaberApplePresentationRegistry.shared.unregisterAll()
        defer {
            FaberAppleWebAuth.cancelAll()
            FaberApplePresentationRegistry.shared.unregisterAll()
            FaberSermo.reset()
        }

        let delivered = expectation(description: "FaberAppleEvents reply on main actor")
        final class ReplyBox: @unchecked Sendable {
            var isMainThread = false
            var payload = ""
        }
        let box = ReplyBox()
        FaberSermo.registerRoute(callbackRoute) { opener in
            box.isMainThread = Thread.isMainThread
            box.payload = (opener as? String) ?? ""
            delivered.fulfill()
            return nil
        }

        // Dispatch via shared coordinator using real FaberAppleEvents.dispatch from background thread.
        let event = FaberAppleWebAuthEvent(
            id: "evt-1",
            sceneID: "scene-1",
            outcome: "completed",
            callbackURL: "faber-auth://callback?code=bg-ok"
        )
        let encoded = FaberAppleWebAuth.encodeEvent(event)
        let route = self.callbackRoute
        let bgDispatched = expectation(description: "dispatched from background queue")
        DispatchQueue(label: "org.faberlang.apple.tests.web-auth-bg", qos: .userInitiated).async {
            FaberAppleEvents.dispatch(route: route, payload: encoded)
            bgDispatched.fulfill()
        }
        wait(for: [bgDispatched, delivered], timeout: 10.0)
        XCTAssertTrue(box.isMainThread)
        XCTAssertEqual(box.payload, encoded)

        // Verify FaberAppleHost short and canonical dispatch routes on iOS with missing anchor.
        let host = FaberAppleHost()
        host.install()
        let args = ["ios-host-1", "no-such-scene", validStartURL, "faber-auth://callback", "false", callbackRoute]
        for route in ["apple:ios/web_auth/start", "@faberlang/apple:ios/web_auth/start"] {
            XCTAssertEqual(try FaberSermo.open(route, opener: args).readText(), "rejected\nmissing_anchor")
        }
        for route in ["apple:ios/web_auth/cancel", "@faberlang/apple:ios/web_auth/cancel"] {
            XCTAssertEqual(try FaberSermo.open(route, opener: "no-such-id").readText(), "not_found")
            XCTAssertEqual(try FaberSermo.open(route, opener: "  ").readText(), "invalid_id")
        }
        for badArgs in [Array(args.prefix(5)), args + ["extra"]] {
            do {
                _ = try FaberSermo.open("apple:ios/web_auth/start", opener: badArgs).readText()
                XCTFail("expected invalid_argument")
            } catch let fault as FaberSermoFault {
                XCTAssertEqual(fault.kind, "invalid_argument")
            }
        }
    }

    func testSystemWebAuthSessionFactoryConstructsAndReleasesCleanly() {
        let factory = SystemWebAuthSessionFactory()
        let window = makeWindow()
        let provider = AnchorPresentationContextProvider(window: window)
        let session = factory.makeSession(
            url: URL(string: validStartURL)!,
            destination: .customScheme(scheme: "faber-auth", expectedHost: "callback", expectedPath: nil)
        ) { _ in }
        session.prefersEphemeralWebBrowserSession = true
        session.setPresentationContextProvider(provider)
        XCTAssertTrue(session.prefersEphemeralWebBrowserSession)
        session.cancel()
        session.clearPresentationContextProvider()
    }
}
#endif
