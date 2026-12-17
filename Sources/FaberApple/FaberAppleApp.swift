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
    public static func dispatch(
        route: String,
        payload: String = "",
        logSubsystem: String = "org.faberlang.apple",
        logCategory: String = "events"
    ) {
        let trimmed = route.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        FaberAppleMain.async {
            do {
                _ = try FaberSermo.answer(trimmed, opener: payload)
            } catch {
                FaberAppleOS.log(
                    "callback route '\(trimmed)' failed: \(error)",
                    subsystem: logSubsystem,
                    category: logCategory
                )
            }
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
private final class FaberAppleAppDelegate: NSObject, NSApplicationDelegate {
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

    func applicationWillTerminate(_ notification: Notification) {
        FaberAppleEvents.dispatch(route: terminateRoute, payload: "")
    }
}
#endif

/// App lifecycle, event loop runner, activation policy, named timers, and Launch at Login.
public enum FaberAppleApp {
    private static let timerRegistry = FaberAppleTimerRegistry()
    #if os(macOS)
    @MainActor
    private static var retainedDelegate: FaberAppleAppDelegate?
    #endif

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
