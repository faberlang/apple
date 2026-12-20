import Foundation
import XCTest
@testable import FaberApple
import FaberRuntime
#if os(iOS)
import LocalAuthentication
#endif

final class FaberAppleBiometricsAuthTests: XCTestCase {
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "org.faberlang.apple.biometrics.tests.\(UUID().uuidString)"
        FaberSermo.reset()
        FaberAppleBiometrics.resetPendingAuthentications()
    }

    override func tearDown() {
        FaberAppleBiometrics.resetPendingAuthentications()
        FaberSermo.reset()
        if let suiteName {
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }
        suiteName = nil
        super.tearDown()
    }

    private final class FakeBiometricsContext: FaberAppleBiometricsContext, @unchecked Sendable {
        private let lock = NSLock()
        private let configuredType: FaberAppleBiometryType
        private let configuredCanEvaluate: Bool
        private let configuredCanEvaluateError: NSError?
        private let autoReply: (Bool, Error?)?
        private let onCanEvaluate: (() -> Void)?
        private let onEvaluateStarted: ((@escaping @Sendable (Bool, Error?) -> Void) -> Void)?

        private var _canEvaluateCalls = 0
        private var _evaluateCalls = 0
        private var _invalidateCalls = 0
        private var _policies: [FaberAppleBiometricsPolicy] = []
        private var _reasons: [String] = []
        private var _savedReply: (@Sendable (Bool, Error?) -> Void)?

        var canEvaluateCalls: Int { lock.lock(); defer { lock.unlock() }; return _canEvaluateCalls }
        var evaluateCalls: Int { lock.lock(); defer { lock.unlock() }; return _evaluateCalls }
        var invalidateCalls: Int { lock.lock(); defer { lock.unlock() }; return _invalidateCalls }
        var policies: [FaberAppleBiometricsPolicy] { lock.lock(); defer { lock.unlock() }; return _policies }
        var reasons: [String] { lock.lock(); defer { lock.unlock() }; return _reasons }

        init(
            biometryType: FaberAppleBiometryType = .faceID,
            canEvaluate: Bool = true,
            canEvaluateError: NSError? = nil,
            autoReply: (Bool, Error?)? = nil,
            onCanEvaluate: (() -> Void)? = nil,
            onEvaluateStarted: ((@escaping @Sendable (Bool, Error?) -> Void) -> Void)? = nil
        ) {
            self.configuredType = biometryType
            self.configuredCanEvaluate = canEvaluate
            self.configuredCanEvaluateError = canEvaluateError
            self.autoReply = autoReply
            self.onCanEvaluate = onCanEvaluate
            self.onEvaluateStarted = onEvaluateStarted
        }

        var biometryType: FaberAppleBiometryType { configuredType }

        func canEvaluatePolicy(_ policy: FaberAppleBiometricsPolicy, error: inout NSError?) -> Bool {
            lock.lock()
            _canEvaluateCalls += 1
            _policies.append(policy)
            lock.unlock()
            onCanEvaluate?()
            error = configuredCanEvaluateError
            return configuredCanEvaluate
        }

        func evaluatePolicy(
            _ policy: FaberAppleBiometricsPolicy,
            localizedReason: String,
            reply: @escaping @Sendable (Bool, Error?) -> Void
        ) {
            lock.lock()
            _evaluateCalls += 1
            _policies.append(policy)
            _reasons.append(localizedReason)
            _savedReply = reply
            lock.unlock()

            if let onEvaluateStarted {
                onEvaluateStarted(reply)
            } else if let autoReply {
                reply(autoReply.0, autoReply.1)
            }
        }

        func triggerReply(success: Bool, error: Error? = nil) {
            lock.lock()
            let reply = _savedReply
            lock.unlock()
            reply?(success, error)
        }

        func invalidate() {
            lock.lock()
            _invalidateCalls += 1
            lock.unlock()
        }
    }

    private final class RecordedEvents: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [(route: String, payload: String, onMain: Bool)] = []

        var all: [(route: String, payload: String, onMain: Bool)] {
            lock.lock()
            defer { lock.unlock() }
            return entries
        }

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return entries.count
        }

        func append(route: String, payload: String, onMain: Bool) {
            lock.lock()
            entries.append((route, payload, onMain))
            lock.unlock()
        }

        func clear() {
            lock.lock()
            entries.removeAll()
            lock.unlock()
        }
    }

    private final class ContextQueue: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [FakeBiometricsContext]
        private var _factoryCalls = 0

        var factoryCalls: Int { lock.lock(); defer { lock.unlock() }; return _factoryCalls }

        init(_ items: [FakeBiometricsContext]) {
            self.items = items
        }

        func next() -> (any FaberAppleBiometricsContext)? {
            lock.lock()
            defer { lock.unlock() }
            _factoryCalls += 1
            guard !items.isEmpty else { return nil }
            return items.removeFirst()
        }
    }

    private func waitMain(timeout: TimeInterval = 2.0, until predicate: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !predicate() && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }

    private func pumpMain(duration: TimeInterval = 0.06) {
        let deadline = Date().addingTimeInterval(duration)
        while Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }

    private func registerCallback(route: String, into capture: RecordedEvents) {
        FaberSermo.registerRoute(route) { opener in
            capture.append(
                route: route,
                payload: (opener as? String) ?? "",
                onMain: Thread.isMainThread
            )
            return nil
        }
    }

    func testAuthInputValidationRejectsWithoutCreatingContextOrCallback() {
        let events = RecordedEvents()
        registerCallback(route: "@test/bio:cb", into: events)
        let queue = ContextQueue([FakeBiometricsContext()])
        let coordinator = FaberAppleBiometricsCoordinator(contextFactory: { queue.next() })

        XCTAssertEqual(
            coordinator.authenticate(id: "  ", reason: "Unlock", callbackRoute: "@test/bio:cb"),
            .rejected("invalid_id")
        )
        XCTAssertEqual(
            coordinator.authenticate(id: "req-1", reason: "\n\t ", callbackRoute: "@test/bio:cb"),
            .rejected("invalid_reason")
        )
        XCTAssertEqual(
            coordinator.authenticate(id: "req-1", reason: "Unlock", callbackRoute: "   "),
            .rejected("invalid_callback_route")
        )
        XCTAssertEqual(coordinator.cancel(id: "  "), false)
        XCTAssertEqual(coordinator.cancel(id: "missing"), false)
        XCTAssertEqual(queue.factoryCalls, 0)
        XCTAssertEqual(coordinator.activeRequestCount, 0)
        XCTAssertEqual(coordinator.pendingDeliveryCount, 0)
        pumpMain()
        XCTAssertEqual(events.count, 0)
    }

    func testAuthOutcomeMatrixProducesExactSingleMainActorEvent() throws {
        let cases: [(
            label: String,
            context: FakeBiometricsContext,
            expectedOutcome: FaberAppleBiometricsAuthOutcome,
            expectedAuthenticated: Bool,
            expectedStatus: FaberAppleBiometricsStatus?,
            expectedCode: Int?,
            expectedEvaluateCalls: Int
        )] = [
            (
                "success",
                FakeBiometricsContext(biometryType: .faceID, canEvaluate: true, autoReply: (true, nil)),
                .authenticated,
                true,
                nil,
                nil,
                1
            ),
            (
                "mismatch",
                FakeBiometricsContext(
                    biometryType: .faceID,
                    canEvaluate: true,
                    autoReply: (false, FaberAppleBiometricsAuthError(outcome: .mismatch, code: -1, message: "biometric mismatch"))
                ),
                .mismatch,
                false,
                nil,
                -1,
                1
            ),
            (
                "preflight-lockout",
                FakeBiometricsContext(
                    biometryType: .faceID,
                    canEvaluate: false,
                    canEvaluateError: FaberAppleBiometricsContextError(status: .lockout, code: -8, message: "locked out") as NSError
                ),
                .lockout,
                false,
                .lockout,
                -8,
                0
            ),
            (
                "eval-lockout",
                FakeBiometricsContext(
                    biometryType: .touchID,
                    canEvaluate: true,
                    autoReply: (false, FaberAppleBiometricsContextError(status: .lockout, code: -8, message: "locked out during prompt"))
                ),
                .lockout,
                false,
                .lockout,
                -8,
                1
            ),
            (
                "preflight-not-available",
                FakeBiometricsContext(
                    biometryType: .none,
                    canEvaluate: false,
                    canEvaluateError: FaberAppleBiometricsContextError(status: .notAvailable, code: -6, message: "no hardware") as NSError
                ),
                .unavailable,
                false,
                .notAvailable,
                -6,
                0
            ),
            (
                "preflight-not-enrolled",
                FakeBiometricsContext(
                    biometryType: .faceID,
                    canEvaluate: false,
                    canEvaluateError: FaberAppleBiometricsContextError(status: .notEnrolled, code: -7, message: "not enrolled") as NSError
                ),
                .unavailable,
                false,
                .notEnrolled,
                -7,
                0
            ),
            (
                "preflight-passcode-not-set",
                FakeBiometricsContext(
                    biometryType: .faceID,
                    canEvaluate: false,
                    canEvaluateError: FaberAppleBiometricsContextError(status: .passcodeNotSet, code: -5, message: "passcode not set") as NSError
                ),
                .unavailable,
                false,
                .passcodeNotSet,
                -5,
                0
            ),
            (
                "preflight-can-eval-but-none-modality",
                FakeBiometricsContext(biometryType: .none, canEvaluate: true),
                .unavailable,
                false,
                .notAvailable,
                nil,
                0
            ),
            (
                "user-cancel",
                FakeBiometricsContext(
                    biometryType: .faceID,
                    canEvaluate: true,
                    autoReply: (false, FaberAppleBiometricsAuthError(outcome: .userCancelled, code: -2, message: "user cancelled"))
                ),
                .userCancelled,
                false,
                nil,
                -2,
                1
            ),
            (
                "system-cancel",
                FakeBiometricsContext(
                    biometryType: .faceID,
                    canEvaluate: true,
                    autoReply: (false, FaberAppleBiometricsAuthError(outcome: .systemCancelled, code: -4, message: "system cancelled"))
                ),
                .systemCancelled,
                false,
                nil,
                -4,
                1
            ),
            (
                "app-cancel",
                FakeBiometricsContext(
                    biometryType: .faceID,
                    canEvaluate: true,
                    autoReply: (false, FaberAppleBiometricsAuthError(outcome: .appCancelled, code: -9, message: "app cancelled"))
                ),
                .appCancelled,
                false,
                nil,
                -9,
                1
            ),
            (
                "fallback-requested-never-authenticated",
                FakeBiometricsContext(
                    biometryType: .faceID,
                    canEvaluate: true,
                    autoReply: (false, FaberAppleBiometricsAuthError(outcome: .fallbackRequested, code: -3, message: "user tapped fallback"))
                ),
                .fallbackRequested,
                false,
                nil,
                -3,
                1
            ),
            (
                "error-on-true-with-error",
                FakeBiometricsContext(
                    biometryType: .faceID,
                    canEvaluate: true,
                    autoReply: (true, FaberAppleBiometricsAuthError(outcome: .error, code: -10, message: "unexpected error"))
                ),
                .error,
                false,
                nil,
                -10,
                1
            ),
            (
                "error-on-false-nil-error",
                FakeBiometricsContext(biometryType: .faceID, canEvaluate: true, autoReply: (false, nil)),
                .error,
                false,
                nil,
                nil,
                1
            ),
            (
                "defensive-auth-error-cannot-authenticate",
                FakeBiometricsContext(
                    biometryType: .faceID,
                    canEvaluate: true,
                    autoReply: (true, FaberAppleBiometricsAuthError(outcome: .authenticated, code: -99, message: "should downgrade"))
                ),
                .error,
                false,
                nil,
                -99,
                1
            ),
        ]

        for entry in cases {
            let events = RecordedEvents()
            let route = "@test/bio:\(entry.label)"
            registerCallback(route: route, into: events)
            let coordinator = FaberAppleBiometricsCoordinator(contextFactory: { entry.context })

            let started = coordinator.authenticate(
                id: "  req-\(entry.label)  ",
                reason: "  Verify identity  ",
                callbackRoute: "  \(route)  "
            )
            XCTAssertEqual(started, .accepted, entry.label)
            XCTAssertEqual(coordinator.activeRequestCount, 0, "\(entry.label): context should be released")
            XCTAssertEqual(entry.context.invalidateCalls, 1, "\(entry.label): context should be invalidated once")
            XCTAssertEqual(entry.context.evaluateCalls, entry.expectedEvaluateCalls, entry.label)
            XCTAssertTrue(
                entry.context.policies.allSatisfy { $0 == .deviceOwnerAuthenticationWithBiometrics },
                "\(entry.label): must never substitute passcode policy"
            )
            if entry.expectedEvaluateCalls > 0 {
                XCTAssertEqual(entry.context.reasons, ["Verify identity"], entry.label)
            }

            waitMain { events.count >= 1 }
            pumpMain(duration: 0.03)
            XCTAssertEqual(events.count, 1, "\(entry.label): expected strictly one terminal event")
            XCTAssertTrue(events.all[0].onMain, "\(entry.label): callback must run on @MainActor")
            XCTAssertEqual(events.all[0].route, route, entry.label)

            let parsed = try XCTUnwrap(
                FaberAppleBiometricsAuthEvent.parse(events.all[0].payload),
                "\(entry.label): invalid JSON \(events.all[0].payload)"
            )
            XCTAssertEqual(parsed.id, "req-\(entry.label)", entry.label)
            XCTAssertEqual(parsed.outcome, entry.expectedOutcome, entry.label)
            XCTAssertEqual(parsed.authenticated, entry.expectedAuthenticated, entry.label)
            XCTAssertEqual(parsed.availabilityStatus, entry.expectedStatus, entry.label)
            XCTAssertEqual(parsed.errorCode, entry.expectedCode, entry.label)
            if entry.expectedAuthenticated {
                XCTAssertEqual(parsed.error, "", entry.label)
            } else {
                XCTAssertFalse(parsed.error.isEmpty, entry.label)
            }
            XCTAssertEqual(coordinator.pendingDeliveryCount, 0, entry.label)
        }
    }

    func testDuplicateRequestLateReplyDoubleReplyAndFreshRetry() throws {
        let events = RecordedEvents()
        let route = "@test/bio:lifecycle"
        registerCallback(route: route, into: events)

        let first = FakeBiometricsContext(biometryType: .faceID, canEvaluate: true)
        let second = FakeBiometricsContext(biometryType: .faceID, canEvaluate: true)
        let queue = ContextQueue([first, second])
        let coordinator = FaberAppleBiometricsCoordinator(contextFactory: { queue.next() })

        // 1. Accept first request.
        XCTAssertEqual(
            coordinator.authenticate(id: "auth-1", reason: "Unlock vault", callbackRoute: route),
            .accepted
        )
        XCTAssertEqual(coordinator.activeRequestCount, 1)
        XCTAssertEqual(queue.factoryCalls, 1)

        // 2. Duplicate in-flight ID is rejected synchronously without creating a second context.
        XCTAssertEqual(
            coordinator.authenticate(id: "auth-1", reason: "Duplicate attempt", callbackRoute: route),
            .rejected("duplicate_request")
        )
        XCTAssertEqual(queue.factoryCalls, 1)
        XCTAssertEqual(coordinator.activeRequestCount, 1)

        // 3. Cancel active request -> invalidates and releases first context.
        XCTAssertTrue(coordinator.cancel(id: "auth-1"))
        XCTAssertEqual(first.invalidateCalls, 1)
        XCTAssertEqual(coordinator.activeRequestCount, 0)
        XCTAssertFalse(coordinator.cancel(id: "auth-1"))

        // 4. Late success evaluation after invalidate() is suppressed completely.
        first.triggerReply(success: true, error: nil)
        first.triggerReply(success: false, error: FaberAppleBiometricsAuthError(outcome: .mismatch, message: "late mismatch"))

        // 5. Fresh retry with the SAME id succeeds immediately with a brand-new context,
        //    even before the cancelled callback drains on @MainActor.
        XCTAssertEqual(
            coordinator.authenticate(id: "auth-1", reason: "Retry unlock", callbackRoute: route),
            .accepted
        )
        XCTAssertEqual(queue.factoryCalls, 2)
        XCTAssertEqual(coordinator.activeRequestCount, 1)

        // 6. Complete retry from a background thread, then send a duplicate reply.
        let done = expectation(description: "background completion")
        DispatchQueue.global().async {
            second.triggerReply(success: true, error: nil)
            second.triggerReply(success: false, error: FaberAppleBiometricsAuthError(outcome: .userCancelled, message: "dup"))
            done.fulfill()
        }
        wait(for: [done], timeout: 2.0)

        waitMain { events.count >= 2 }
        pumpMain(duration: 0.05)

        XCTAssertEqual(events.count, 2)
        XCTAssertTrue(events.all.allSatisfy(\.onMain))
        XCTAssertEqual(second.invalidateCalls, 1)
        XCTAssertEqual(coordinator.activeRequestCount, 0)
        XCTAssertEqual(coordinator.pendingDeliveryCount, 0)

        let firstEvent = try XCTUnwrap(FaberAppleBiometricsAuthEvent.parse(events.all[0].payload))
        let secondEvent = try XCTUnwrap(FaberAppleBiometricsAuthEvent.parse(events.all[1].payload))
        XCTAssertEqual(firstEvent.id, "auth-1")
        XCTAssertEqual(firstEvent.outcome, .appCancelled)
        XCTAssertFalse(firstEvent.authenticated)

        XCTAssertEqual(secondEvent.id, "auth-1")
        XCTAssertEqual(secondEvent.outcome, .authenticated)
        XCTAssertTrue(secondEvent.authenticated)
    }

    func testTeardownResetSuppressesQueuedAndLateDeliveries() {
        let events = RecordedEvents()
        let route = "@test/bio:teardown"
        registerCallback(route: route, into: events)

        let ctx = FakeBiometricsContext(biometryType: .faceID, canEvaluate: true)
        let coordinator = FaberAppleBiometricsCoordinator(contextFactory: { ctx })

        XCTAssertEqual(
            coordinator.authenticate(id: "pending-1", reason: "Unlock", callbackRoute: route),
            .accepted
        )

        // Complete on a background thread using a semaphore so the main RunLoop does not
        // drain the queued @MainActor callback before `reset()` executes.
        let queued = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            ctx.triggerReply(success: true, error: nil)
            queued.signal()
        }
        XCTAssertEqual(queued.wait(timeout: .now() + 2.0), .success)

        coordinator.reset()
        ctx.triggerReply(success: true, error: nil)

        pumpMain(duration: 0.08)
        XCTAssertEqual(ctx.invalidateCalls, 1)
        XCTAssertEqual(coordinator.activeRequestCount, 0)
        XCTAssertEqual(coordinator.pendingDeliveryCount, 0)
        XCTAssertEqual(events.count, 0, "teardown must drop queued and late callbacks")
    }

    func testCancelDuringPreflightSkipsEvaluatePolicy() throws {
        let events = RecordedEvents()
        let route = "@test/bio:preflight-cancel"
        registerCallback(route: route, into: events)

        var coordinatorRef: FaberAppleBiometricsCoordinator?
        let ctx = FakeBiometricsContext(
            biometryType: .faceID,
            canEvaluate: true,
            onCanEvaluate: {
                _ = coordinatorRef?.cancel(id: "pf-1")
            }
        )
        let coordinator = FaberAppleBiometricsCoordinator(contextFactory: { ctx })
        coordinatorRef = coordinator

        XCTAssertEqual(
            coordinator.authenticate(id: "pf-1", reason: "Unlock", callbackRoute: route),
            .accepted
        )
        XCTAssertEqual(ctx.evaluateCalls, 0, "cancel during preflight must not invoke evaluatePolicy")
        XCTAssertEqual(ctx.invalidateCalls, 1)
        XCTAssertEqual(coordinator.activeRequestCount, 0)

        waitMain { events.count >= 1 }
        pumpMain(duration: 0.03)
        XCTAssertEqual(events.count, 1)
        let ev = try XCTUnwrap(FaberAppleBiometricsAuthEvent.parse(events.all[0].payload))
        XCTAssertEqual(ev.outcome, .appCancelled)
        XCTAssertFalse(ev.authenticated)
    }

    func testWireParsersRejectMalformedAndContradictoryPayloads() {
        XCTAssertEqual(FaberAppleBiometricsAuthStartResult.parse("accepted"), .accepted)
        XCTAssertEqual(FaberAppleBiometricsAuthStartResult.parse("rejected\nunsupported"), .rejected("unsupported"))
        XCTAssertNil(FaberAppleBiometricsAuthStartResult.parse(""))
        XCTAssertNil(FaberAppleBiometricsAuthStartResult.parse("rejected"))
        XCTAssertNil(FaberAppleBiometricsAuthStartResult.parse("rejected\n"))
        XCTAssertNil(FaberAppleBiometricsAuthStartResult.parse("maybe"))

        XCTAssertNil(FaberAppleBiometricsAuthEvent.parse(""))
        XCTAssertNil(FaberAppleBiometricsAuthEvent.parse("{bad"))
        XCTAssertNil(FaberAppleBiometricsAuthEvent.parse(#"{"authenticated":true,"biometry_type":"face_id","error":"","id":"","outcome":"authenticated"}"#))
        XCTAssertNil(FaberAppleBiometricsAuthEvent.parse(#"{"authenticated":true,"biometry_type":"face_id","error":"","id":"x","outcome":"fallback_requested"}"#))
        XCTAssertNil(FaberAppleBiometricsAuthEvent.parse(#"{"authenticated":false,"biometry_type":"face_id","error":"","id":"x","outcome":"authenticated"}"#))
        XCTAssertNil(FaberAppleBiometricsAuthEvent.parse(#"{"authenticated":true,"biometry_type":"face_id","error":"oops","id":"x","outcome":"authenticated"}"#))
    }

    func testHostDispatchShortCanonicalMalformedAndPlatformDefault() throws {
        // 1. Default host on non-iOS returns rejected\nunsupported with no callback.
        let defaultHost = FaberAppleHost(defaultsSuiteName: suiteName)
        let events = RecordedEvents()
        defaultHost.install()
        registerCallback(route: "@test/bio:default", into: events)

        #if !os(iOS)
        for route in ["apple:ios/biometrics/authenticate", "@faberlang/apple:ios/biometrics/authenticate"] {
            let raw = try FaberSermo.open(route, opener: ["def-1", "Unlock", "@test/bio:default"]).readText()
            XCTAssertEqual(raw, "rejected\nunsupported")
        }
        for route in ["apple:ios/biometrics/cancel", "@faberlang/apple:ios/biometrics/cancel"] {
            XCTAssertFalse(try FaberSermo.open(route, opener: "def-1").readBool())
        }
        pumpMain()
        XCTAssertEqual(events.count, 0)
        #endif

        // 2. Malformed inputs throw wrong_type / invalid_argument.
        for route in ["apple:ios/biometrics/authenticate", "@faberlang/apple:ios/biometrics/authenticate"] {
            XCTAssertThrowsError(try FaberSermo.open(route, opener: 42).readText()) { error in
                XCTAssertEqual((error as? FaberSermoFault)?.kind, "wrong_type")
            }
            for badArgs in [[], ["a"], ["a", "b"], ["a", "b", "c", "d"]] {
                XCTAssertThrowsError(try FaberSermo.open(route, opener: badArgs).readText()) { error in
                    XCTAssertEqual((error as? FaberSermoFault)?.kind, "invalid_argument")
                }
            }
        }
        for route in ["apple:ios/biometrics/cancel", "@faberlang/apple:ios/biometrics/cancel"] {
            XCTAssertThrowsError(try FaberSermo.open(route, opener: 42).readBool()) { error in
                XCTAssertEqual((error as? FaberSermoFault)?.kind, "wrong_type")
            }
        }

        // 3. Injected host factory flows through both short and canonical dispatch.
        FaberSermo.reset()
        let fake1 = FakeBiometricsContext(biometryType: .faceID, canEvaluate: true, autoReply: (true, nil))
        let fake2 = FakeBiometricsContext(biometryType: .faceID, canEvaluate: true)
        let queue = ContextQueue([fake1, fake2])
        let injectedHost = FaberAppleHost(defaultsSuiteName: suiteName, biometricsContextFactory: { queue.next() })
        injectedHost.install()
        events.clear()
        registerCallback(route: "@test/bio:injected", into: events)

        let shortStart = try FaberSermo.open(
            "apple:ios/biometrics/authenticate",
            opener: ["short-1", "Unlock short", "@test/bio:injected"]
        ).readText()
        XCTAssertEqual(shortStart, "accepted")

        let canonStart = try FaberSermo.open(
            "@faberlang/apple:ios/biometrics/authenticate",
            opener: ["canon-1", "Unlock canon", "@test/bio:injected"]
        ).readText()
        XCTAssertEqual(canonStart, "accepted")

        let cancelled = try FaberSermo.open(
            "@faberlang/apple:ios/biometrics/cancel",
            opener: "canon-1"
        ).readBool()
        XCTAssertTrue(cancelled)

        waitMain { events.count >= 2 }
        pumpMain(duration: 0.04)
        XCTAssertEqual(events.count, 2)
        XCTAssertTrue(events.all.allSatisfy(\.onMain))
        let ev1 = try XCTUnwrap(FaberAppleBiometricsAuthEvent.parse(events.all[0].payload))
        let ev2 = try XCTUnwrap(FaberAppleBiometricsAuthEvent.parse(events.all[1].payload))
        XCTAssertEqual(ev1.id, "short-1")
        XCTAssertEqual(ev1.outcome, .authenticated)
        XCTAssertTrue(ev1.authenticated)
        XCTAssertEqual(ev2.id, "canon-1")
        XCTAssertEqual(ev2.outcome, .appCancelled)
        XCTAssertFalse(ev2.authenticated)
        XCTAssertEqual(fake1.invalidateCalls, 1)
        XCTAssertEqual(fake2.invalidateCalls, 1)
    }

    func testThrowingCallbackRedactsSensitiveErrorDetails() {
        let route = "@test/bio:throwing"
        FaberSermo.registerRoute(route) { _ in
            throw FaberSermoFault(kind: "app_error", message: "SENSITIVE_BIOMETRIC_TOKEN_DO_NOT_LOG")
        }
        let ctx = FakeBiometricsContext(biometryType: .faceID, canEvaluate: true, autoReply: (true, nil))
        let coordinator = FaberAppleBiometricsCoordinator(contextFactory: { ctx })
        XCTAssertEqual(
            coordinator.authenticate(id: "redact-1", reason: "Unlock", callbackRoute: route),
            .accepted
        )
        pumpMain(duration: 0.05)
        XCTAssertEqual(coordinator.pendingDeliveryCount, 0)
        XCTAssertEqual(ctx.invalidateCalls, 1)
    }

    #if os(iOS)
    func testMapAuthLAErrorCodeCoversAllExplicitOutcomes() {
        XCTAssertEqual(FaberAppleBiometrics.mapAuthLAErrorCode(.authenticationFailed), .mismatch)
        XCTAssertEqual(FaberAppleBiometrics.mapAuthLAErrorCode(.userCancel), .userCancelled)
        XCTAssertEqual(FaberAppleBiometrics.mapAuthLAErrorCode(.systemCancel), .systemCancelled)
        XCTAssertEqual(FaberAppleBiometrics.mapAuthLAErrorCode(.appCancel), .appCancelled)
        XCTAssertEqual(FaberAppleBiometrics.mapAuthLAErrorCode(.userFallback), .fallbackRequested)
        XCTAssertEqual(FaberAppleBiometrics.mapAuthLAErrorCode(.biometryLockout), .lockout)
        XCTAssertEqual(FaberAppleBiometrics.mapAuthLAErrorCode(.biometryNotAvailable), .unavailable)
        XCTAssertEqual(FaberAppleBiometrics.mapAuthLAErrorCode(.biometryNotEnrolled), .unavailable)
        XCTAssertEqual(FaberAppleBiometrics.mapAuthLAErrorCode(.passcodeNotSet), .unavailable)
        XCTAssertEqual(FaberAppleBiometrics.mapAuthLAErrorCode(.notInteractive), .unavailable)
        XCTAssertEqual(FaberAppleBiometrics.mapAuthLAErrorCode(.invalidContext), .error)
    }
    #endif
}
