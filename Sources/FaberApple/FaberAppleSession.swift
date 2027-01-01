import Foundation

/// Installs an application's generated routes and host hook once for the lifetime of this object.
@MainActor
public final class FaberAppleBootstrap {
    private let installer: @MainActor () -> Void
    private var installed = false

    public private(set) var installCount = 0

    public init(installer: @escaping @MainActor () -> Void) {
        self.installer = installer
    }

    public func installIfNeeded() {
        guard !installed else { return }
        installed = true
        installCount += 1
        installer()
    }
}

/// Owns one UI invalidation observer and one generated lifecycle subscription.
@MainActor
public final class FaberAppleSession {
    public typealias Subscription = @MainActor () throws -> Bool
    public typealias Unsubscription = @MainActor @Sendable () -> Void
    public typealias InvalidationHandler = @MainActor @Sendable (String) -> Void

    private static var lifecycleOwners: [String: UUID] = [:]

    private let bootstrap: FaberAppleBootstrap
    private let subscribe: Subscription
    private let unsubscribe: Unsubscription
    private let subscriptionName: String
    private var observerToken: UUID?
    private var owner: UUID?
    private var preparing = false

    /// Use the same name as the generated subscribe and unsubscribe calls.
    public init(
        bootstrap: FaberAppleBootstrap,
        subscriptionName: String,
        subscribe: @escaping Subscription,
        unsubscribe: @escaping Unsubscription
    ) {
        self.bootstrap = bootstrap
        self.subscriptionName = subscriptionName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.subscribe = subscribe
        self.unsubscribe = unsubscribe
    }

    public var isObserving: Bool { observerToken != nil }
    public var isLifecycleSubscribed: Bool { owner != nil && Self.lifecycleOwners[subscriptionName] == owner }

    /// Installs once, observes once, and retries an unsuccessful lifecycle subscription later.
    public func prepare(onInvalidation: @escaping InvalidationHandler) throws {
        guard !preparing else { return }
        preparing = true
        defer { preparing = false }
        bootstrap.installIfNeeded()
        if observerToken == nil {
            observerToken = FaberAppleEvents.addUIInvalidationObserver(onInvalidation)
        }
        guard !isLifecycleSubscribed else { return }
        // The host may deliver the current phase synchronously inside subscribe.
        // Publish the token first so a nested teardown or replacement wins.
        let token = UUID()
        let previous = Self.lifecycleOwners.updateValue(token, forKey: subscriptionName)
        owner = token
        var accepted = false
        defer {
            if !accepted && Self.lifecycleOwners[subscriptionName] == token {
                Self.lifecycleOwners[subscriptionName] = previous
                owner = nil
            }
        }
        accepted = try subscribe()
    }

    public func teardown() {
        if let observerToken {
            FaberAppleEvents.removeUIInvalidationObserver(observerToken)
            self.observerToken = nil
        }
        if let owner {
            self.owner = nil
            Self.release(owner, name: subscriptionName, unsubscribe: unsubscribe)
        }
    }

    private static func release(_ owner: UUID, name: String, unsubscribe: Unsubscription) {
        guard lifecycleOwners[name] == owner else { return }
        lifecycleOwners[name] = nil
        unsubscribe()
    }

    deinit {
        if let observerToken { FaberAppleEvents.removeUIInvalidationObserver(observerToken) }
        if let owner {
            Task { @MainActor [subscriptionName, unsubscribe] in
                Self.release(owner, name: subscriptionName, unsubscribe: unsubscribe)
            }
        }
    }
}
