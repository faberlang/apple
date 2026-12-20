import Foundation
#if canImport(Network)
import Network
#endif

/// Normalized cross-Apple `NWPath` reachability status reported by `apple:net/*`.
///
/// Status is modeled independently from `interfaces`, `isExpensive`, and `isConstrained`.
public enum FaberAppleNetStatus: String, Codable, Sendable, Equatable, CaseIterable {
    case satisfied
    case unsatisfied
    case requiresConnection = "requires_connection"
    case unavailable
    case unknown
}

/// Normalized cross-Apple `NWInterface.InterfaceType` value reported by `apple:net/*`.
public enum FaberAppleNetInterface: String, Codable, Sendable, Equatable, Comparable, CaseIterable {
    case cellular
    case loopback
    case other
    case unknown
    case wifi
    case wiredEthernet = "wired_ethernet"

    public static func < (lhs: FaberAppleNetInterface, rhs: FaberAppleNetInterface) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Advisory snapshot of an observed `NWPath` with independent status, sorted unique interfaces,
/// and cost flags.
public struct FaberAppleNetPathSnapshot: Codable, Sendable, Equatable {
    public let status: FaberAppleNetStatus
    public let interfaces: [FaberAppleNetInterface]
    public let isExpensive: Bool
    public let isConstrained: Bool

    enum CodingKeys: String, CodingKey {
        case status
        case interfaces
        case isExpensive = "is_expensive"
        case isConstrained = "is_constrained"
    }

    public init(
        status: FaberAppleNetStatus,
        interfaces: [FaberAppleNetInterface],
        isExpensive: Bool,
        isConstrained: Bool
    ) {
        self.status = status
        self.interfaces = Array(Set(interfaces)).sorted()
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
    }
}

/// Ordered JSON payload dispatched to `callback_route` for an active `apple:net/subscribe` registration.
public struct FaberAppleNetEvent: Codable, Sendable, Equatable {
    public let name: String
    public let subscriptionID: String
    public let sequence: UInt64
    public let status: FaberAppleNetStatus
    public let interfaces: [FaberAppleNetInterface]
    public let isExpensive: Bool
    public let isConstrained: Bool

    enum CodingKeys: String, CodingKey {
        case name
        case subscriptionID = "subscription_id"
        case sequence
        case status
        case interfaces
        case isExpensive = "is_expensive"
        case isConstrained = "is_constrained"
    }

    public init(
        name: String,
        subscriptionID: String,
        sequence: UInt64,
        status: FaberAppleNetStatus,
        interfaces: [FaberAppleNetInterface],
        isExpensive: Bool,
        isConstrained: Bool
    ) {
        self.name = name
        self.subscriptionID = subscriptionID
        self.sequence = sequence
        self.status = status
        self.interfaces = Array(Set(interfaces)).sorted()
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
    }

    public init(
        name: String,
        subscriptionID: String,
        sequence: UInt64,
        snapshot: FaberAppleNetPathSnapshot
    ) {
        self.init(
            name: name,
            subscriptionID: subscriptionID,
            sequence: sequence,
            status: snapshot.status,
            interfaces: snapshot.interfaces,
            isExpensive: snapshot.isExpensive,
            isConstrained: snapshot.isConstrained
        )
    }
}

/// Non-blocking snapshot returned by `apple:net/current`.
///
/// Distinguishes no first observation (`observed: false, status: "pending"`) from confirmed
/// offline (`observed: true, status: "unsatisfied"`) and platform unavailability
/// (`observed: true, status: "unavailable"`).
public struct FaberAppleNetCurrentSnapshot: Codable, Sendable, Equatable {
    public let observed: Bool
    public let sequence: UInt64
    public let status: String
    public let interfaces: [FaberAppleNetInterface]
    public let isExpensive: Bool
    public let isConstrained: Bool

    enum CodingKeys: String, CodingKey {
        case observed
        case sequence
        case status
        case interfaces
        case isExpensive = "is_expensive"
        case isConstrained = "is_constrained"
    }

    public init(
        observed: Bool,
        sequence: UInt64,
        status: String,
        interfaces: [FaberAppleNetInterface],
        isExpensive: Bool,
        isConstrained: Bool
    ) {
        self.observed = observed
        self.sequence = sequence
        self.status = status
        self.interfaces = Array(Set(interfaces)).sorted()
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
    }

    public static let pending = FaberAppleNetCurrentSnapshot(
        observed: false,
        sequence: 0,
        status: "pending",
        interfaces: [],
        isExpensive: false,
        isConstrained: false
    )
}

/// Injectable path monitor seam backing `FaberAppleNetCoordinator`.
protocol FaberAppleNetMonitoring: AnyObject, Sendable {
    func start(
        queue: DispatchQueue,
        handler: @escaping @Sendable (FaberAppleNetPathSnapshot) -> Void
    )
    func cancel()
}

#if canImport(Network)
/// Real `Network.NWPathMonitor` adapter with idempotent cancellation and late-update suppression.
final class FaberAppleNWPathMonitor: FaberAppleNetMonitoring, @unchecked Sendable {
    private let monitor: NWPathMonitor
    private let lock = NSLock()
    private var cancelled = false

    init(monitor: NWPathMonitor = NWPathMonitor()) {
        self.monitor = monitor
    }

    func start(
        queue: DispatchQueue,
        handler: @escaping @Sendable (FaberAppleNetPathSnapshot) -> Void
    ) {
        lock.lock()
        let alreadyCancelled = cancelled
        lock.unlock()
        guard !alreadyCancelled else { return }

        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.lock()
            let isCancelled = self.cancelled
            self.lock.unlock()
            guard !isCancelled else { return }
            handler(FaberAppleNet.snapshot(from: path))
        }
        monitor.start(queue: queue)
    }

    func cancel() {
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            return
        }
        cancelled = true
        lock.unlock()
        monitor.pathUpdateHandler = nil
        monitor.cancel()
    }
}
#endif

/// Thread-safe coordinator managing removable `apple:net` subscriptions, underlying monitor
/// start/stop lifecycle, deduplication (preserving cost-only and interface-only updates),
/// monotonic sequence numbers, and serialized late-event suppression on `@MainActor`.
final class FaberAppleNetCoordinator: @unchecked Sendable {
    typealias MonitorProvider = @Sendable () -> (any FaberAppleNetMonitoring)?
    typealias DeliverySink = @Sendable (
        _ route: String,
        _ payload: String,
        _ shouldDeliver: @escaping @Sendable () -> Bool
    ) -> Void

    private struct Subscription {
        let name: String
        let token: UUID
        let route: String
        var lastDeliveredSequence: UInt64
    }

    private struct Delivery: Sendable {
        let name: String
        let token: UUID
        let route: String
        let event: FaberAppleNetEvent
    }

    private struct Observation {
        let snapshot: FaberAppleNetPathSnapshot
        let sequence: UInt64
    }

    private static let unavailableSnapshot = FaberAppleNetPathSnapshot(
        status: .unavailable,
        interfaces: [],
        isExpensive: false,
        isConstrained: false
    )

    private let lock = NSLock()
    private let monitorQueue = DispatchQueue(label: "org.faberlang.apple.net.monitor")
    private let monitorProvider: MonitorProvider
    private let deliver: DeliverySink

    private var subscriptions: [String: Subscription] = [:]
    private var monitorToken: UUID?
    private var activeMonitor: (any FaberAppleNetMonitoring)?
    private var latestObservation: Observation?
    private var nextSequence: UInt64 = 0

    init(
        monitorProvider: @escaping MonitorProvider,
        deliver: @escaping DeliverySink = { route, payload, shouldDeliver in
            FaberAppleEvents.dispatch(
                route: route,
                payload: payload,
                logCategory: "net",
                shouldDeliver: shouldDeliver
            )
        }
    ) {
        self.monitorProvider = monitorProvider
        self.deliver = deliver
    }

    var isMonitoring: Bool {
        lock.lock()
        defer { lock.unlock() }
        return monitorToken != nil
    }

    var subscriptionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return subscriptions.count
    }

    var lastSnapshot: FaberAppleNetPathSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return latestObservation?.snapshot
    }

    func currentSnapshot() -> FaberAppleNetCurrentSnapshot {
        lock.lock()
        defer { lock.unlock() }
        guard let latestObservation else {
            return .pending
        }
        return FaberAppleNetCurrentSnapshot(
            observed: true,
            sequence: latestObservation.sequence,
            status: latestObservation.snapshot.status.rawValue,
            interfaces: latestObservation.snapshot.interfaces,
            isExpensive: latestObservation.snapshot.isExpensive,
            isConstrained: latestObservation.snapshot.isConstrained
        )
    }

    @discardableResult
    func subscribe(name rawName: String, callbackRoute rawRoute: String) -> Bool {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let route = rawRoute.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !route.isEmpty else {
            return false
        }

        let token = UUID()
        var tokenToStart: UUID?
        var initialDelivery: Delivery?

        lock.lock()
        subscriptions[name] = Subscription(
            name: name,
            token: token,
            route: route,
            lastDeliveredSequence: 0
        )
        if monitorToken == nil {
            let newMonitorToken = UUID()
            monitorToken = newMonitorToken
            latestObservation = nil
            tokenToStart = newMonitorToken
        } else if let observation = latestObservation {
            nextSequence &+= 1
            let seq = nextSequence
            initialDelivery = Delivery(
                name: name,
                token: token,
                route: route,
                event: FaberAppleNetEvent(
                    name: name,
                    subscriptionID: token.uuidString,
                    sequence: seq,
                    snapshot: observation.snapshot
                )
            )
        }
        lock.unlock()

        if let tokenToStart {
            startMonitor(for: tokenToStart)
        } else if let initialDelivery {
            enqueue(initialDelivery)
        }
        return true
    }

    @discardableResult
    func unsubscribe(name rawName: String) -> Bool {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            return false
        }

        var monitorToCancel: (any FaberAppleNetMonitoring)?
        lock.lock()
        let removed = subscriptions.removeValue(forKey: name) != nil
        if removed && subscriptions.isEmpty {
            monitorToCancel = activeMonitor
            activeMonitor = nil
            monitorToken = nil
            latestObservation = nil
        }
        lock.unlock()

        monitorToCancel?.cancel()
        return removed
    }

    func reset() {
        var monitorToCancel: (any FaberAppleNetMonitoring)?
        lock.lock()
        monitorToCancel = activeMonitor
        activeMonitor = nil
        monitorToken = nil
        latestObservation = nil
        subscriptions.removeAll()
        lock.unlock()

        monitorToCancel?.cancel()
    }

    private func startMonitor(for token: UUID) {
        guard let monitor = monitorProvider() else {
            handleSnapshot(Self.unavailableSnapshot, monitorToken: token)
            return
        }

        var cancelledBeforeStart = false
        lock.lock()
        if monitorToken == token {
            activeMonitor = monitor
        } else {
            cancelledBeforeStart = true
        }
        lock.unlock()

        if cancelledBeforeStart {
            monitor.cancel()
            return
        }

        monitor.start(queue: monitorQueue) { [weak self] snapshot in
            self?.handleSnapshot(snapshot, monitorToken: token)
        }
    }

    private func handleSnapshot(_ snapshot: FaberAppleNetPathSnapshot, monitorToken token: UUID) {
        let deliveries: [Delivery]
        lock.lock()
        guard monitorToken == token else {
            lock.unlock()
            return
        }
        if let existing = latestObservation, existing.snapshot == snapshot {
            lock.unlock()
            return
        }
        nextSequence &+= 1
        let seq = nextSequence
        latestObservation = Observation(snapshot: snapshot, sequence: seq)
        deliveries = subscriptions.values.map { sub in
            Delivery(
                name: sub.name,
                token: sub.token,
                route: sub.route,
                event: FaberAppleNetEvent(
                    name: sub.name,
                    subscriptionID: sub.token.uuidString,
                    sequence: seq,
                    snapshot: snapshot
                )
            )
        }
        lock.unlock()

        for delivery in deliveries {
            enqueue(delivery)
        }
    }

    private func claimDelivery(_ delivery: Delivery) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard var sub = subscriptions[delivery.name],
              sub.token == delivery.token,
              sub.route == delivery.route,
              delivery.event.sequence > sub.lastDeliveredSequence
        else {
            return false
        }
        sub.lastDeliveredSequence = delivery.event.sequence
        subscriptions[delivery.name] = sub
        return true
    }

    private func enqueue(_ delivery: Delivery) {
        let payload = FaberAppleNet.encodeEvent(delivery.event)
        deliver(delivery.route, payload) { [weak self] in
            self?.claimDelivery(delivery) ?? false
        }
    }
}

/// Cross-Apple advisory network path monitoring (`apple:net/*`) backed by `NWPathMonitor`.
///
/// Monitoring is strictly advisory: it never gates `apple:http/*` or `apple:ws/*` requests and
/// never triggers automatic reconnection.
public enum FaberAppleNet {
    #if canImport(Network)
    static func mapStatus(_ status: NWPath.Status) -> FaberAppleNetStatus {
        switch status {
        case .satisfied:
            return .satisfied
        case .unsatisfied:
            return .unsatisfied
        case .requiresConnection:
            return .requiresConnection
        @unknown default:
            return .unknown
        }
    }

    static func mapInterfaceType(_ type: NWInterface.InterfaceType) -> FaberAppleNetInterface {
        switch type {
        case .wifi:
            return .wifi
        case .cellular:
            return .cellular
        case .wiredEthernet:
            return .wiredEthernet
        case .loopback:
            return .loopback
        case .other:
            return .other
        @unknown default:
            return .unknown
        }
    }

    static func snapshot(from path: NWPath) -> FaberAppleNetPathSnapshot {
        var interfaces = path.availableInterfaces.map { mapInterfaceType($0.type) }
        let knownTypes: [NWInterface.InterfaceType] = [
            .wifi, .cellular, .wiredEthernet, .loopback, .other,
        ]
        for type in knownTypes where path.usesInterfaceType(type) {
            interfaces.append(mapInterfaceType(type))
        }
        return FaberAppleNetPathSnapshot(
            status: mapStatus(path.status),
            interfaces: interfaces,
            isExpensive: path.isExpensive,
            isConstrained: path.isConstrained
        )
    }
    #endif

    private static let coordinator = FaberAppleNetCoordinator(
        monitorProvider: {
            #if canImport(Network)
            return FaberAppleNWPathMonitor()
            #else
            return nil
            #endif
        }
    )

    /// Deterministic sorted-key JSON encoding for a `FaberAppleNetEvent`.
    public static func encodeEvent(_ event: FaberAppleNetEvent) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(event),
              let json = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return json
    }

    /// Decode a `FaberAppleNetEvent` produced by `apple:net/subscribe`.
    /// Returns `nil` for malformed or incomplete JSON payloads.
    public static func decodeEvent(_ json: String) -> FaberAppleNetEvent? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(FaberAppleNetEvent.self, from: data)
    }

    /// Deterministic sorted-key JSON encoding for a `FaberAppleNetCurrentSnapshot`.
    public static func encodeCurrentSnapshot(_ snapshot: FaberAppleNetCurrentSnapshot) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(snapshot),
              let json = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return json
    }

    /// Decode a `FaberAppleNetCurrentSnapshot` produced by `apple:net/current`.
    /// Returns `nil` for malformed or incomplete JSON payloads.
    public static func decodeCurrentSnapshot(_ json: String) -> FaberAppleNetCurrentSnapshot? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(FaberAppleNetCurrentSnapshot.self, from: data)
    }

    /// Last observed `FaberAppleNetPathSnapshot`, or `nil` when no observation has arrived yet
    /// (including before monitoring starts or after the last subscription is removed).
    public static var lastSnapshot: FaberAppleNetPathSnapshot? {
        coordinator.lastSnapshot
    }

    /// Whether a network monitor session is currently active.
    public static var isMonitoring: Bool {
        coordinator.isMonitoring
    }

    /// Return the current non-blocking network observation snapshot.
    public static func currentSnapshot() -> FaberAppleNetCurrentSnapshot {
        coordinator.currentSnapshot()
    }

    /// Return the current non-blocking network observation snapshot encoded as JSON.
    public static func currentJSON() -> String {
        encodeCurrentSnapshot(coordinator.currentSnapshot())
    }

    /// Start or replace a named advisory network path subscription.
    ///
    /// Starts the underlying `NWPathMonitor` on the first active subscription. If an observation
    /// has already been recorded for the active monitor session, delivers it immediately as the
    /// initial event via `FaberAppleEvents` on `@MainActor`. Before any first observation arrives,
    /// registers silently without emitting a synthetic `"unsatisfied"` (offline) state.
    @discardableResult
    public static func subscribe(name: String, callbackRoute: String) -> Bool {
        coordinator.subscribe(name: name, callbackRoute: callbackRoute)
    }

    /// Remove a named network path subscription.
    ///
    /// Stops the underlying monitor and clears the cached observation when the last active
    /// subscription is removed. Returns `true` if removed, or `false` if absent or blank.
    @discardableResult
    public static func unsubscribe(name: String) -> Bool {
        coordinator.unsubscribe(name: name)
    }

    /// Stop monitoring, clear all subscriptions and cached observation, and drop queued late events.
    public static func reset() {
        coordinator.reset()
    }
}
