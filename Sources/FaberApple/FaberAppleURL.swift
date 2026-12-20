import Foundation
#if os(macOS)
import AppKit
#elseif os(iOS) || os(tvOS) || os(visionOS)
import UIKit
#endif

/// Origin hook that reported an inbound URL or Universal Link to `FaberAppleURL`.
public enum FaberAppleURLSource: String, Codable, Sendable, Equatable, CaseIterable {
    case openURL = "open_url"
    case universalLink = "universal_link"
    case appDelegate = "app_delegate"
}

/// JSON callback envelope dispatched via `FaberAppleEvents` to inbound URL subscribers.
///
/// The raw `url` string is preserved verbatim (including percent-encoding, query string,
/// and fragment) without interpretation or routing decisions.
public struct FaberAppleInboundURLEvent: Codable, Sendable, Equatable {
    public let url: String
    public let source: String
    public let coldStart: Bool

    enum CodingKeys: String, CodingKey {
        case url
        case source
        case coldStart = "cold_start"
    }

    public init(url: String, source: FaberAppleURLSource, coldStart: Bool) {
        self.url = url
        self.source = source.rawValue
        self.coldStart = coldStart
    }

    public init(url: String, source: String, coldStart: Bool) {
        self.url = url
        self.source = source
        self.coldStart = coldStart
    }
}

/// Pending serialized inbound URL delivery tagged with registry generation, subscription
/// identity, and sequence number so late events can be dropped on `@MainActor`.
struct FaberAppleInboundURLDelivery: Sendable, Equatable {
    let generation: Int
    let name: String
    let token: UUID
    let sequence: Int
    let route: String
    let event: FaberAppleInboundURLEvent
}

/// Thread-safe registry managing removable inbound URL subscriptions, cold-start buffering,
/// cross-hook deduplication, replacement, removal, and late-event suppression.
///
/// Startup ordering:
/// - Events arriving before any subscription has ever been registered are buffered in order
///   (up to `maxPendingEvents`) with `coldStart: true`, deduplicated across hooks.
/// - The first valid subscription drains and clears that buffer once in arrival order.
///   Subsequent subscriptions and replacements never replay stale cold-start events.
/// - Once at least one subscription has been registered, events with zero active
///   subscriptions are dropped rather than buffered into cold-start state.
///
/// Cross-hook deduplication:
/// - If `eventID` is non-empty, duplicates with the same `eventID` inside `dedupWindow`
///   are suppressed, while distinct non-empty `eventID`s always deliver.
/// - If `eventID` is omitted or empty, identical URL strings arriving from a *different*
///   `FaberAppleURLSource` within `dedupWindow` are suppressed as cross-hook duplicates.
///   Repeated opens arriving from the *same* source are treated as intentional repeats and
///   delivered.
///
/// Full URLs are never logged by this registry.
final class FaberAppleInboundURLRegistry: @unchecked Sendable {
    typealias DeliverySink = @Sendable (FaberAppleInboundURLDelivery, @escaping @Sendable () -> Bool) -> Void
    typealias Clock = @Sendable () -> TimeInterval

    private struct Subscription {
        let token: UUID
        let route: String
        var lastDeliveredSequence: Int
    }

    private struct RecentURLRecord {
        var timestamp: TimeInterval
        var sources: Set<FaberAppleURLSource>
    }

    static let defaultDedupWindow: TimeInterval = 0.75
    static let defaultMaxPendingEvents = 64
    private static let maxRecentEntries = 64

    private let lock = NSLock()
    private var generation = 0
    private var nextSequence = 0
    private var hasEverSubscribed = false
    private var subscriptions: [String: Subscription] = [:]
    private var pendingEvents: [FaberAppleInboundURLEvent] = []
    private var recentByURL: [String: RecentURLRecord] = [:]
    private var recentEventIDs: [String: TimeInterval] = [:]

    private let dedupWindow: TimeInterval
    private let maxPendingEvents: Int
    private let clock: Clock
    private let deliver: DeliverySink

    init(
        dedupWindow: TimeInterval = FaberAppleInboundURLRegistry.defaultDedupWindow,
        maxPendingEvents: Int = FaberAppleInboundURLRegistry.defaultMaxPendingEvents,
        clock: @escaping Clock = { ProcessInfo.processInfo.systemUptime },
        deliver: @escaping DeliverySink = { delivery, shouldDeliver in
            FaberAppleEvents.dispatch(
                route: delivery.route,
                payload: FaberAppleURL.encodeInboundEvent(delivery.event),
                logCategory: "url",
                redactErrorDetails: true,
                shouldDeliver: shouldDeliver
            )
        }
    ) {
        self.dedupWindow = max(0, dedupWindow)
        self.maxPendingEvents = max(1, maxPendingEvents)
        self.clock = clock
        self.deliver = deliver
    }

    /// Validate an inbound URL string structurally without interpreting or rewriting it.
    static func validateRawURL(_ rawURL: String, source: FaberAppleURLSource) -> String? {
        guard !rawURL.isEmpty else {
            return nil
        }
        // Reject ASCII control characters (including CR, LF, NUL, and tab).
        for scalar in rawURL.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F {
                return nil
            }
        }
        // Reject leading/trailing whitespace without mutating the caller's string.
        if rawURL.first?.isWhitespace == true || rawURL.last?.isWhitespace == true {
            return nil
        }
        guard let url = URL(string: rawURL),
              let scheme = url.scheme?.lowercased(),
              !scheme.isEmpty
        else {
            return nil
        }
        if source == .universalLink {
            guard scheme == "http" || scheme == "https",
                  let host = url.host,
                  !host.isEmpty
            else {
                return nil
            }
        }
        return rawURL
    }

    func subscribe(name rawName: String, route rawRoute: String) -> Bool {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let route = rawRoute.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !route.isEmpty else {
            return false
        }

        let bufferedDeliveries: [FaberAppleInboundURLDelivery]
        lock.lock()
        let token = UUID()
        subscriptions[name] = Subscription(token: token, route: route, lastDeliveredSequence: 0)

        if !hasEverSubscribed {
            hasEverSubscribed = true
            let drained = pendingEvents
            pendingEvents.removeAll()
            var queued: [FaberAppleInboundURLDelivery] = []
            queued.reserveCapacity(drained.count)
            for event in drained {
                nextSequence += 1
                queued.append(
                    FaberAppleInboundURLDelivery(
                        generation: generation,
                        name: name,
                        token: token,
                        sequence: nextSequence,
                        route: route,
                        event: event
                    )
                )
            }
            bufferedDeliveries = queued
        } else {
            bufferedDeliveries = []
        }
        lock.unlock()

        for delivery in bufferedDeliveries {
            enqueue(delivery)
        }
        return true
    }

    func unsubscribe(name rawName: String) -> Bool {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            return false
        }
        lock.lock()
        let removed = subscriptions.removeValue(forKey: name) != nil
        lock.unlock()
        return removed
    }

    /// Report an inbound URL string from a host shell hook.
    /// Returns `true` if accepted (buffered for cold start or queued for active subscribers),
    /// or `false` if malformed, suppressed as a duplicate, or dropped with no active subscribers.
    @discardableResult
    func report(
        rawURL: String,
        source: FaberAppleURLSource,
        eventID: String? = nil
    ) -> Bool {
        guard let validated = Self.validateRawURL(rawURL, source: source) else {
            return false
        }
        let trimmedEventID = eventID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitEventID = (trimmedEventID?.isEmpty == false) ? trimmedEventID : nil
        let now = clock()

        let deliveries: [FaberAppleInboundURLDelivery]
        lock.lock()
        pruneRecentLocked(now: now)

        if let explicitEventID {
            if recentEventIDs[explicitEventID] != nil {
                lock.unlock()
                return false
            }
            recordEventIDLocked(explicitEventID, now: now)
        } else {
            if var existing = recentByURL[validated], !existing.sources.contains(source) {
                existing.sources.insert(source)
                recentByURL[validated] = existing
                lock.unlock()
                return false
            }
            recordURLSourceLocked(validated, source: source, now: now)
        }

        if !hasEverSubscribed {
            let event = FaberAppleInboundURLEvent(url: validated, source: source, coldStart: true)
            if pendingEvents.count >= maxPendingEvents {
                pendingEvents.removeFirst()
            }
            pendingEvents.append(event)
            lock.unlock()
            return true
        }

        guard !subscriptions.isEmpty else {
            lock.unlock()
            return false
        }

        let event = FaberAppleInboundURLEvent(url: validated, source: source, coldStart: false)
        nextSequence += 1
        let sequence = nextSequence
        let currentGeneration = generation
        deliveries = subscriptions
            .sorted { $0.key < $1.key }
            .map { name, sub in
                FaberAppleInboundURLDelivery(
                    generation: currentGeneration,
                    name: name,
                    token: sub.token,
                    sequence: sequence,
                    route: sub.route,
                    event: event
                )
            }
        lock.unlock()

        for delivery in deliveries {
            enqueue(delivery)
        }
        return true
    }

    func reset() {
        lock.lock()
        generation += 1
        nextSequence = 0
        hasEverSubscribed = false
        subscriptions.removeAll()
        pendingEvents.removeAll()
        recentByURL.removeAll()
        recentEventIDs.removeAll()
        lock.unlock()
    }

    func pendingCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return pendingEvents.count
    }

    func claimDelivery(_ delivery: FaberAppleInboundURLDelivery) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard generation == delivery.generation,
              var sub = subscriptions[delivery.name],
              sub.token == delivery.token,
              sub.route == delivery.route,
              delivery.sequence > sub.lastDeliveredSequence
        else {
            return false
        }
        sub.lastDeliveredSequence = delivery.sequence
        subscriptions[delivery.name] = sub
        return true
    }

    private func enqueue(_ delivery: FaberAppleInboundURLDelivery) {
        deliver(delivery) { [weak self] in
            self?.claimDelivery(delivery) ?? false
        }
    }

    private func pruneRecentLocked(now: TimeInterval) {
        guard dedupWindow > 0 else {
            recentByURL.removeAll()
            recentEventIDs.removeAll()
            return
        }
        recentByURL = recentByURL.filter { now >= $0.value.timestamp && (now - $0.value.timestamp) <= dedupWindow }
        recentEventIDs = recentEventIDs.filter { now >= $0.value && (now - $0.value) <= dedupWindow }
    }

    private func recordURLSourceLocked(_ url: String, source: FaberAppleURLSource, now: TimeInterval) {
        guard dedupWindow > 0 else { return }
        if recentByURL[url] == nil && recentByURL.count >= Self.maxRecentEntries {
            if let oldest = recentByURL.min(by: { $0.value.timestamp < $1.value.timestamp })?.key {
                recentByURL.removeValue(forKey: oldest)
            }
        }
        recentByURL[url] = RecentURLRecord(timestamp: now, sources: [source])
    }

    private func recordEventIDLocked(_ eventID: String, now: TimeInterval) {
        guard dedupWindow > 0 else { return }
        if recentEventIDs[eventID] == nil && recentEventIDs.count >= Self.maxRecentEntries {
            if let oldest = recentEventIDs.min(by: { $0.value < $1.value })?.key {
                recentEventIDs.removeValue(forKey: oldest)
            }
        }
        recentEventIDs[eventID] = now
    }
}

/// Cross-Apple URL opening and inbound custom URL / Universal Link helper backing `apple:url/*`.
public enum FaberAppleURL {
    private static let inboundRegistry = FaberAppleInboundURLRegistry()

    /// Open a URL with the system handler.
    ///
    /// On iOS, tvOS, and visionOS the system open call is dispatched asynchronously
    /// onto `@MainActor`; the return value indicates whether `rawURL` parsed as a
    /// valid URL with a non-empty scheme.
    @discardableResult
    public static func open(_ rawURL: String) -> Bool {
        guard let url = URL(string: rawURL), let scheme = url.scheme, !scheme.isEmpty else {
            return false
        }
        #if os(macOS)
        return NSWorkspace.shared.open(url)
        #elseif os(iOS) || os(tvOS) || os(visionOS)
        Task { @MainActor in
            _ = await UIApplication.shared.open(url)
        }
        return true
        #else
        return false
        #endif
    }

    /// Encode a `FaberAppleInboundURLEvent` as a deterministic sorted-key JSON string
    /// preserving URL characters verbatim without escaping slashes.
    public static func encodeInboundEvent(_ event: FaberAppleInboundURLEvent) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(event),
              let json = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return json
    }

    /// Decode a JSON callback payload produced by `apple:url/subscribe_inbound`.
    public static func decodeInboundEvent(_ raw: String) -> FaberAppleInboundURLEvent? {
        guard let data = raw.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(FaberAppleInboundURLEvent.self, from: data)
    }

    /// Register or replace a named inbound URL callback subscription.
    ///
    /// The first valid subscription drains and clears any cold-start inbound URLs buffered
    /// before subscription. Later subscriptions and replacements never replay stale
    /// cold-start events.
    @discardableResult
    public static func subscribeInbound(name: String, callbackRoute: String) -> Bool {
        inboundRegistry.subscribe(name: name, route: callbackRoute)
    }

    /// Remove a named inbound URL callback subscription. Returns `true` if removed.
    @discardableResult
    public static func unsubscribeInbound(name: String) -> Bool {
        inboundRegistry.unsubscribe(name: name)
    }

    /// Forward an inbound `URL` from SwiftUI `.onOpenURL` or AppKit `application(_:open:)`.
    ///
    /// Full URLs are never written to logs. Returns `true` if accepted (buffered for cold
    /// start or queued for active subscribers).
    @discardableResult
    public static func reportInboundURL(
        _ url: URL,
        source: FaberAppleURLSource = .openURL,
        eventID: String? = nil
    ) -> Bool {
        inboundRegistry.report(rawURL: url.absoluteString, source: source, eventID: eventID)
    }

    /// Forward a raw inbound URL string from a host shell hook.
    ///
    /// Full URLs are never written to logs. Returns `true` if accepted (buffered for cold
    /// start or queued for active subscribers).
    @discardableResult
    public static func reportInboundURL(
        _ rawURL: String,
        source: FaberAppleURLSource = .openURL,
        eventID: String? = nil
    ) -> Bool {
        inboundRegistry.report(rawURL: rawURL, source: source, eventID: eventID)
    }

    /// Forward a Universal Link browsing activity (`NSUserActivityTypeBrowsingWeb`).
    ///
    /// Non-browsing activities, missing `webpageURL`s, and non-`http`/`https` or hostless
    /// URLs are rejected returning `false`. Full URLs are never written to logs.
    @discardableResult
    public static func reportUserActivity(
        _ activity: NSUserActivity,
        eventID: String? = nil
    ) -> Bool {
        guard activity.activityType == NSUserActivityTypeBrowsingWeb,
              let webpageURL = activity.webpageURL
        else {
            return false
        }
        return inboundRegistry.report(
            rawURL: webpageURL.absoluteString,
            source: .universalLink,
            eventID: eventID
        )
    }

    /// Remove all inbound URL subscriptions, clear cold-start buffer and deduplication
    /// history, and suppress any late queued callbacks (useful on teardown or in tests).
    public static func resetInbound() {
        inboundRegistry.reset()
    }
}
