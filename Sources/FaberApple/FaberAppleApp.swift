import Foundation
import FaberRuntime
#if os(macOS)
import AppKit
import ServiceManagement
#endif

/// Internal Swift 6 concurrency helpers for main-actor UI operations and Host -> Faber callbacks.
enum FaberAppleMain {
    static func sync<T: Sendable>(_ work: @MainActor @Sendable () -> T) -> T {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { work() }
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated { work() }
        }
    }

    static func async(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { work() }
            }
        }
    }
}

/// Thread-safe registry of SwiftUI/host UI-invalidation observers.
final class FaberAppleUIInvalidationRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var primary: FaberAppleEvents.UIInvalidationObserver?
    private var listeners: [UUID: FaberAppleEvents.UIInvalidationObserver] = [:]

    func getPrimary() -> FaberAppleEvents.UIInvalidationObserver? {
        lock.lock()
        defer { lock.unlock() }
        return primary
    }

    func setPrimary(_ observer: FaberAppleEvents.UIInvalidationObserver?) {
        lock.lock()
        defer { lock.unlock() }
        primary = observer
    }

    func add(_ observer: @escaping FaberAppleEvents.UIInvalidationObserver) -> UUID {
        let token = UUID()
        lock.lock()
        listeners[token] = observer
        lock.unlock()
        return token
    }

    func remove(_ token: UUID) {
        lock.lock()
        listeners.removeValue(forKey: token)
        lock.unlock()
    }

    func removeAll() {
        lock.lock()
        primary = nil
        listeners.removeAll()
        lock.unlock()
    }

    func snapshot() -> [FaberAppleEvents.UIInvalidationObserver] {
        lock.lock()
        defer { lock.unlock() }
        var result: [FaberAppleEvents.UIInvalidationObserver] = []
        if let primary {
            result.append(primary)
        }
        result.append(contentsOf: listeners.values)
        return result
    }
}

/// Shared Host -> Faber event dispatcher matching `faberlang/cloudflare`'s callback-route pattern.
///
/// All Host -> Faber callbacks and UI invalidations are serialized on `@MainActor` (executed
/// inline if already on the main thread, or hopped via `DispatchQueue.main.async` from background
/// queues) so shared Faber state and SwiftUI views never race.
public enum FaberAppleEvents {
    public typealias UIInvalidationObserver = @MainActor @Sendable (String) -> Void

    private static let uiRegistry = FaberAppleUIInvalidationRegistry()

    /// Optional single-observer convenience hook invoked on `@MainActor` when Faber calls `apple:app/notify_ui`.
    public static var onUIInvalidated: UIInvalidationObserver? {
        get { uiRegistry.getPrimary() }
        set { uiRegistry.setPrimary(newValue) }
    }

    /// Register a token-backed UI invalidation observer invoked on `@MainActor` for `apple:app/notify_ui`.
    @discardableResult
    public static func addUIInvalidationObserver(_ observer: @escaping UIInvalidationObserver) -> UUID {
        uiRegistry.add(observer)
    }

    /// Unregister a previously registered UI invalidation observer token.
    public static func removeUIInvalidationObserver(_ token: UUID) {
        uiRegistry.remove(token)
    }

    /// Clear `onUIInvalidated` and all registered UI invalidation observers (useful in tests).
    public static func removeAllUIInvalidationObservers() {
        uiRegistry.removeAll()
    }

    /// Notify registered SwiftUI/host observers on `@MainActor` that state under `topic` changed.
    public static func notifyUI(topic: String = "") {
        let observers = uiRegistry.snapshot()
        guard !observers.isEmpty else { return }
        FaberAppleMain.async {
            for observer in observers {
                observer(topic)
            }
        }
    }

    /// Invoke a Faber `answer` route serially on `@MainActor` with a string payload, logging any uncaught fault.
    /// When `shouldDeliver` returns `false` on `@MainActor` (for example after subscription replacement,
    /// removal, or a newer lifecycle transition), the late event is dropped without invoking `route`.
    /// When `redactErrorDetails` is `true`, fault logs omit the thrown error description so sensitive
    /// payloads (such as full inbound URLs) are never written to logs.
    public static func dispatch(
        route: String,
        payload: String = "",
        logSubsystem: String = "org.faberlang.apple",
        logCategory: String = "events",
        redactErrorDetails: Bool = false,
        shouldDeliver: @escaping @Sendable () -> Bool = { true }
    ) {
        let trimmed = route.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        FaberAppleMain.async {
            guard shouldDeliver() else { return }
            do {
                _ = try FaberSermo.answer(trimmed, opener: payload)
            } catch {
                let message = redactErrorDetails
                    ? "callback route '\(trimmed)' failed (error details redacted)"
                    : "callback route '\(trimmed)' failed: \(error)"
                FaberAppleOS.log(
                    message,
                    subsystem: logSubsystem,
                    category: logCategory
                )
            }
        }
    }
}

/// Normalized cross-Apple application lifecycle phases reported by the host shell.
public enum FaberAppleLifecyclePhase: String, Sendable, Equatable, CaseIterable {
    case active
    case inactive
    case background

    public init?(token: String) {
        self.init(rawValue: token)
    }
}

/// Pending serialized lifecycle callback delivery tagged with subscription identity and sequence.
struct FaberAppleLifecycleDelivery: Sendable, Equatable {
    let name: String
    let token: UUID
    let sequence: Int
    let route: String
    let phase: FaberAppleLifecyclePhase
}

/// Thread-safe registry managing named lifecycle subscriptions, initial phase delivery,
/// transition deduplication, replacement, removal, and late-event rejection.
final class FaberAppleLifecycleRegistry: @unchecked Sendable {
    typealias DeliverySink = @Sendable (FaberAppleLifecycleDelivery, @escaping @Sendable () -> Bool) -> Void

    private struct Subscription {
        let token: UUID
        let route: String
        var lastDeliveredSequence: Int
    }

    private let lock = NSLock()
    private var phase: FaberAppleLifecyclePhase?
    private var nextSequence = 0
    private var subscriptions: [String: Subscription] = [:]
    private let deliver: DeliverySink

    init(
        deliver: @escaping DeliverySink = { delivery, shouldDeliver in
            FaberAppleEvents.dispatch(
                route: delivery.route,
                payload: delivery.phase.rawValue,
                logCategory: "lifecycle",
                shouldDeliver: shouldDeliver
            )
        }
    ) {
        self.deliver = deliver
    }

    func currentPhase() -> FaberAppleLifecyclePhase? {
        lock.lock()
        defer { lock.unlock() }
        return phase
    }

    func subscribe(name rawName: String, route rawRoute: String) -> Bool {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let route = rawRoute.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !route.isEmpty else {
            return false
        }

        let initialDelivery: FaberAppleLifecycleDelivery?
        lock.lock()
        let token = UUID()
        subscriptions[name] = Subscription(token: token, route: route, lastDeliveredSequence: 0)
        if let current = phase {
            nextSequence += 1
            initialDelivery = FaberAppleLifecycleDelivery(
                name: name,
                token: token,
                sequence: nextSequence,
                route: route,
                phase: current
            )
        } else {
            initialDelivery = nil
        }
        lock.unlock()

        if let initialDelivery {
            enqueue(initialDelivery)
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

    func report(_ nextPhase: FaberAppleLifecyclePhase) -> Bool {
        let deliveries: [FaberAppleLifecycleDelivery]
        lock.lock()
        if phase == nextPhase {
            lock.unlock()
            return false
        }
        phase = nextPhase
        nextSequence += 1
        let sequence = nextSequence
        deliveries = subscriptions.map { name, sub in
            FaberAppleLifecycleDelivery(
                name: name,
                token: sub.token,
                sequence: sequence,
                route: sub.route,
                phase: nextPhase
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
        phase = nil
        subscriptions.removeAll()
        lock.unlock()
    }

    func claimDelivery(_ delivery: FaberAppleLifecycleDelivery) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard var sub = subscriptions[delivery.name],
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

    private func enqueue(_ delivery: FaberAppleLifecycleDelivery) {
        deliver(delivery) { [weak self] in
            self?.claimDelivery(delivery) ?? false
        }
    }
}

/// Manages named `DispatchSourceTimer` instances that fire Host -> Faber callback routes.
final class FaberAppleTimerRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var timers: [String: DispatchSourceTimer] = [:]

    func start(name: String, intervalMs: Int, repeats: Bool, callbackRoute: String) {
        let clampedMs = max(1, intervalMs)
        let queue = DispatchQueue.main
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let deadline = DispatchTime.now() + .milliseconds(clampedMs)
        if repeats {
            timer.schedule(deadline: deadline, repeating: .milliseconds(clampedMs))
        } else {
            timer.schedule(deadline: deadline)
        }
        timer.setEventHandler { [weak self] in
            if !repeats {
                self?.stop(name: name)
            }
            FaberAppleEvents.dispatch(route: callbackRoute, payload: name)
        }

        lock.lock()
        let previous = timers.updateValue(timer, forKey: name)
        lock.unlock()
        previous?.cancel()
        timer.resume()
    }

    func stop(name: String) {
        lock.lock()
        let existing = timers.removeValue(forKey: name)
        lock.unlock()
        existing?.cancel()
    }

    func stopAll() {
        lock.lock()
        let all = Array(timers.values)
        timers.removeAll()
        lock.unlock()
        for timer in all {
            timer.cancel()
        }
    }
}

#if os(macOS)
@MainActor
final class FaberAppleAppDelegate: NSObject, NSApplicationDelegate {
    let launchRoute: String
    let terminateRoute: String

    init(launchRoute: String, terminateRoute: String) {
        self.launchRoute = launchRoute
        self.terminateRoute = terminateRoute
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        FaberAppleEvents.dispatch(route: launchRoute, payload: "")
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        FaberAppleApp.reportLifecyclePhase(.active)
    }

    func applicationDidResignActive(_ notification: Notification) {
        FaberAppleApp.reportLifecyclePhase(.inactive)
    }

    func applicationDidHide(_ notification: Notification) {
        FaberAppleApp.reportLifecyclePhase(.background)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            FaberAppleURL.reportInboundURL(url, source: .appDelegate)
        }
    }

    func application(
        _ application: NSApplication,
        continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void
    ) -> Bool {
        FaberAppleURL.reportUserActivity(userActivity)
    }

    func applicationWillTerminate(_ notification: Notification) {
        FaberAppleEvents.dispatch(route: terminateRoute, payload: "")
    }
}
#endif

/// App lifecycle, event loop runner, activation policy, named timers, and Launch at Login.
public enum FaberAppleApp {
    private static let timerRegistry = FaberAppleTimerRegistry()
    private static let lifecycleRegistry = FaberAppleLifecycleRegistry()
    #if os(macOS)
    @MainActor
    private static var retainedDelegate: FaberAppleAppDelegate?
    #endif

    /// Current aggregate lifecycle phase reported by the application shell, or `nil` if unset.
    public static var lifecyclePhase: FaberAppleLifecyclePhase? {
        lifecycleRegistry.currentPhase()
    }

    /// Record the actual aggregate lifecycle phase from the application shell (SwiftUI `ScenePhase`
    /// or AppKit delegate). Duplicate consecutive phases are ignored.
    /// Returns `true` if the phase changed and transitions were queued.
    @discardableResult
    public static func reportLifecyclePhase(_ phase: FaberAppleLifecyclePhase) -> Bool {
        lifecycleRegistry.report(phase)
    }

    /// Record a raw phase token (`"active"`, `"inactive"`, or `"background"`).
    /// Unknown tokens are ignored and return `false` without mutating state.
    @discardableResult
    public static func reportLifecyclePhase(_ rawPhase: String) -> Bool {
        guard let phase = FaberAppleLifecyclePhase(token: rawPhase) else {
            return false
        }
        return lifecycleRegistry.report(phase)
    }

    /// Register or replace a named lifecycle callback subscription.
    /// If the application shell has already reported a real aggregate phase, delivers it
    /// immediately as the initial event via `FaberAppleEvents`.
    @discardableResult
    public static func subscribeLifecycle(name: String, callbackRoute: String) -> Bool {
        lifecycleRegistry.subscribe(name: name, route: callbackRoute)
    }

    /// Remove a named lifecycle callback subscription. Returns `true` if removed.
    @discardableResult
    public static func unsubscribeLifecycle(name: String) -> Bool {
        lifecycleRegistry.unsubscribe(name: name)
    }

    /// Remove all lifecycle subscriptions and clear the reported phase (useful in tests).
    public static func resetLifecycle() {
        lifecycleRegistry.reset()
    }

    /// Start the macOS `NSApplication` runloop, invoke `launchRoute` once finished launching,
    /// and invoke `terminateRoute` before exit. Does not return until the application quits.
    ///
    /// On non-macOS platforms, invokes `launchRoute` directly and returns.
    public static func run(
        policy: String = "accessory",
        launchRoute: String = "",
        terminateRoute: String = ""
    ) {
        #if os(macOS)
        FaberAppleMain.sync {
            let app = NSApplication.shared
            applyPolicyOnMain(policy, to: app)
            let delegate = FaberAppleAppDelegate(
                launchRoute: launchRoute,
                terminateRoute: terminateRoute
            )
            retainedDelegate = delegate
            app.delegate = delegate
            app.run()
        }
        #else
        FaberAppleEvents.dispatch(route: launchRoute, payload: "")
        #endif
    }

    /// Convenience entrypoint for pure-Faber macOS apps: installs `host` on `FaberSermo`
    /// and runs the `NSApplication` event loop.
    public static func run(
        host: FaberAppleHost,
        policy: String = "accessory",
        launchRoute: String = "",
        terminateRoute: String = ""
    ) {
        host.install()
        run(policy: policy, launchRoute: launchRoute, terminateRoute: terminateRoute)
    }

    /// Set the macOS activation policy: `"regular"`, `"accessory"`, or `"prohibited"`.
    public static func setPolicy(_ policy: String) {
        #if os(macOS)
        FaberAppleMain.async {
            applyPolicyOnMain(policy, to: NSApplication.shared)
        }
        #else
        _ = policy
        #endif
    }

    /// Activate the application and bring its windows to the foreground.
    public static func activate() {
        #if os(macOS)
        FaberAppleMain.async {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        #endif
    }

    /// Terminate the application cleanly (invoking `terminateRoute` if configured).
    public static func quit() {
        timerRegistry.stopAll()
        FaberAppleProcess.terminateAll()
        #if os(macOS)
        FaberAppleMain.async {
            NSApplication.shared.terminate(nil)
        }
        #endif
    }

    /// Start or replace a named timer that invokes `callbackRoute` with `name` as opener.
    public static func startTimer(
        name: String,
        intervalMs: Int,
        repeats: Bool = true,
        callbackRoute: String
    ) {
        timerRegistry.start(
            name: name,
            intervalMs: intervalMs,
            repeats: repeats,
            callbackRoute: callbackRoute
        )
    }

    /// Stop a named timer if running.
    public static func stopTimer(name: String) {
        timerRegistry.stop(name: name)
    }

    /// Stop all active timers (useful in tests or shutdown hooks).
    public static func stopAllTimers() {
        timerRegistry.stopAll()
    }

    /// Signal SwiftUI/host observers on `@MainActor` that observable Faber state under `topic` changed.
    public static func notifyUI(topic: String = "") {
        FaberAppleEvents.notifyUI(topic: topic)
    }

    /// Query Launch at Login registration status via `SMAppService.mainApp`.
    /// Returns `"enabled"`, `"not_registered"`, `"requires_approval"`, `"not_found"`, or `"unsupported"`.
    public static func launchAtLoginStatus() -> String {
        #if os(macOS)
        switch SMAppService.mainApp.status {
        case .enabled:
            return "enabled"
        case .notRegistered:
            return "not_registered"
        case .requiresApproval:
            return "requires_approval"
        case .notFound:
            return "not_found"
        @unknown default:
            return "unknown"
        }
        #else
        return "unsupported"
        #endif
    }

    /// Register or unregister the app for Launch at Login via `SMAppService.mainApp`.
    @discardableResult
    public static func setLaunchAtLogin(_ enabled: Bool) -> Bool {
        #if os(macOS)
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return true
        } catch {
            FaberAppleOS.log("SMAppService.mainApp(\(enabled)) failed: \(error)")
            return false
        }
        #else
        _ = enabled
        return false
        #endif
    }

    #if os(macOS)
    @MainActor
    private static func applyPolicyOnMain(_ policy: String, to app: NSApplication) {
        switch policy.lowercased() {
        case "regular":
            app.setActivationPolicy(.regular)
        case "prohibited":
            app.setActivationPolicy(.prohibited)
        default:
            app.setActivationPolicy(.accessory)
        }
    }
    #endif
}
