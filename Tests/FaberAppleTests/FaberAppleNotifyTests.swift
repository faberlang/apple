import XCTest
import FaberRuntime
@testable import FaberApple
#if canImport(UserNotifications)
import UserNotifications
#endif

final class FaberAppleNotifyTests: XCTestCase {
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "org.faberlang.apple.notify.tests.\(UUID().uuidString)"
        FaberSermo.reset()
        FaberAppleNotify.resetPendingLookups()
    }

    override func tearDown() {
        FaberAppleNotify.resetPendingLookups()
        FaberSermo.reset()
        if let suiteName {
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }
        suiteName = nil
        super.tearDown()
    }

    private final class PendingFetcherBox: @unchecked Sendable {
        private let lock = NSLock()
        private var completions: [@Sendable (FaberAppleNotificationStatus) -> Void] = []
        var providerCallCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return _providerCallCount
        }
        private var _providerCallCount = 0

        func recordProviderCall() {
            lock.lock()
            _providerCallCount += 1
            lock.unlock()
        }

        func append(_ completion: @escaping @Sendable (FaberAppleNotificationStatus) -> Void) {
            lock.lock()
            completions.append(completion)
            lock.unlock()
        }

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return completions.count
        }

        func completion(at index: Int) -> @Sendable (FaberAppleNotificationStatus) -> Void {
            lock.lock()
            defer { lock.unlock() }
            return completions[index]
        }
    }

    private final class DeliveryQueueBox: @unchecked Sendable {
        struct Entry: Sendable {
            let route: String
            let payload: String
            let shouldDeliver: @Sendable () -> Bool
        }

        private let lock = NSLock()
        private var queued: [Entry] = []
        private var delivered: [(route: String, payload: String)] = []

        func enqueue(
            route: String,
            payload: String,
            shouldDeliver: @escaping @Sendable () -> Bool
        ) {
            lock.lock()
            queued.append(Entry(route: route, payload: payload, shouldDeliver: shouldDeliver))
            lock.unlock()
        }

        var queuedCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return queued.count
        }

        var deliveredEntries: [(route: String, payload: String)] {
            lock.lock()
            defer { lock.unlock() }
            return delivered
        }

        func drainAll() {
            while true {
                lock.lock()
                if queued.isEmpty {
                    lock.unlock()
                    return
                }
                let entry = queued.removeFirst()
                lock.unlock()
                if entry.shouldDeliver() {
                    lock.lock()
                    delivered.append((route: entry.route, payload: entry.payload))
                    lock.unlock()
                }
            }
        }
    }

    private final class CallbackCapture: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [(payload: String, onMain: Bool)] = []

        func append(_ payload: String) {
            let onMain = Thread.isMainThread
            lock.lock()
            entries.append((payload: payload, onMain: onMain))
            lock.unlock()
        }

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return entries.count
        }

        var all: [(payload: String, onMain: Bool)] {
            lock.lock()
            defer { lock.unlock() }
            return entries
        }
    }

    private func pumpMain(until predicate: () -> Bool, timeout: TimeInterval = 2.0) {
        let deadline = Date().addingTimeInterval(timeout)
        while !predicate() && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }

    func testStatusRawValuesAndAllowedTruthTable() {
        let cases: [(FaberAppleNotificationStatus, String, Bool)] = [
            (.authorized, "authorized", true),
            (.provisional, "provisional", true),
            (.ephemeral, "ephemeral", true),
            (.denied, "denied", false),
            (.notDetermined, "not_determined", false),
            (.unavailable, "unavailable", false),
        ]
        XCTAssertEqual(FaberAppleNotificationStatus.allCases.count, cases.count)
        for (status, rawValue, expectedAllowed) in cases {
            XCTAssertEqual(status.rawValue, rawValue)
            XCTAssertEqual(status.isAllowed, expectedAllowed, "unexpected isAllowed for \(rawValue)")
        }
    }

    #if canImport(UserNotifications)
    func testMapUNAuthorizationStatusExplicitly() {
        XCTAssertEqual(FaberAppleNotify.mapAuthorizationStatus(.authorized), .authorized)
        XCTAssertEqual(FaberAppleNotify.mapAuthorizationStatus(.provisional), .provisional)
        XCTAssertEqual(FaberAppleNotify.mapAuthorizationStatus(.denied), .denied)
        XCTAssertEqual(FaberAppleNotify.mapAuthorizationStatus(.notDetermined), .notDetermined)
        #if os(iOS)
        XCTAssertEqual(FaberAppleNotify.mapAuthorizationStatus(.ephemeral), .ephemeral)
        #endif
    }
    #endif

    func testColdStartIsNonblockingFalseAndDoesNotQueryProvider() {
        let box = PendingFetcherBox()
        let sink = DeliveryQueueBox()
        let coordinator = FaberAppleNotifyCoordinator(
            settingsProvider: {
                box.recordProviderCall()
                return { completion in
                    box.append(completion)
                }
            },
            deliver: { route, payload, shouldDeliver in
                sink.enqueue(route: route, payload: payload, shouldDeliver: shouldDeliver)
            }
        )

        XCTAssertNil(coordinator.lastKnownStatus)
        XCTAssertFalse(coordinator.isAllowed())
        XCTAssertEqual(box.providerCallCount, 0)
        XCTAssertEqual(sink.queuedCount, 0)

        // Blank/whitespace callback routes are rejected synchronously without querying or delivering.
        for blank in ["", "   ", "\n\t"] {
            XCTAssertFalse(coordinator.getStatus(callbackRoute: blank))
        }
        XCTAssertEqual(box.providerCallCount, 0)
        XCTAssertEqual(sink.queuedCount, 0)
        XCTAssertEqual(coordinator.pendingCount, 0)
        XCTAssertNil(coordinator.lastKnownStatus)
    }

    func testWarmSnapshotTransitionsAcrossAllStatuses() {
        let box = PendingFetcherBox()
        let sink = DeliveryQueueBox()
        let coordinator = FaberAppleNotifyCoordinator(
            settingsProvider: {
                box.recordProviderCall()
                return { completion in
                    box.append(completion)
                }
            },
            deliver: { route, payload, shouldDeliver in
                sink.enqueue(route: route, payload: payload, shouldDeliver: shouldDeliver)
            }
        )

        let sequence: [(FaberAppleNotificationStatus, Bool)] = [
            (.notDetermined, false),
            (.authorized, true),
            (.denied, false),
            (.provisional, true),
            (.unavailable, false),
            (.ephemeral, true),
        ]

        for (index, entry) in sequence.enumerated() {
            XCTAssertTrue(coordinator.getStatus(callbackRoute: "  @test/app:status_\(index)  "))
            box.completion(at: index)(entry.0)
            sink.drainAll()

            XCTAssertEqual(coordinator.lastKnownStatus, entry.0)
            XCTAssertEqual(coordinator.isAllowed(), entry.1)
            XCTAssertEqual(coordinator.pendingCount, 0)
            XCTAssertEqual(sink.deliveredEntries.last?.route, "@test/app:status_\(index)")
            XCTAssertEqual(sink.deliveredEntries.last?.payload, entry.0.rawValue)
        }
        XCTAssertEqual(sink.deliveredEntries.count, sequence.count)
    }

    func testOverlappingDelayedRepliesPreventStaleSnapshotOverwriteAndDuplicateCallbacks() {
        let box = PendingFetcherBox()
        let sink = DeliveryQueueBox()
        let coordinator = FaberAppleNotifyCoordinator(
            settingsProvider: {
                box.recordProviderCall()
                return { completion in
                    box.append(completion)
                }
            },
            deliver: { route, payload, shouldDeliver in
                sink.enqueue(route: route, payload: payload, shouldDeliver: shouldDeliver)
            }
        )

        // Start lookup #1 (older) then lookup #2 (newer).
        XCTAssertTrue(coordinator.getStatus(callbackRoute: "@test/app:cb1"))
        XCTAssertTrue(coordinator.getStatus(callbackRoute: "@test/app:cb2"))
        XCTAssertEqual(coordinator.pendingCount, 2)
        XCTAssertFalse(coordinator.isAllowed(), "cold start snapshot remains false while pending")

        // Lookup #2 finishes FIRST with authorized.
        box.completion(at: 1)(.authorized)
        XCTAssertEqual(coordinator.lastKnownStatus, .authorized)
        XCTAssertTrue(coordinator.isAllowed())

        // Duplicate completion for lookup #2 must be ignored completely.
        box.completion(at: 1)(.denied)
        XCTAssertEqual(coordinator.lastKnownStatus, .authorized)
        XCTAssertTrue(coordinator.isAllowed())
        XCTAssertEqual(sink.queuedCount, 1)

        // Lookup #1 (older generation) finishes LATE with denied: must NOT overwrite snapshot.
        box.completion(at: 0)(.denied)
        XCTAssertEqual(coordinator.lastKnownStatus, .authorized, "stale reply must not overwrite newer snapshot")
        XCTAssertTrue(coordinator.isAllowed(), "stale reply must not flip isAllowed back to false")

        // Duplicate completion for lookup #1 must also be ignored.
        box.completion(at: 0)(.unavailable)
        XCTAssertEqual(sink.queuedCount, 2)

        sink.drainAll()
        XCTAssertEqual(sink.deliveredEntries.count, 2)
        XCTAssertEqual(sink.deliveredEntries[0].route, "@test/app:cb2")
        XCTAssertEqual(sink.deliveredEntries[0].payload, "authorized")
        XCTAssertEqual(sink.deliveredEntries[1].route, "@test/app:cb1")
        XCTAssertEqual(sink.deliveredEntries[1].payload, "denied")
        XCTAssertEqual(coordinator.pendingCount, 0)
    }

    func testAuthorizationResultSupersedesInFlightGetStatusWithoutClobberingOnError() {
        let box = PendingFetcherBox()
        let sink = DeliveryQueueBox()
        let coordinator = FaberAppleNotifyCoordinator(
            settingsProvider: {
                box.recordProviderCall()
                return { completion in
                    box.append(completion)
                }
            },
            deliver: { route, payload, shouldDeliver in
                sink.enqueue(route: route, payload: payload, shouldDeliver: shouldDeliver)
            }
        )

        XCTAssertTrue(coordinator.getStatus(callbackRoute: "@test/app:status"))
        coordinator.recordAuthorizationResult(granted: true, hadError: false)
        XCTAssertEqual(coordinator.lastKnownStatus, .authorized)
        XCTAssertTrue(coordinator.isAllowed())

        // Delayed pre-prompt status must not overwrite the newer grant.
        box.completion(at: 0)(.notDetermined)
        XCTAssertEqual(coordinator.lastKnownStatus, .authorized)
        XCTAssertTrue(coordinator.isAllowed())

        // Failed authorization request (hadError == true) must not overwrite a warm authorized snapshot.
        coordinator.recordAuthorizationResult(granted: false, hadError: true)
        XCTAssertEqual(coordinator.lastKnownStatus, .authorized)
        XCTAssertTrue(coordinator.isAllowed())

        // Clean denial (hadError == false) updates snapshot to denied.
        coordinator.recordAuthorizationResult(granted: false, hadError: false)
        XCTAssertEqual(coordinator.lastKnownStatus, .denied)
        XCTAssertFalse(coordinator.isAllowed())

        sink.drainAll()
        XCTAssertEqual(sink.deliveredEntries.count, 1)
        XCTAssertEqual(sink.deliveredEntries[0].payload, "not_determined")
    }

    func testUnavailableMissingCenterTransitionsWarmSnapshotAndRepliesOnce() {
        final class ToggleBox: @unchecked Sendable {
            private let lock = NSLock()
            var available = true
            var lastCompletion: (@Sendable (FaberAppleNotificationStatus) -> Void)?
        }

        let toggle = ToggleBox()
        let sink = DeliveryQueueBox()
        let coordinator = FaberAppleNotifyCoordinator(
            settingsProvider: {
                guard toggle.available else { return nil }
                return { completion in
                    toggle.lastCompletion = completion
                }
            },
            deliver: { route, payload, shouldDeliver in
                sink.enqueue(route: route, payload: payload, shouldDeliver: shouldDeliver)
            }
        )

        // Warm snapshot to authorized first.
        XCTAssertTrue(coordinator.getStatus(callbackRoute: "@test/app:warm"))
        toggle.lastCompletion?(.authorized)
        sink.drainAll()
        XCTAssertTrue(coordinator.isAllowed())

        // Center disappears / becomes unbundled: still returns true and delivers one "unavailable" reply.
        toggle.available = false
        XCTAssertTrue(coordinator.getStatus(callbackRoute: "@test/app:gone"))
        sink.drainAll()

        XCTAssertEqual(coordinator.lastKnownStatus, .unavailable)
        XCTAssertFalse(coordinator.isAllowed())
        XCTAssertEqual(coordinator.pendingCount, 0)
        XCTAssertEqual(sink.deliveredEntries.count, 2)
        XCTAssertEqual(sink.deliveredEntries[1].route, "@test/app:gone")
        XCTAssertEqual(sink.deliveredEntries[1].payload, "unavailable")
    }

    func testTeardownDropsInFlightAndQueuedLateEvents() {
        let box = PendingFetcherBox()
        let sink = DeliveryQueueBox()
        let coordinator = FaberAppleNotifyCoordinator(
            settingsProvider: {
                box.recordProviderCall()
                return { completion in
                    box.append(completion)
                }
            },
            deliver: { route, payload, shouldDeliver in
                sink.enqueue(route: route, payload: payload, shouldDeliver: shouldDeliver)
            }
        )

        // Lookup #1 completes into the delivery queue; lookup #2 stays in-flight.
        XCTAssertTrue(coordinator.getStatus(callbackRoute: "@test/app:queued"))
        XCTAssertTrue(coordinator.getStatus(callbackRoute: "@test/app:inflight"))
        box.completion(at: 0)(.authorized)
        XCTAssertEqual(sink.queuedCount, 1)
        XCTAssertEqual(coordinator.lastKnownStatus, .authorized)

        // Teardown occurs before main-actor drains queued #1 and before in-flight #2 completes.
        coordinator.reset()
        XCTAssertNil(coordinator.lastKnownStatus)
        XCTAssertFalse(coordinator.isAllowed())
        XCTAssertEqual(coordinator.pendingCount, 0)

        // Late completion for in-flight #2 must not update snapshot or enqueue delivery.
        box.completion(at: 1)(.provisional)
        XCTAssertNil(coordinator.lastKnownStatus)
        XCTAssertFalse(coordinator.isAllowed())
        XCTAssertEqual(sink.queuedCount, 1)

        // Draining already-queued #1 must drop the late event.
        sink.drainAll()
        XCTAssertTrue(sink.deliveredEntries.isEmpty)
        XCTAssertNil(coordinator.lastKnownStatus)
    }

    func testRealFaberAppleEventsDeliveryRunsOnMainActorWithoutBlocking() {
        let gate = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        let worker = DispatchQueue(label: "org.faberlang.apple.notify.test.worker")
        let coordinator = FaberAppleNotifyCoordinator(
            settingsProvider: {
                { completion in
                    worker.async {
                        entered.signal()
                        gate.wait()
                        completion(.provisional)
                    }
                }
            }
        )

        let cap = CallbackCapture()
        FaberSermo.registerRoute("@test/app:notify_main") { opener in
            cap.append((opener as? String) ?? "")
            return nil
        }

        XCTAssertTrue(coordinator.getStatus(callbackRoute: "@test/app:notify_main"))
        XCTAssertEqual(entered.wait(timeout: .now() + .seconds(2)), .success)

        // Main thread remains responsive while the lookup is delayed in the background.
        var mainTickRan = false
        DispatchQueue.main.async {
            mainTickRan = true
        }
        pumpMain(until: { mainTickRan })
        XCTAssertTrue(mainTickRan)
        XCTAssertEqual(cap.count, 0)
        XCTAssertEqual(coordinator.pendingCount, 1)
        XCTAssertFalse(coordinator.isAllowed(), "must return cold snapshot without waiting")

        gate.signal()
        pumpMain(until: { cap.count == 1 })
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03))

        XCTAssertEqual(cap.count, 1)
        XCTAssertTrue(cap.all[0].onMain)
        XCTAssertEqual(cap.all[0].payload, "provisional")
        XCTAssertEqual(coordinator.lastKnownStatus, .provisional)
        XCTAssertTrue(coordinator.isAllowed())
        XCTAssertEqual(coordinator.pendingCount, 0)
    }

    func testRealFaberAppleEventsDropsLateCallbackOnReset() {
        let gate = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        let worker = DispatchQueue(label: "org.faberlang.apple.notify.test.late")
        let coordinator = FaberAppleNotifyCoordinator(
            settingsProvider: {
                { completion in
                    worker.async {
                        entered.signal()
                        gate.wait()
                        completion(.authorized)
                    }
                }
            }
        )

        let cap = CallbackCapture()
        FaberSermo.registerRoute("@test/app:notify_late") { opener in
            cap.append((opener as? String) ?? "")
            return nil
        }

        XCTAssertTrue(coordinator.getStatus(callbackRoute: "@test/app:notify_late"))
        XCTAssertEqual(entered.wait(timeout: .now() + .seconds(2)), .success)
        coordinator.reset()
        gate.signal()
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.08))

        XCTAssertEqual(cap.count, 0)
        XCTAssertNil(coordinator.lastKnownStatus)
    }

    func testHostDispatchShortAndCanonicalMalformedAndNoHost() throws {
        // Without a host installed, direct Sermo open fails closed.
        do {
            _ = try FaberSermo.open("apple:notify/get_status", opener: "@test/app:cb").readBool()
            XCTFail("expected unavailable fault with no host installed")
        } catch let fault as FaberSermoFault {
            XCTAssertEqual(fault.kind, "unavailable")
        }

        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()
        let cap = CallbackCapture()
        FaberSermo.registerRoute("@test/app:notify_host_cb") { opener in
            cap.append((opener as? String) ?? "")
            return nil
        }

        for route in ["apple:notify/get_status", "@faberlang/apple:notify/get_status"] {
            do {
                _ = try FaberSermo.open(route, opener: 123).readBool()
                XCTFail("expected wrong_type fault for \(route)")
            } catch let fault as FaberSermoFault {
                XCTAssertEqual(fault.kind, "wrong_type")
            }

            XCTAssertFalse(try FaberSermo.open(route, opener: "   ").readBool())
            XCTAssertTrue(try FaberSermo.open(route, opener: "@test/app:notify_host_cb").readBool())
        }

        pumpMain(until: { cap.count == 2 })
        XCTAssertEqual(cap.count, 2)
        XCTAssertTrue(cap.all.allSatisfy(\.onMain))
        XCTAssertEqual(cap.all.map(\.payload), ["unavailable", "unavailable"])

        // Existing post and remove routes remain safe and non-crashing when unbundled.
        let posted = try FaberSermo.open(
            "@faberlang/apple:notify/post",
            opener: ["id-1", "Title", "Body", "payload-1", "@test/app:notify_action"]
        ).readBool()
        XCTAssertFalse(posted)
        try FaberSermo.open("@faberlang/apple:notify/remove", opener: "id-1").readVoid()
    }
}
