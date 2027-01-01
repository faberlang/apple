import Foundation
import Observation
import FaberApple
import FaberRuntime

/// Conform `FaberAppleHost` directly to the generated `FaberHost` protocol:
/// every `apple_*` route required by `examples/hello-ios` is implemented here.
extension FaberAppleHost: FaberHost {}

/// Swift emission in 1.45 projects untyped route faults to kind and path. Preserve
/// the example's user-facing storage and timer diagnostics as typed error values.
func installHelloIOSHost(_ host: any FaberHost) {
    installFaberHost(host)
    guard let dispatch = FaberSermo.hostDispatch else {
        preconditionFailure("Generated host did not install its dispatch hook")
    }
    FaberSermo.installHost { route, opener in
        do {
            return try dispatch(route, opener)
        } catch let fault as FaberSermoFault {
            switch route {
            case "@faberlang/apple:fs/app_support_dir", "@faberlang/apple:fs/read_text_checked",
                 "@faberlang/apple:fs/write_text", "@faberlang/apple:app/start_timer",
                 "@faberlang/apple:app/stop_timer":
                throw FaberRuntimeError.value(FaberValor.textus(fault.message))
            default:
                throw fault
            }
        }
    }
}

/// Installs generated Faber routes and the Apple host dispatch hook strictly once per process.
///
/// Production code never resets `FaberSermo` or clears unrelated UI invalidation observers.
@MainActor
final class HelloIOSProcessBootstrap {
    static let shared = HelloIOSProcessBootstrap()

    private(set) var installCount = 0
    private var installed = false
    private let installer: () -> Void

    init(
        installer: @escaping () -> Void = {
            faberInstallRoutes()
            #if DEBUG && targetEnvironment(simulator)
            installHelloIOSHost(HelloIOSSmokeBridge.shared.makeHost())
            #else
            installHelloIOSHost(FaberAppleHost(logSubsystem: APP_STORAGE_DIR))
            #endif
        }
    ) {
        self.installer = installer
    }

    func installIfNeeded() {
        guard !installed else { return }
        installer()
        installed = true
        installCount += 1
    }
}

/// Thread-safe holder for a single `FaberAppleEvents` UI invalidation token and optional
/// shared lifecycle subscription name.
///
/// Removes only its own token/subscription on explicit `teardown()` or if the owning store
/// is released without explicit teardown. Safe to access from Swift 6 nonisolated `deinit`.
private final class ObserverTokenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var token: UUID?
    private var lifecycleSubscription: String?

    var current: UUID? {
        lock.lock()
        defer { lock.unlock() }
        return token
    }

    var currentLifecycleSubscription: String? {
        lock.lock()
        defer { lock.unlock() }
        return lifecycleSubscription
    }

    func store(_ newToken: UUID) -> UUID? {
        lock.lock()
        let previous = token
        token = newToken
        lock.unlock()
        return previous
    }

    func setLifecycleSubscription(_ name: String?) {
        lock.lock()
        lifecycleSubscription = name
        lock.unlock()
    }

    func take() -> UUID? {
        lock.lock()
        defer { lock.unlock() }
        let existing = token
        token = nil
        return existing
    }

    func takeLifecycleSubscription() -> String? {
        lock.lock()
        defer { lock.unlock() }
        let existing = lifecycleSubscription
        lifecycleSubscription = nil
        return existing
    }

    deinit {
        if let existing = take() {
            FaberAppleEvents.removeUIInvalidationObserver(existing)
        }
        if let name = takeLifecycleSubscription() {
            _ = Apple.unsubscribe_lifecycle(name)
        }
    }
}

/// Thin app-owned `@MainActor @Observable` store binding SwiftUI to the generated Faber core.
///
/// All storage, dirty-tracking, save-acknowledgement, protected-load, scene-phase, and
/// timer-generation decisions stay strictly inside the generated Faber package.
@MainActor
@Observable
final class HelloIOSStore {
    static let shared = HelloIOSStore()

    private let bootstrap: HelloIOSProcessBootstrap
    private let heartbeatIntervalMs: Int
    private nonisolated let observerToken = ObserverTokenBox()
    private var session: AppSession?

    private(set) var snapshot: AppSnapshot?
    private(set) var invalidationCount = 0
    private(set) var lastInvalidationTopic = ""
    private(set) var sessionStartCount = 0
    private(set) var phaseDeliveryCount = 0

    init(
        bootstrap: HelloIOSProcessBootstrap = .shared,
        heartbeatIntervalMs: Int = DEFAULT_HEARTBEAT_MS
    ) {
        self.bootstrap = bootstrap
        self.heartbeatIntervalMs = heartbeatIntervalMs
    }

    // MARK: - Read-only projections from generated Faber snapshot

    var isLoaded: Bool { snapshot != nil }
    var notes: [Models.Note] { snapshot?.notes ?? [] }
    var noteCount: Int { snapshot?.note_count ?? 0 }
    var tickCount: Int { snapshot?.tick_count ?? 0 }
    var phase: String { snapshot?.phase ?? Models.PHASE_UNSET }
    var timerRunning: Bool { snapshot?.timer_running ?? false }
    var timerGeneration: Int { snapshot?.timer_generation ?? 0 }
    var activeTimerName: String { snapshot?.active_timer_name ?? "" }
    var loadState: String { snapshot?.load_state ?? Models.LOAD_UNLOADED }
    var isProtected: Bool { snapshot?.is_protected ?? false }
    var canEdit: Bool { snapshot?.can_edit ?? false }
    var dirty: Bool { snapshot?.dirty ?? false }
    var revision: Int { snapshot?.revision ?? 0 }
    var lastSavedRevision: Int { snapshot?.last_saved_revision ?? 0 }
    var loadError: String { snapshot?.load_error ?? "" }
    var saveError: String { snapshot?.save_error ?? "" }
    var hostError: String { snapshot?.host_error ?? "" }
    var storagePath: String { snapshot?.storage_path ?? "" }
    var isObserving: Bool { observerToken.current != nil }
    var activeObserverToken: UUID? { observerToken.current }
    var isLifecycleSubscribed: Bool { observerToken.currentLifecycleSubscription != nil }

    var timerStatusSummary: String {
        if timerRunning {
            return activeTimerName.isEmpty ? "Running" : "Running · \(activeTimerName)"
        }
        return "Stopped"
    }

    var saveStatusSummary: String {
        if !isLoaded {
            return "Waiting for scene phase"
        }
        if isProtected {
            return "Protected · read-only"
        }
        if !saveError.isEmpty {
            return "Save failed · rev \(lastSavedRevision)"
        }
        if dirty {
            return "Unsaved · rev \(revision) (saved \(lastSavedRevision))"
        }
        if lastSavedRevision > 0 {
            return "Saved · rev \(lastSavedRevision)"
        }
        return "Clean · loaded"
    }

    // MARK: - Lifecycle & observer registration

    /// Idempotently install Faber routes/host once per process and attach this store's UI observer.
    func prepare() {
        bootstrap.installIfNeeded()
        startObserving()
        #if DEBUG && targetEnvironment(simulator)
        HelloIOSSmokeBridge.shared.attach(to: self)
        #endif
    }

    /// Register this store's single token-based UI invalidation observer if not already active.
    func startObserving() {
        bootstrap.installIfNeeded()
        if observerToken.current == nil {
            let token = FaberAppleEvents.addUIInvalidationObserver { [weak self] topic in
                self?.handleInvalidation(topic: topic)
            }
            if let previous = observerToken.store(token) {
                FaberAppleEvents.removeUIInvalidationObserver(previous)
            }
        }
        if session != nil {
            ensureLifecycleSubscription()
        }
    }

    /// Explicitly detach only this store's UI invalidation observer token and lifecycle subscription.
    /// Does not reset `FaberSermo` or disturb any other registered observers.
    func teardown() {
        if let token = observerToken.take() {
            FaberAppleEvents.removeUIInvalidationObserver(token)
        }
        if observerToken.takeLifecycleSubscription() != nil {
            _ = unsubscribe_app_lifecycle()
        }
    }

    /// Deliver the real initial or updated SwiftUI `scenePhase` token through the shared
    /// `FaberAppleApp` lifecycle contract to generated Faber.
    func handleScenePhase(_ rawPhase: String) {
        prepare()
        phaseDeliveryCount += 1
        if session == nil {
            sessionStartCount += 1
            session = open_session(interval_ms: heartbeatIntervalMs)
            ensureLifecycleSubscription()
        }
        _ = FaberAppleApp.reportLifecyclePhase(rawPhase)
        refreshSnapshot()
    }

    // MARK: - User intents (delegated directly to generated Faber)

    func addNote(title: String = "New Note", body: String = "") {
        guard let current = session else { return }
        session = session_add_note(session: current, title: title, body: body)
        refreshSnapshot()
    }

    func editNote(id: Int, title: String, body: String) {
        guard let current = session else { return }
        session = session_edit_note(session: current, id: id, title: title, body: body)
        refreshSnapshot()
    }

    func deleteNote(id: Int) {
        guard let current = session else { return }
        session = session_delete_note(session: current, id: id)
        refreshSnapshot()
    }

    func save() {
        guard let current = session else { return }
        session = session_save(session: current)
        refreshSnapshot()
    }

    func reload() {
        guard let current = session else { return }
        session = reload_session(session: current)
        refreshSnapshot()
    }

    func refreshSnapshot() {
        guard let current = session else { return }
        snapshot = session_snapshot(session: current)
        #if DEBUG && targetEnvironment(simulator)
        HelloIOSSmokeBridge.shared.recordSnapshot(from: self)
        #endif
    }

    private func ensureLifecycleSubscription() {
        guard observerToken.currentLifecycleSubscription == nil else { return }
        let result = subscribe_app_lifecycle()
        if result.ok && result.value {
            observerToken.setLifecycleSubscription(LIFECYCLE_SUBSCRIPTION_NAME)
        }
    }

    private func handleInvalidation(topic: String) {
        invalidationCount += 1
        lastInvalidationTopic = topic
        if topic == "phase", let current = session {
            session = sync_session_lifecycle(session: current)
        }
        refreshSnapshot()
    }
}
