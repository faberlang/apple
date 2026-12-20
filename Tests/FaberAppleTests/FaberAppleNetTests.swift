import XCTest
import FaberRuntime
@testable import FaberApple
#if canImport(Network)
import Network
#endif

final class FaberAppleNetTests: XCTestCase {
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "org.faberlang.apple.net.tests.\(UUID().uuidString)"
        FaberSermo.reset()
        FaberAppleNet.reset()
    }

    override func tearDown() {
        FaberAppleNet.reset()
        FaberSermo.reset()
        if let suiteName {
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }
        suiteName = nil
        super.tearDown()
    }

    // MARK: - Deterministic Fakes

    private final class FakeMonitor: FaberAppleNetMonitoring, @unchecked Sendable {
        let id: Int
        var emitOnStart: FaberAppleNetPathSnapshot?

        private let lock = NSLock()
        private var _startCount = 0
        private var _cancelCount = 0
        private var handler: (@Sendable (FaberAppleNetPathSnapshot) -> Void)?

        init(id: Int, emitOnStart: FaberAppleNetPathSnapshot? = nil) {
            self.id = id
            self.emitOnStart = emitOnStart
        }

        var startCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return _startCount
        }

        var cancelCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return _cancelCount
        }

        func start(
            queue: DispatchQueue,
            handler: @escaping @Sendable (FaberAppleNetPathSnapshot) -> Void
        ) {
            lock.lock()
            _startCount += 1
            self.handler = handler
            let immediate = emitOnStart
            lock.unlock()
            if let immediate {
                handler(immediate)
            }
        }

        func cancel() {
            lock.lock()
            _cancelCount += 1
            lock.unlock()
            // Intentionally retain handler so tests can simulate late updates after cancel().
        }

        func emit(_ snapshot: FaberAppleNetPathSnapshot) {
            lock.lock()
            let currentHandler = handler
            lock.unlock()
            currentHandler?(snapshot)
        }
    }

    private final class FakeMonitorProvider: @unchecked Sendable {
        private let lock = NSLock()
        private var monitors: [FakeMonitor] = []
        private var _providerCalls = 0
        private var available = true
        private var nextImmediate: FaberAppleNetPathSnapshot?

        var providerCalls: Int {
            lock.lock()
            defer { lock.unlock() }
            return _providerCalls
        }

        var created: [FakeMonitor] {
            lock.lock()
            defer { lock.unlock() }
            return monitors
        }

        func setAvailable(_ value: Bool) {
            lock.lock()
            available = value
            lock.unlock()
        }

        func setNextImmediate(_ snapshot: FaberAppleNetPathSnapshot?) {
            lock.lock()
            nextImmediate = snapshot
            lock.unlock()
        }

        func make() -> (any FaberAppleNetMonitoring)? {
            lock.lock()
            _providerCalls += 1
            guard available else {
                lock.unlock()
                return nil
            }
            let monitor = FakeMonitor(id: monitors.count, emitOnStart: nextImmediate)
            nextImmediate = nil
            monitors.append(monitor)
            lock.unlock()
            return monitor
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
        private var delivered: [(route: String, payload: String, event: FaberAppleNetEvent)] = []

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

        var deliveredEntries: [(route: String, payload: String, event: FaberAppleNetEvent)] {
            lock.lock()
            defer { lock.unlock() }
            return delivered
        }

        func drainNext() {
            lock.lock()
            guard !queued.isEmpty else {
                lock.unlock()
                return
            }
            let entry = queued.removeFirst()
            lock.unlock()
            deliverEntry(entry)
        }

        func drainLast() {
            lock.lock()
            guard !queued.isEmpty else {
                lock.unlock()
                return
            }
            let entry = queued.removeLast()
            lock.unlock()
            deliverEntry(entry)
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
                deliverEntry(entry)
            }
        }

        private func deliverEntry(_ entry: Entry) {
            if entry.shouldDeliver() {
                let event = FaberAppleNet.decodeEvent(entry.payload)!
                lock.lock()
                delivered.append((route: entry.route, payload: entry.payload, event: event))
                lock.unlock()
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

        func clear() {
            lock.lock()
            entries.removeAll()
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

        var decodedEvents: [FaberAppleNetEvent] {
            all.compactMap { FaberAppleNet.decodeEvent($0.payload) }
        }
    }

    private func pumpMain(until predicate: () -> Bool, timeout: TimeInterval = 3.0) {
        let deadline = Date().addingTimeInterval(timeout)
        while !predicate() && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }

    // MARK: - Model & Encoding Round Trips

    func testStatusAndInterfaceRawValuesAndNormalization() {
        XCTAssertEqual(
            FaberAppleNetStatus.allCases.map(\.rawValue),
            ["satisfied", "unsatisfied", "requires_connection", "unavailable", "unknown"]
        )
        XCTAssertEqual(
            FaberAppleNetInterface.allCases.map(\.rawValue),
            ["cellular", "loopback", "other", "unknown", "wifi", "wired_ethernet"]
        )

        // Duplicate and unsorted interfaces normalize deterministically.
        let snapshot = FaberAppleNetPathSnapshot(
            status: .satisfied,
            interfaces: [.wiredEthernet, .wifi, .wifi, .unknown, .cellular, .loopback, .other],
            isExpensive: true,
            isConstrained: false
        )
        XCTAssertEqual(
            snapshot.interfaces,
            [.cellular, .loopback, .other, .unknown, .wifi, .wiredEthernet]
        )

        #if canImport(Network)
        XCTAssertEqual(FaberAppleNet.mapStatus(.satisfied), .satisfied)
        XCTAssertEqual(FaberAppleNet.mapStatus(.unsatisfied), .unsatisfied)
        XCTAssertEqual(FaberAppleNet.mapStatus(.requiresConnection), .requiresConnection)
        XCTAssertEqual(FaberAppleNet.mapInterfaceType(.wifi), .wifi)
        XCTAssertEqual(FaberAppleNet.mapInterfaceType(.cellular), .cellular)
        XCTAssertEqual(FaberAppleNet.mapInterfaceType(.wiredEthernet), .wiredEthernet)
        XCTAssertEqual(FaberAppleNet.mapInterfaceType(.loopback), .loopback)
        XCTAssertEqual(FaberAppleNet.mapInterfaceType(.other), .other)
        #endif
    }

    func testPayloadJSONRoundTripsAndMalformedDecoding() {
        let event = FaberAppleNetEvent(
            name: "primary",
            subscriptionID: "sub-123",
            sequence: 7,
            status: .requiresConnection,
            interfaces: [.wifi, .cellular, .unknown, .wifi],
            isExpensive: true,
            isConstrained: true
        )
        let encoded = FaberAppleNet.encodeEvent(event)
        XCTAssertEqual(
            encoded,
            #"{"interfaces":["cellular","unknown","wifi"],"is_constrained":true,"is_expensive":true,"name":"primary","sequence":7,"status":"requires_connection","subscription_id":"sub-123"}"#
        )
        XCTAssertEqual(FaberAppleNet.decodeEvent(encoded), event)

        let pending = FaberAppleNetCurrentSnapshot.pending
        let pendingJSON = FaberAppleNet.encodeCurrentSnapshot(pending)
        XCTAssertEqual(
            pendingJSON,
            #"{"interfaces":[],"is_constrained":false,"is_expensive":false,"observed":false,"sequence":0,"status":"pending"}"#
        )
        XCTAssertEqual(FaberAppleNet.decodeCurrentSnapshot(pendingJSON), pending)

        let offline = FaberAppleNetCurrentSnapshot(
            observed: true,
            sequence: 1,
            status: FaberAppleNetStatus.unsatisfied.rawValue,
            interfaces: [],
            isExpensive: false,
            isConstrained: false
        )
        XCTAssertNotEqual(pending, offline)
        XCTAssertEqual(FaberAppleNet.decodeCurrentSnapshot(FaberAppleNet.encodeCurrentSnapshot(offline)), offline)

        // Malformed / incomplete payloads fail decoding cleanly.
        XCTAssertNil(FaberAppleNet.decodeEvent(""))
        XCTAssertNil(FaberAppleNet.decodeEvent("not-json"))
        XCTAssertNil(FaberAppleNet.decodeEvent(#"{"status":"satisfied"}"#))
        XCTAssertNil(FaberAppleNet.decodeCurrentSnapshot(""))
        XCTAssertNil(FaberAppleNet.decodeCurrentSnapshot("{}"))
    }

    // MARK: - States, Cost-Only Changes, Independence & Initial Observation

    func testUnobservedVsOfflineAndAllStatesWithIndependentInterfacesAndCostChanges() {
        let provider = FakeMonitorProvider()
        let sink = DeliveryQueueBox()
        let coordinator = FaberAppleNetCoordinator(
            monitorProvider: { provider.make() },
            deliver: { route, payload, shouldDeliver in
                sink.enqueue(route: route, payload: payload, shouldDeliver: shouldDeliver)
            }
        )

        // Cold start: unobserved (pending), distinct from offline (unsatisfied).
        XCTAssertFalse(coordinator.isMonitoring)
        XCTAssertNil(coordinator.lastSnapshot)
        XCTAssertEqual(coordinator.currentSnapshot(), .pending)
        XCTAssertEqual(provider.providerCalls, 0)

        // Blank inputs rejected synchronously without starting monitor.
        for (name, route) in [("", "@test/net:cb"), ("   ", "@test/net:cb"), ("app", ""), ("app", "\n\t")] {
            XCTAssertFalse(coordinator.subscribe(name: name, callbackRoute: route))
        }
        XCTAssertFalse(coordinator.unsubscribe(name: "   "))
        XCTAssertFalse(coordinator.isMonitoring)
        XCTAssertEqual(provider.providerCalls, 0)

        // Subscribe before first observation: starts monitor, emits NO synthetic offline event.
        XCTAssertTrue(coordinator.subscribe(name: "  app  ", callbackRoute: "  @test/net:app  "))
        XCTAssertTrue(coordinator.isMonitoring)
        XCTAssertEqual(provider.providerCalls, 1)
        XCTAssertEqual(provider.created[0].startCount, 1)
        XCTAssertEqual(coordinator.currentSnapshot(), .pending)
        XCTAssertEqual(sink.queuedCount, 0)

        let monitor = provider.created[0]

        let states: [FaberAppleNetPathSnapshot] = [
            // Confirmed offline with empty interfaces (distinct from pending).
            FaberAppleNetPathSnapshot(status: .unsatisfied, interfaces: [], isExpensive: false, isConstrained: false),
            // Duplicate offline must be deduplicated.
            FaberAppleNetPathSnapshot(status: .unsatisfied, interfaces: [], isExpensive: false, isConstrained: false),
            // Status independent of interfaces: unsatisfied while wifi still listed.
            FaberAppleNetPathSnapshot(status: .unsatisfied, interfaces: [.wifi], isExpensive: false, isConstrained: false),
            // Requires connection on cellular (expensive).
            FaberAppleNetPathSnapshot(status: .requiresConnection, interfaces: [.cellular], isExpensive: true, isConstrained: false),
            // Satisfied with mixed interfaces (unsorted input normalized).
            FaberAppleNetPathSnapshot(status: .satisfied, interfaces: [.wifi, .wiredEthernet, .cellular], isExpensive: true, isConstrained: false),
            // Cost-only change: is_constrained flips while status & interfaces stay identical.
            FaberAppleNetPathSnapshot(status: .satisfied, interfaces: [.cellular, .wifi, .wiredEthernet], isExpensive: true, isConstrained: true),
            // Cost-only change: is_expensive flips while status & interfaces stay identical.
            FaberAppleNetPathSnapshot(status: .satisfied, interfaces: [.cellular, .wifi, .wiredEthernet], isExpensive: false, isConstrained: true),
            // Unknown interface preserved alongside known status.
            FaberAppleNetPathSnapshot(status: .satisfied, interfaces: [.unknown], isExpensive: false, isConstrained: false),
            // Satisfied with empty interfaces (status independent of interfaces).
            FaberAppleNetPathSnapshot(status: .satisfied, interfaces: [], isExpensive: false, isConstrained: false),
            // Loopback and other interfaces.
            FaberAppleNetPathSnapshot(status: .satisfied, interfaces: [.loopback, .other], isExpensive: false, isConstrained: false),
            // Unknown status value.
            FaberAppleNetPathSnapshot(status: .unknown, interfaces: [.other], isExpensive: false, isConstrained: false),
        ]

        for snapshot in states {
            monitor.emit(snapshot)
        }
        sink.drainAll()

        // 11 entries minus 1 exact duplicate = 10 strictly ordered updates.
        XCTAssertEqual(sink.deliveredEntries.count, 10)
        let subID = sink.deliveredEntries[0].event.subscriptionID
        XCTAssertFalse(subID.isEmpty)

        let expectedSnapshots = states.enumerated().compactMap { index, snap -> FaberAppleNetPathSnapshot? in
            index == 1 ? nil : snap
        }
        for (idx, expected) in expectedSnapshots.enumerated() {
            let entry = sink.deliveredEntries[idx]
            XCTAssertEqual(entry.route, "@test/net:app")
            XCTAssertEqual(entry.event.name, "app")
            XCTAssertEqual(entry.event.subscriptionID, subID)
            XCTAssertEqual(entry.event.sequence, UInt64(idx + 1))
            XCTAssertEqual(entry.event.status, expected.status)
            XCTAssertEqual(entry.event.interfaces, expected.interfaces)
            XCTAssertEqual(entry.event.isExpensive, expected.isExpensive)
            XCTAssertEqual(entry.event.isConstrained, expected.isConstrained)
        }

        let current = coordinator.currentSnapshot()
        XCTAssertTrue(current.observed)
        XCTAssertEqual(current.sequence, 10)
        XCTAssertEqual(current.status, "unknown")
        XCTAssertEqual(current.interfaces, [.other])
    }

    // MARK: - Replacement, Stop, Late Updates, Restart & Unavailable

    func testReplacementStopLateUpdatesAndRestartWithInjectedProvider() {
        let provider = FakeMonitorProvider()
        let sink = DeliveryQueueBox()
        let coordinator = FaberAppleNetCoordinator(
            monitorProvider: { provider.make() },
            deliver: { route, payload, shouldDeliver in
                sink.enqueue(route: route, payload: payload, shouldDeliver: shouldDeliver)
            }
        )

        // Start subscription "main" -> v1.
        XCTAssertTrue(coordinator.subscribe(name: "main", callbackRoute: "@test/net:v1"))
        let m1 = provider.created[0]
        let wifi = FaberAppleNetPathSnapshot(status: .satisfied, interfaces: [.wifi], isExpensive: false, isConstrained: false)
        let cell = FaberAppleNetPathSnapshot(status: .satisfied, interfaces: [.cellular], isExpensive: true, isConstrained: false)
        let offline = FaberAppleNetPathSnapshot(status: .unsatisfied, interfaces: [], isExpensive: false, isConstrained: false)
        let wired = FaberAppleNetPathSnapshot(status: .satisfied, interfaces: [.wiredEthernet], isExpensive: false, isConstrained: false)

        m1.emit(wifi)
        sink.drainAll()
        XCTAssertEqual(sink.deliveredEntries.count, 1)
        let v1SubID = sink.deliveredEntries[0].event.subscriptionID

        // Queue an update for v1, then replace "main" with v2 before v1 drains.
        m1.emit(cell)
        XCTAssertEqual(sink.queuedCount, 1)

        // Replace keeps the same monitor running, delivers current snapshot immediately to v2 with a new subscription_id.
        XCTAssertTrue(coordinator.subscribe(name: "main", callbackRoute: "@test/net:v2"))
        XCTAssertEqual(provider.providerCalls, 1)
        XCTAssertEqual(m1.cancelCount, 0)
        XCTAssertEqual(sink.queuedCount, 2)

        sink.drainAll()
        // Queued v1 delivery was dropped; only v2 received the initial cell snapshot.
        XCTAssertEqual(sink.deliveredEntries.count, 2)
        XCTAssertEqual(sink.deliveredEntries[1].route, "@test/net:v2")
        XCTAssertNotEqual(sink.deliveredEntries[1].event.subscriptionID, v1SubID)
        XCTAssertEqual(sink.deliveredEntries[1].event.interfaces, [.cellular])
        XCTAssertTrue(sink.deliveredEntries[1].event.isExpensive)

        // Second independent subscriber receives initial delivery without disturbing "main".
        XCTAssertTrue(coordinator.subscribe(name: "widget", callbackRoute: "@test/net:widget"))
        sink.drainAll()
        XCTAssertEqual(sink.deliveredEntries.count, 3)
        XCTAssertEqual(sink.deliveredEntries[2].route, "@test/net:widget")
        XCTAssertEqual(sink.deliveredEntries[2].event.interfaces, [.cellular])

        // Removing one of two subscribers keeps monitor running.
        XCTAssertTrue(coordinator.unsubscribe(name: "main"))
        XCTAssertFalse(coordinator.unsubscribe(name: "main"))
        XCTAssertTrue(coordinator.isMonitoring)
        XCTAssertEqual(m1.cancelCount, 0)

        // Queue an update for widget, then remove the last subscriber -> stops monitor & clears observation.
        m1.emit(offline)
        XCTAssertEqual(sink.queuedCount, 1)
        XCTAssertTrue(coordinator.unsubscribe(name: "widget"))
        XCTAssertFalse(coordinator.isMonitoring)
        XCTAssertEqual(m1.cancelCount, 1)
        XCTAssertNil(coordinator.lastSnapshot)
        XCTAssertEqual(coordinator.currentSnapshot(), .pending)

        // Late update from stopped monitor AND already-queued delivery for removed widget are both dropped.
        m1.emit(wired)
        sink.drainAll()
        XCTAssertEqual(sink.deliveredEntries.count, 3)
        XCTAssertEqual(coordinator.currentSnapshot(), .pending)

        // Restart: new monitor starts fresh at pending (no stale offline/cell snapshot replayed).
        XCTAssertTrue(coordinator.subscribe(name: "main", callbackRoute: "@test/net:v3"))
        XCTAssertEqual(provider.providerCalls, 2)
        XCTAssertTrue(coordinator.isMonitoring)
        XCTAssertEqual(coordinator.currentSnapshot(), .pending)
        XCTAssertEqual(sink.queuedCount, 0)

        let m2 = provider.created[1]
        XCTAssertEqual(m2.startCount, 1)

        // Late update from m1 after restart must be ignored.
        m1.emit(offline)
        XCTAssertEqual(coordinator.currentSnapshot(), .pending)
        XCTAssertEqual(sink.queuedCount, 0)

        // Update from m2 arrives with strictly higher sequence.
        let prevSeq = sink.deliveredEntries.last!.event.sequence
        m2.emit(wired)
        sink.drainAll()
        XCTAssertEqual(sink.deliveredEntries.count, 4)
        XCTAssertEqual(sink.deliveredEntries[3].route, "@test/net:v3")
        XCTAssertEqual(sink.deliveredEntries[3].event.interfaces, [.wiredEthernet])
        XCTAssertGreaterThan(sink.deliveredEntries[3].event.sequence, prevSeq)
    }

    func testOutOfOrderQueuedDeliveryDropsStaleSequence() {
        let provider = FakeMonitorProvider()
        let sink = DeliveryQueueBox()
        let coordinator = FaberAppleNetCoordinator(
            monitorProvider: { provider.make() },
            deliver: { route, payload, shouldDeliver in
                sink.enqueue(route: route, payload: payload, shouldDeliver: shouldDeliver)
            }
        )

        XCTAssertTrue(coordinator.subscribe(name: "main", callbackRoute: "@test/net:cb"))
        let monitor = provider.created[0]
        monitor.emit(FaberAppleNetPathSnapshot(status: .unsatisfied, interfaces: [], isExpensive: false, isConstrained: false))
        monitor.emit(FaberAppleNetPathSnapshot(status: .satisfied, interfaces: [.wifi], isExpensive: false, isConstrained: false))
        XCTAssertEqual(sink.queuedCount, 2)

        // Deliver newer event first, then stale event.
        sink.drainLast()
        sink.drainNext()
        XCTAssertEqual(sink.deliveredEntries.count, 1)
        XCTAssertEqual(sink.deliveredEntries[0].event.status, .satisfied)
    }

    func testUnavailableProviderEmitsUnavailableAndRecoversOnRestart() {
        let provider = FakeMonitorProvider()
        provider.setAvailable(false)
        let sink = DeliveryQueueBox()
        let coordinator = FaberAppleNetCoordinator(
            monitorProvider: { provider.make() },
            deliver: { route, payload, shouldDeliver in
                sink.enqueue(route: route, payload: payload, shouldDeliver: shouldDeliver)
            }
        )

        XCTAssertTrue(coordinator.subscribe(name: "a", callbackRoute: "@test/net:a"))
        sink.drainAll()
        XCTAssertEqual(sink.deliveredEntries.count, 1)
        XCTAssertEqual(sink.deliveredEntries[0].event.status, .unavailable)
        XCTAssertEqual(sink.deliveredEntries[0].event.interfaces, [])
        XCTAssertEqual(coordinator.currentSnapshot().observed, true)
        XCTAssertEqual(coordinator.currentSnapshot().status, "unavailable")

        // Second subscriber while unavailable gets immediate unavailable without extra provider call.
        XCTAssertTrue(coordinator.subscribe(name: "b", callbackRoute: "@test/net:b"))
        XCTAssertEqual(provider.providerCalls, 1)
        sink.drainAll()
        XCTAssertEqual(sink.deliveredEntries.count, 2)
        XCTAssertEqual(sink.deliveredEntries[1].event.status, .unavailable)

        // Unsubscribing all subscribers resets state so restart re-queries provider.
        XCTAssertTrue(coordinator.unsubscribe(name: "a"))
        XCTAssertTrue(coordinator.unsubscribe(name: "b"))
        XCTAssertEqual(coordinator.currentSnapshot(), .pending)

        provider.setAvailable(true)
        provider.setNextImmediate(
            FaberAppleNetPathSnapshot(status: .satisfied, interfaces: [.wifi], isExpensive: false, isConstrained: false)
        )
        XCTAssertTrue(coordinator.subscribe(name: "c", callbackRoute: "@test/net:c"))
        XCTAssertEqual(provider.providerCalls, 2)
        sink.drainAll()
        XCTAssertEqual(sink.deliveredEntries.count, 3)
        XCTAssertEqual(sink.deliveredEntries[2].event.status, .satisfied)
        XCTAssertEqual(sink.deliveredEntries[2].event.interfaces, [.wifi])
    }

    func testResetDropsQueuedAndLateEventsAndCancelsMonitor() {
        let provider = FakeMonitorProvider()
        let sink = DeliveryQueueBox()
        let coordinator = FaberAppleNetCoordinator(
            monitorProvider: { provider.make() },
            deliver: { route, payload, shouldDeliver in
                sink.enqueue(route: route, payload: payload, shouldDeliver: shouldDeliver)
            }
        )

        XCTAssertTrue(coordinator.subscribe(name: "main", callbackRoute: "@test/net:cb"))
        let m1 = provider.created[0]
        m1.emit(FaberAppleNetPathSnapshot(status: .satisfied, interfaces: [.wifi], isExpensive: false, isConstrained: false))
        XCTAssertEqual(sink.queuedCount, 1)

        coordinator.reset()
        XCTAssertFalse(coordinator.isMonitoring)
        XCTAssertEqual(coordinator.subscriptionCount, 0)
        XCTAssertEqual(m1.cancelCount, 1)
        XCTAssertEqual(coordinator.currentSnapshot(), .pending)

        m1.emit(FaberAppleNetPathSnapshot(status: .unsatisfied, interfaces: [], isExpensive: false, isConstrained: false))
        sink.drainAll()
        XCTAssertTrue(sink.deliveredEntries.isEmpty)
        XCTAssertEqual(coordinator.currentSnapshot(), .pending)
    }

    // MARK: - Real FaberAppleEvents Main-Actor Delivery & Late-Event Suppression

    func testRealFaberAppleEventsMainActorDeliveryAndReset() {
        let provider = FakeMonitorProvider()
        let coordinator = FaberAppleNetCoordinator(monitorProvider: { provider.make() })
        let cap = CallbackCapture()

        FaberSermo.registerRoute("@test/net:main") { opener in
            cap.append((opener as? String) ?? "")
            return nil
        }

        XCTAssertTrue(coordinator.subscribe(name: "main", callbackRoute: "@test/net:main"))
        let m1 = provider.created[0]

        let worker = DispatchQueue(label: "org.faberlang.apple.net.test.worker")
        worker.async {
            m1.emit(
                FaberAppleNetPathSnapshot(
                    status: .satisfied,
                    interfaces: [.wifi, .cellular],
                    isExpensive: true,
                    isConstrained: false
                )
            )
        }

        pumpMain(until: { cap.count == 1 })
        XCTAssertEqual(cap.count, 1)
        XCTAssertTrue(cap.all[0].onMain)
        XCTAssertEqual(cap.decodedEvents[0].status, .satisfied)
        XCTAssertEqual(cap.decodedEvents[0].interfaces, [.cellular, .wifi])
        XCTAssertTrue(cap.decodedEvents[0].isExpensive)
        XCTAssertFalse(cap.decodedEvents[0].isConstrained)

        // Emit from background then reset immediately: late event must be dropped.
        let gate = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        worker.async {
            entered.signal()
            gate.wait()
            m1.emit(
                FaberAppleNetPathSnapshot(
                    status: .unsatisfied,
                    interfaces: [],
                    isExpensive: false,
                    isConstrained: false
                )
            )
        }
        XCTAssertEqual(entered.wait(timeout: .now() + .seconds(2)), .success)
        coordinator.reset()
        gate.signal()
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.08))
        XCTAssertEqual(cap.count, 1)
        XCTAssertEqual(coordinator.currentSnapshot(), .pending)
    }

    // MARK: - Real NWPathMonitor Start / Report / Stop (No Internet Assumption)

    #if canImport(Network)
    func testRealNWPathMonitorStartsReportsAndStopsWithoutAssumingInternet() throws {
        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()
        let cap = CallbackCapture()

        FaberSermo.registerRoute("@test/net:real") { opener in
            cap.append((opener as? String) ?? "")
            return nil
        }

        // Before subscribe: pending, not offline.
        let before = FaberAppleNet.decodeCurrentSnapshot(
            try FaberSermo.open("apple:net/current").readText()
        )
        XCTAssertEqual(before, .pending)

        XCTAssertTrue(
            try FaberSermo.open("apple:net/subscribe", opener: ["real", "@test/net:real"]).readBool()
        )
        XCTAssertTrue(FaberAppleNet.isMonitoring)

        // Wait for the real NWPathMonitor initial snapshot (satisfied, unsatisfied, or requires_connection).
        pumpMain(until: { cap.count >= 1 }, timeout: 5.0)
        XCTAssertGreaterThanOrEqual(cap.count, 1)
        XCTAssertTrue(cap.all.allSatisfy(\.onMain))

        let event = try XCTUnwrap(cap.decodedEvents.first)
        XCTAssertEqual(event.name, "real")
        XCTAssertFalse(event.subscriptionID.isEmpty)
        XCTAssertGreaterThanOrEqual(event.sequence, 1)
        XCTAssertNotEqual(event.status, .unavailable)

        let during = try XCTUnwrap(
            FaberAppleNet.decodeCurrentSnapshot(
                try FaberSermo.open("@faberlang/apple:net/current").readText()
            )
        )
        XCTAssertTrue(during.observed)
        XCTAssertGreaterThanOrEqual(during.sequence, 1)
        XCTAssertNotEqual(during.status, "pending")

        // Unsubscribe stops monitor cleanly and resets current back to pending.
        XCTAssertTrue(try FaberSermo.open("@faberlang/apple:net/unsubscribe", opener: "real").readBool())
        XCTAssertFalse(FaberAppleNet.isMonitoring)
        XCTAssertFalse(try FaberSermo.open("apple:net/unsubscribe", opener: "real").readBool())
        let after = FaberAppleNet.decodeCurrentSnapshot(
            try FaberSermo.open("apple:net/current").readText()
        )
        XCTAssertEqual(after, .pending)
    }
    #endif

    // MARK: - Host Dispatch & Malformed Input

    func testHostDispatchShortAndCanonicalMalformedAndNoHost() throws {
        // Without a host installed, direct Sermo open fails closed.
        for route in ["apple:net/subscribe", "@faberlang/apple:net/unsubscribe"] {
            do {
                _ = try FaberSermo.open(route, opener: nil).readBool()
                XCTFail("expected unavailable fault for \(route) with no host installed")
            } catch let fault as FaberSermoFault {
                XCTAssertEqual(fault.kind, "unavailable")
            }
        }
        do {
            _ = try FaberSermo.open("apple:net/current").readText()
            XCTFail("expected unavailable fault for apple:net/current with no host installed")
        } catch let fault as FaberSermoFault {
            XCTAssertEqual(fault.kind, "unavailable")
        }

        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()

        for route in ["apple:net/subscribe", "@faberlang/apple:net/subscribe"] {
            do {
                _ = try FaberSermo.open(route, opener: 123).readBool()
                XCTFail("expected wrong_type fault for \(route)")
            } catch let fault as FaberSermoFault {
                XCTAssertEqual(fault.kind, "wrong_type")
            }
            for badArgs in [[], ["only-name"]] {
                do {
                    _ = try FaberSermo.open(route, opener: badArgs).readBool()
                    XCTFail("expected invalid_argument fault for \(route) with \(badArgs)")
                } catch let fault as FaberSermoFault {
                    XCTAssertEqual(fault.kind, "invalid_argument")
                }
            }
            XCTAssertFalse(try FaberSermo.open(route, opener: ["", "@test/net:cb"]).readBool())
            XCTAssertFalse(try FaberSermo.open(route, opener: ["main", "   "]).readBool())
            XCTAssertFalse(FaberAppleNet.isMonitoring)
        }

        for route in ["apple:net/unsubscribe", "@faberlang/apple:net/unsubscribe"] {
            do {
                _ = try FaberSermo.open(route, opener: 123).readBool()
                XCTFail("expected wrong_type fault for \(route)")
            } catch let fault as FaberSermoFault {
                XCTAssertEqual(fault.kind, "wrong_type")
            }
            XCTAssertFalse(try FaberSermo.open(route, opener: "   ").readBool())
            XCTAssertFalse(try FaberSermo.open(route, opener: "absent").readBool())
        }
    }
}
