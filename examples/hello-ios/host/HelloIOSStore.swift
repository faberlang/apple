import Foundation
import Observation
import FaberApple
import FaberRuntime

/// Conform `FaberAppleHost` directly to the generated `FaberHost` protocol:
/// every `apple_*` route required by `examples/hello-ios` is implemented here.
extension FaberAppleHost: FaberHost {}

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
            installFaberHost(HelloIOSSmokeBridge.shared.makeHost())
            #else
            installFaberHost(FaberAppleHost(logSubsystem: APP_STORAGE_DIR))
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

/// Thread-safe holder for a single `FaberAppleEvents` UI invalidation token.
///
/// Removes only its own token on explicit `take()`/`teardown()` or if the owning store
/// is released without explicit teardown. Safe to access from Swift 6 nonisolated `deinit`.
private final class ObserverTokenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var token: UUID?

    var current: UUID? {
        lock.lock()
        defer { lock.unlock() }
        return token
    }

    func store(_ newToken: UUID) -> UUID? {
        lock.lock()
        let previous = token
        token = newToken
        lock.unlock()
        return previous
    }

    func take() -> UUID? {
        lock.lock()
        defer { lock.unlock() }
        let existing = token
        token = nil
        return existing
    }

    deinit {
        if let existing = take() {
            FaberAppleEvents.removeUIInvalidationObserver(existing)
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
        guard observerToken.current == nil else { return }
        let token = FaberAppleEvents.addUIInvalidationObserver { [weak self] topic in
            self?.handleInvalidation(topic: topic)
        }
        if let previous = observerToken.store(token) {
            FaberAppleEvents.removeUIInvalidationObserver(previous)
        }
    }

    /// Explicitly detach only this store's UI invalidation observer token.
    /// Does not reset `FaberSermo` or disturb any other registered observers.
    func teardown() {
        guard let token = observerToken.take() else { return }
        FaberAppleEvents.removeUIInvalidationObserver(token)
    }

    /// Deliver the real initial or updated SwiftUI `scenePhase` token to generated Faber.
    func handleScenePhase(_ rawPhase: String) {
        prepare()
        phaseDeliveryCount += 1
        if let current = session {
            session = session_phase(session: current, phase: rawPhase)
        } else {
            sessionStartCount += 1
            if heartbeatIntervalMs == DEFAULT_HEARTBEAT_MS {
                session = bootstrap_app(initial_phase: rawPhase)
            } else {
                session = load_session(initial_phase: rawPhase, interval_ms: heartbeatIntervalMs)
            }
        }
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

    private func handleInvalidation(topic: String) {
        invalidationCount += 1
        lastInvalidationTopic = topic
        refreshSnapshot()
    }
}
