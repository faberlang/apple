import Foundation
import FaberApple
import FaberRuntime

/// Spy subclass of `FaberAppleHost` that uses a temporary storage root and isolated UserDefaults
/// suite, counts timer starts/stops and file writes, and allows injecting deterministic host faults.
final class RecordingAppleHost: FaberAppleHost, @unchecked Sendable {
    let storageRoot: URL
    private let lock = NSLock()

    var baseDirOverride: String?
    var throwOnBaseDir: Error?
    var throwOnRead: Error?
    var writeResultOverride: Bool?
    var throwOnWrite: Error?
    var throwOnStartTimer: Error?
    var throwOnStopTimer: Error?
    var forwardTimersToSuper = false

    private(set) var readPaths: [String] = []
    private(set) var writePaths: [String] = []
    private(set) var startedTimers: [(name: String, intervalMs: Int, repeats: Bool, route: String)] = []
    private(set) var stoppedTimers: [String] = []

    init(storageRoot: URL, defaultsSuiteName: String) {
        self.storageRoot = storageRoot
        super.init(defaultsSuiteName: defaultsSuiteName)
    }

    func resetCounts() {
        lock.lock()
        readPaths.removeAll()
        writePaths.removeAll()
        startedTimers.removeAll()
        stoppedTimers.removeAll()
        lock.unlock()
    }

    override func apple_fs_app_support_dir() throws -> String {
        if let err = throwOnBaseDir {
            throw err
        }
        if let override = baseDirOverride {
            return override
        }
        return storageRoot.path
    }

    override func apple_fs_read_text_checked(_ path: String) throws -> String {
        lock.lock()
        readPaths.append(path)
        lock.unlock()
        if let err = throwOnRead {
            throw err
        }
        return try super.apple_fs_read_text_checked(path)
    }

    override func apple_fs_write_text(_ args: [String]) throws -> Bool {
        lock.lock()
        if let first = args.first {
            writePaths.append(first)
        }
        lock.unlock()
        if let err = throwOnWrite {
            throw err
        }
        if let override = writeResultOverride {
            return override
        }
        return try super.apple_fs_write_text(args)
    }

    override func apple_app_start_timer(_ args: [String]) throws {
        guard args.count >= 4, let intervalMs = Int(args[1]) else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:app/start_timer expects [name, intervalMs, repeats, callbackRoute]"
            )
        }
        let lowered = args[2].lowercased()
        let repeats = lowered == "true" || lowered == "1" || lowered == "yes"
        lock.lock()
        startedTimers.append((name: args[0], intervalMs: intervalMs, repeats: repeats, route: args[3]))
        lock.unlock()
        if let err = throwOnStartTimer {
            throw err
        }
        if forwardTimersToSuper {
            try super.apple_app_start_timer(args)
        }
    }

    override func apple_app_stop_timer(_ name: String) throws {
        lock.lock()
        stoppedTimers.append(name)
        lock.unlock()
        if let err = throwOnStopTimer {
            throw err
        }
        if forwardTimersToSuper {
            try super.apple_app_stop_timer(name)
        }
    }
}

final class InvalidationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    var topics: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return recorded.count
    }

    func record(_ topic: String) {
        lock.lock()
        recorded.append(topic)
        lock.unlock()
    }

    func reset() {
        lock.lock()
        recorded.removeAll()
        lock.unlock()
    }
}

private struct TestFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

private func expect(_ condition: Bool, _ message: String = "assertion failed") throws {
    if !condition {
        throw TestFailure(message: message)
    }
}

private func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ context: String = "") throws {
    if actual != expected {
        let prefix = context.isEmpty ? "" : "\(context): "
        throw TestFailure(message: "\(prefix)expected \(String(reflecting: expected)), got \(String(reflecting: actual))")
    }
}

@MainActor
private func runAllChecks() throws {
    let baseTemp = FileManager.default.temporaryDirectory
        .appendingPathComponent("hello-ios-host-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: baseTemp, withIntermediateDirectories: true)
    defer {
        FaberAppleApp.stopAllTimers()
        FaberAppleApp.resetLifecycle()
        FaberAppleEvents.removeAllUIInvalidationObservers()
        FaberSermo.reset()
        try? FileManager.default.removeItem(at: baseTemp)
    }

    var passed = 0
    var failed = 0

    func runCase(_ name: String, _ body: (URL, RecordingAppleHost, InvalidationCounter) throws -> Void) {
        let caseRoot = baseTemp.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let suiteName = "org.faberlang.hello-ios.test.\(UUID().uuidString)"
        let host = RecordingAppleHost(storageRoot: caseRoot, defaultsSuiteName: suiteName)
        let invalidations = InvalidationCounter()
        defer {
            FaberAppleApp.stopAllTimers()
            FaberAppleApp.resetLifecycle()
            FaberAppleEvents.removeAllUIInvalidationObservers()
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
            FaberSermo.reset()
        }
        do {
            try FileManager.default.createDirectory(at: caseRoot, withIntermediateDirectories: true)
            FaberSermo.reset()
            FaberAppleApp.resetLifecycle()
            FaberAppleEvents.removeAllUIInvalidationObservers()
            faberInstallRoutes()
            installHelloIOSHost(host)
            FaberAppleEvents.addUIInvalidationObserver { topic in
                invalidations.record(topic)
            }
            try body(caseRoot, host, invalidations)
            print("PASS [\(name)]")
            passed += 1
        } catch {
            fputs("FAIL [\(name)] \(error)\n", stderr)
            failed += 1
        }
    }

    // 1. Confirmed missing seeds note, explicit save writes app-owned file, reload is clean.
    runCase("seed-save-reload-and-background-purity") { root, host, invalidations in
        let expectedPath = root
            .appendingPathComponent(APP_STORAGE_DIR, isDirectory: true)
            .appendingPathComponent(NOTES_FILENAME).path

        var session = load_session(initial_phase: "inactive", interval_ms: 50)
        var snap = session_snapshot(session: session)
        try expectEqual(snap.load_state, Models.LOAD_SEEDED, "initial load_state")
        try expectEqual(snap.storage_path, expectedPath, "app-owned storage path")
        try expect(snap.dirty, "seeded store must be dirty")
        try expectEqual(snap.note_count, 1, "seeded note count")
        try expectEqual(snap.host_error, "", "no host error")
        try expectEqual(host.startedTimers.count, 0, "inactive launch must not start timer")
        try expectEqual(host.writePaths.count, 0, "load must not write immediately")
        try expectEqual(invalidations.count, 1, "load invalidation count")
        try expect(!FileManager.default.fileExists(atPath: expectedPath), "file must not exist before save")

        session = session_save(session: session)
        snap = session_snapshot(session: session)
        try expectEqual(snap.load_state, Models.LOAD_LOADED, "post-save load_state")
        try expect(!snap.dirty, "saved store must be clean")
        try expectEqual(snap.last_saved_revision, 1, "last_saved_revision")
        try expectEqual(snap.save_error, "", "no save error")
        try expectEqual(host.writePaths, [expectedPath], "save wrote app-owned path")
        try expect(FileManager.default.fileExists(atPath: expectedPath), "notes file must exist after save")
        try expectEqual(invalidations.count, 2, "save invalidation count")

        // Saving clean state must not write or invalidate.
        session = session_save(session: session)
        try expectEqual(host.writePaths.count, 1, "clean save must not write")
        try expectEqual(invalidations.count, 2, "clean save must not invalidate")

        // Reloading valid persisted file stays clean and never writes.
        let reloaded = load_session(initial_phase: "background", interval_ms: 50)
        let reloadSnap = session_snapshot(session: reloaded)
        try expectEqual(reloadSnap.load_state, Models.LOAD_LOADED, "reloaded load_state")
        try expect(!reloadSnap.dirty, "reloaded store must be clean")
        try expectEqual(reloadSnap.note_count, 1, "reloaded note count")
        try expectEqual(host.writePaths.count, 1, "clean reload/background must not write")
    }

    // 2. Edit, failed save (false + thrown fault), retry success, and no-op edit purity.
    runCase("edit-failed-save-and-retry-acknowledgement") { root, host, invalidations in
        let expectedPath = root
            .appendingPathComponent(APP_STORAGE_DIR, isDirectory: true)
            .appendingPathComponent(NOTES_FILENAME).path
        let fileURL = URL(fileURLWithPath: expectedPath)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("v1\n1\tTitle\tOriginal".utf8).write(to: fileURL)

        var session = load_session(initial_phase: "active", interval_ms: 50)
        var snap = session_snapshot(session: session)
        try expectEqual(snap.load_state, Models.LOAD_LOADED)
        try expect(!snap.dirty)
        let invAfterLoad = invalidations.count

        // No-op edit stays clean and produces no invalidation.
        session = session_edit_note(session: session, id: 1, title: "Title", body: "Original")
        snap = session_snapshot(session: session)
        try expect(!snap.dirty)
        try expectEqual(snap.revision, 0)
        try expectEqual(invalidations.count, invAfterLoad, "no-op edit must not invalidate")

        // Real edit with Unicode/tabs/newlines dirties store.
        let updatedTitle = "Trip ✈️ Café"
        let updatedBody = "Line 1\nLine 2\t«§»\\slash"
        session = session_edit_note(session: session, id: 1, title: updatedTitle, body: updatedBody)
        snap = session_snapshot(session: session)
        try expect(snap.dirty)
        try expectEqual(snap.revision, 1)
        try expectEqual(invalidations.count, invAfterLoad + 1, "edit invalidation")

        // Inject write returning false.
        host.writeResultOverride = false
        session = session_save(session: session)
        snap = session_snapshot(session: session)
        try expect(snap.dirty, "failed write must keep dirty state")
        try expectEqual(snap.last_saved_revision, 0, "failed write must not advance last_saved_revision")
        try expect(!snap.save_error.isEmpty, "failed write must expose save_error")
        try expect(!snap.host_error.isEmpty, "failed write must expose host_error")
        try expectEqual(invalidations.count, invAfterLoad + 2, "failed save invalidation")
        try expectEqual(try String(contentsOf: fileURL, encoding: .utf8), "v1\n1\tTitle\tOriginal", "disk content must remain old on failed write")

        // Inject write throwing a host fault.
        host.writeResultOverride = nil
        host.throwOnWrite = FaberSermoFault(kind: "io_error", message: "disk full")
        session = session_phase(session: session, phase: "background")
        snap = session_snapshot(session: session)
        try expect(snap.dirty, "thrown write must keep dirty state")
        try expect(snap.save_error.contains("disk full"), "thrown error message must surface in save_error")
        try expectEqual(host.stoppedTimers, ["heartbeat-1"], "background must stop active timer")

        // Restore real atomic write and retry.
        host.throwOnWrite = nil
        session = session_save(session: session)
        snap = session_snapshot(session: session)
        try expect(!snap.dirty, "retry save must clear dirty")
        try expectEqual(snap.last_saved_revision, 1, "retry save must advance last_saved_revision")
        try expectEqual(snap.save_error, "", "retry save must clear save_error")
        try expectEqual(snap.host_error, "", "retry save must clear host_error")

        // Verify persisted bytes round-trip losslessly.
        let reloaded = load_session(initial_phase: "inactive", interval_ms: 50)
        let rSnap = session_snapshot(session: reloaded)
        try expectEqual(rSnap.note_count, 1)
        try expectEqual(rSnap.notes[0].title, updatedTitle)
        try expectEqual(rSnap.notes[0].body, updatedBody)
    }

    // 3. Valid empty file loads cleanly with zero notes and never seeds or writes.
    runCase("valid-empty-file-never-seeds-or-writes") { root, host, _ in
        let fileURL = root
            .appendingPathComponent(APP_STORAGE_DIR, isDirectory: true)
            .appendingPathComponent(NOTES_FILENAME)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: fileURL)

        var session = load_session(initial_phase: "active", interval_ms: 50)
        let snap = session_snapshot(session: session)
        try expectEqual(snap.load_state, Models.LOAD_LOADED)
        try expectEqual(snap.note_count, 0)
        try expect(!snap.dirty)
        try expect(!snap.is_protected)

        session = session_save(session: session)
        session = session_phase(session: session, phase: "background")
        try expectEqual(host.writePaths.count, 0, "empty valid file must never trigger writes")
        try expectEqual(try Data(contentsOf: fileURL), Data(), "empty file stays empty")
    }

    // 4. Byte preservation on invalid UTF-8, malformed rows, literal "missing", empty base dir, and read errors.
    runCase("byte-preservation-on-rejected-loads-and-base-dir-errors") { root, host, _ in
        let fileURL = root
            .appendingPathComponent(APP_STORAGE_DIR, isDirectory: true)
            .appendingPathComponent(NOTES_FILENAME)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let payloads: [(label: String, bytes: Data)] = [
            ("invalid-utf8", Data([0xff, 0xfe, 0x00, 0x80, 0xc3, 0x28])),
            ("malformed-row", Data("v1\n1\tGood\tBody\n2\tBad\\q\tRow".utf8)),
            ("literal-missing", Data("missing".utf8)),
        ]

        for entry in payloads {
            host.resetCounts()
            try entry.bytes.write(to: fileURL)

            var session = load_session(initial_phase: "active", interval_ms: 50)
            let snap = session_snapshot(session: session)
            try expect(snap.is_protected, "\(entry.label): must be protected")
            try expect(!snap.can_edit, "\(entry.label): must not be editable")
            try expectEqual(snap.load_state, Models.LOAD_ERROR, "\(entry.label): load_state")
            try expect(!snap.load_error.isEmpty, "\(entry.label): load_error must be non-empty")
            try expect(!snap.dirty, "\(entry.label): must not be dirty")

            // Attempt every mutating/saving operation.
            session = session_add_note(session: session, title: "X", body: "Y")
            session = session_edit_note(session: session, id: 1, title: "X", body: "Y")
            session = session_delete_note(session: session, id: 1)
            session = session_save(session: session)
            session = session_phase(session: session, phase: "background")

            try expectEqual(host.writePaths.count, 0, "\(entry.label): zero writes allowed")
            try expectEqual(try Data(contentsOf: fileURL), entry.bytes, "\(entry.label): exact bytes must be preserved")
        }

        // Empty base dir becomes explicit error without reading or writing.
        host.resetCounts()
        host.baseDirOverride = "   "
        var emptyBaseSession = load_session(initial_phase: "inactive", interval_ms: 50)
        var emptyBaseSnap = session_snapshot(session: emptyBaseSession)
        try expect(emptyBaseSnap.is_protected, "empty base dir must enter protected state")
        try expect(emptyBaseSnap.load_error.contains("empty app support directory"), "empty base dir error message")
        try expect(!emptyBaseSnap.host_error.isEmpty, "empty base dir host_error")
        try expectEqual(host.readPaths.count, 0, "empty base dir must not read")
        emptyBaseSession = session_save(session: emptyBaseSession)
        emptyBaseSnap = session_snapshot(session: emptyBaseSession)
        try expectEqual(host.writePaths.count, 0, "empty base dir must not write")

        // Throwing base dir becomes explicit error.
        host.baseDirOverride = nil
        host.throwOnBaseDir = FaberSermoFault(kind: "unavailable", message: "sandbox denied")
        let throwBaseSession = load_session(initial_phase: "inactive", interval_ms: 50)
        let throwBaseSnap = session_snapshot(session: throwBaseSession)
        try expect(throwBaseSnap.is_protected, "throwing base dir must enter protected state")
        try expect(throwBaseSnap.load_error.contains("sandbox denied"), "throwing base dir error message")
        try expect(throwBaseSnap.host_error.contains("sandbox denied"), "throwing base dir host_error")

        // Throwing read_text_checked preserves existing bytes.
        host.throwOnBaseDir = nil
        let goodBytes = Data("v1\n1\tKeep\tMe".utf8)
        try goodBytes.write(to: fileURL)
        host.throwOnRead = FaberSermoFault(kind: "io_error", message: "EACCES")
        host.resetCounts()
        var deniedSession = load_session(initial_phase: "active", interval_ms: 50)
        let deniedSnap = session_snapshot(session: deniedSession)
        try expect(deniedSnap.is_protected, "thrown read must enter protected state")
        try expect(deniedSnap.load_error.contains("EACCES"), "thrown read error message")
        deniedSession = session_phase(session: deniedSession, phase: "background")
        try expectEqual(host.writePaths.count, 0, "thrown read must block writes")
        try expectEqual(try Data(contentsOf: fileURL), goodBytes, "thrown read must preserve exact bytes")
    }

    // 5. Actual callback path via FaberAppleEvents.dispatch, timer start/stop counts, stale tick rejection, and invalidation counts.
    runCase("timer-callback-path-starts-stops-stale-ticks-and-invalidations") { root, host, invalidations in
        let fileURL = root
            .appendingPathComponent(APP_STORAGE_DIR, isDirectory: true)
            .appendingPathComponent(NOTES_FILENAME)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("v1\n1\tClean\tNote".utf8).write(to: fileURL)

        var session = load_session(initial_phase: "active", interval_ms: 25)
        var snap = session_snapshot(session: session)
        try expectEqual(host.startedTimers.count, 1, "initial active start count")
        try expectEqual(host.startedTimers[0].name, "heartbeat-1")
        try expectEqual(host.startedTimers[0].route, TICK_ROUTE)
        try expectEqual(host.stoppedTimers.count, 0, "no stop on initial start")
        try expectEqual(snap.tick_count, 0, "no premature tick")
        try expectEqual(invalidations.count, 1, "load invalidation")

        // Duplicate active is a no-op (no extra start, stop, or invalidation).
        session = session_phase(session: session, phase: "active")
        try expectEqual(host.startedTimers.count, 1, "duplicate active must not restart timer")
        try expectEqual(host.stoppedTimers.count, 0, "duplicate active must not stop timer")
        try expectEqual(invalidations.count, 1, "duplicate active must not invalidate")

        // Fire matching tick through the real FaberAppleEvents.dispatch -> FaberSermo.answer callback path.
        FaberAppleEvents.dispatch(route: host.startedTimers[0].route, payload: "heartbeat-1")
        snap = session_snapshot(session: session)
        try expectEqual(snap.tick_count, 1, "matching tick accepted")
        try expect(!snap.dirty, "tick must never dirty note store")
        try expectEqual(invalidations.count, 2, "accepted tick invalidates UI once")

        // Wrong timer name is ignored with zero invalidations.
        FaberAppleEvents.dispatch(route: TICK_ROUTE, payload: "wrong-timer")
        snap = session_snapshot(session: session)
        try expectEqual(snap.tick_count, 1, "wrong tick rejected")
        try expectEqual(invalidations.count, 2, "wrong tick must not invalidate")

        // Transition to inactive stops the exact timer name and invalidates once.
        session = session_phase(session: session, phase: "inactive")
        snap = session_snapshot(session: session)
        try expectEqual(host.stoppedTimers, ["heartbeat-1"], "must stop exact heartbeat-1 timer")
        try expect(!snap.timer_running)
        try expectEqual(invalidations.count, 3, "phase change invalidation")

        // Late callback from heartbeat-1 while inactive is rejected with zero invalidations.
        FaberAppleEvents.dispatch(route: TICK_ROUTE, payload: "heartbeat-1")
        snap = session_snapshot(session: session)
        try expectEqual(snap.tick_count, 1, "paused tick rejected")
        try expectEqual(invalidations.count, 3, "paused tick must not invalidate")

        // Resume to active starts heartbeat-2.
        session = session_phase(session: session, phase: "active")
        snap = session_snapshot(session: session)
        try expectEqual(host.startedTimers.map(\.name), ["heartbeat-1", "heartbeat-2"], "generation increments on resume")
        try expectEqual(invalidations.count, 4, "resume invalidation")

        // Stale heartbeat-1 arriving while heartbeat-2 is active is rejected with zero invalidations.
        FaberAppleEvents.dispatch(route: TICK_ROUTE, payload: "heartbeat-1")
        snap = session_snapshot(session: session)
        try expectEqual(snap.tick_count, 1, "stale gen-1 tick rejected during gen-2")
        try expectEqual(invalidations.count, 4, "stale tick must not invalidate")

        // Current heartbeat-2 is accepted and increments tick_count.
        FaberAppleEvents.dispatch(route: TICK_ROUTE, payload: "heartbeat-2")
        snap = session_snapshot(session: session)
        try expectEqual(snap.tick_count, 2, "gen-2 tick accepted")
        try expectEqual(invalidations.count, 5, "gen-2 tick invalidation")

        // Background stops exact heartbeat-2 timer.
        session = session_phase(session: session, phase: "background")
        try expectEqual(host.stoppedTimers, ["heartbeat-1", "heartbeat-2"], "background must stop heartbeat-2")
        try expectEqual(invalidations.count, 6, "background invalidation")

        // Late heartbeat-2 in background is rejected.
        FaberAppleEvents.dispatch(route: TICK_ROUTE, payload: "heartbeat-2")
        snap = session_snapshot(session: session)
        try expectEqual(snap.tick_count, 2, "background tick rejected")
        try expectEqual(invalidations.count, 6, "background tick must not invalidate")

        // Host error on start_timer clears timer_running and exposes explicit host_error.
        host.throwOnStartTimer = FaberSermoFault(kind: "unavailable", message: "timer host down")
        session = session_phase(session: session, phase: "active")
        snap = session_snapshot(session: session)
        try expect(!snap.timer_running, "failed start_timer must not claim timer is running")
        try expect(snap.host_error.contains("timer host down"), "failed start_timer must expose host_error")
    }

    // 6. Real DispatchSourceTimer end-to-end callback execution on RunLoop.main.
    runCase("real-dispatch-source-timer-fires-registered-answer-route") { root, host, invalidations in
        let fileURL = root
            .appendingPathComponent(APP_STORAGE_DIR, isDirectory: true)
            .appendingPathComponent(NOTES_FILENAME)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("v1\n1\tClean\tNote".utf8).write(to: fileURL)

        host.forwardTimersToSuper = true
        var session = load_session(initial_phase: "active", interval_ms: 20)

        let deadline = Date().addingTimeInterval(2.0)
        while session_snapshot(session: session).tick_count < 2 && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        let activeSnap = session_snapshot(session: session)
        try expect(activeSnap.tick_count >= 2, "expected real DispatchSourceTimer to deliver >= 2 ticks, got \(activeSnap.tick_count)")
        try expect(!activeSnap.dirty, "real timer ticks must never dirty note store")
        try expect(invalidations.topics.contains("tick"), "expected UI invalidation topic 'tick'")

        session = session_phase(session: session, phase: "background")
        let stoppedTicks = session_snapshot(session: session).tick_count
        try expectEqual(host.stoppedTimers, ["heartbeat-1"], "must stop exact live timer name")

        let quietUntil = Date().addingTimeInterval(0.12)
        while Date() < quietUntil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        try expectEqual(session_snapshot(session: session).tick_count, stoppedTicks, "ticks must stop after backgrounding")
    }

    // 7. Store bootstrap-once, view recreation, two independent observers, and single-token removal.
    runCase("store-bootstrap-once-view-recreation-and-two-observers") { root, host, _ in
        let expectedPath = root
            .appendingPathComponent(APP_STORAGE_DIR, isDirectory: true)
            .appendingPathComponent(NOTES_FILENAME).path
        let fileURL = URL(fileURLWithPath: expectedPath)

        // Reset only the harness's global state before exercising the non-resetting store bootstrap.
        FaberSermo.reset()
        FaberAppleApp.resetLifecycle()
        FaberAppleEvents.removeAllUIInvalidationObservers()

        var installCalls = 0
        let bootstrap = HelloIOSProcessBootstrap {
            installCalls += 1
            faberInstallRoutes()
            installHelloIOSHost(host)
        }

        let store = HelloIOSStore(bootstrap: bootstrap, heartbeatIntervalMs: 50)

        // Simulate repeated init / view recreations touching the shared store.
        store.prepare()
        store.prepare()
        store.prepare()
        try expectEqual(bootstrap.installCount, 1, "bootstrap must install once across repeated prepare()")
        try expectEqual(installCalls, 1, "Sermo routes/host must install strictly once")
        try expect(store.isObserving, "store must hold an active observer token")
        let storeToken = store.activeObserverToken
        try expect(storeToken != nil, "store observer token must be non-nil")

        // Real initial scenePhase delivery starts session once and starts heartbeat-1.
        store.handleScenePhase("active")
        try expectEqual(bootstrap.installCount, 1, "initial phase must not reinstall Sermo")
        try expectEqual(installCalls, 1, "initial phase must not reinstall Sermo")
        try expectEqual(store.sessionStartCount, 1, "initial phase must start session once")
        try expectEqual(store.phaseDeliveryCount, 1)
        try expectEqual(store.loadState, Models.LOAD_SEEDED)
        try expect(store.dirty, "seeded store must be dirty")
        try expectEqual(store.noteCount, 1)
        try expectEqual(store.tickCount, 0)
        try expectEqual(host.startedTimers.map(\.name), ["heartbeat-1"])
        try expect(store.isLifecycleSubscribed, "store must hold active shared lifecycle subscription")
        try expectEqual(store.activeObserverToken, storeToken, "token must remain stable across initial phase")

        // Simulate view recreation and duplicate active phase delivery.
        store.prepare()
        store.handleScenePhase("active")
        try expectEqual(bootstrap.installCount, 1, "view recreation must not reinstall Sermo")
        try expectEqual(installCalls, 1, "view recreation must not reinstall Sermo")
        try expectEqual(store.sessionStartCount, 1, "duplicate active must not duplicate session start")
        try expectEqual(host.startedTimers.map(\.name), ["heartbeat-1"], "duplicate active must not duplicate timer start")
        try expectEqual(store.activeObserverToken, storeToken, "duplicate prepare must not leak or replace token")

        // Attach a second independent observer token.
        let secondObserver = InvalidationCounter()
        let secondToken = FaberAppleEvents.addUIInvalidationObserver { topic in
            secondObserver.record(topic)
        }
        try expect(secondToken != storeToken, "each observer must receive a distinct UUID token")

        // Both observers receive tick invalidations without reinstalling Sermo.
        bootstrap.installIfNeeded()
        try expectEqual(installCalls, 1, "second observer must not trigger Sermo reinstall")
        let storeInvBeforeTick1 = store.invalidationCount
        FaberAppleEvents.dispatch(route: TICK_ROUTE, payload: "heartbeat-1")
        try expectEqual(store.tickCount, 1, "first tick updates live count")
        try expectEqual(store.invalidationCount, storeInvBeforeTick1 + 1, "store observer received tick")
        try expectEqual(secondObserver.topics, ["tick"], "second observer received tick")

        // Remove only the store's token; the second observer must keep receiving notifications.
        store.teardown()
        try expect(!store.isObserving, "teardown must detach store observer")
        try expect(!store.isLifecycleSubscribed, "teardown must unsubscribe shared lifecycle route")
        try expect(store.activeObserverToken == nil, "teardown must clear store token")
        store.teardown() // idempotent

        let storeInvAfterTeardown = store.invalidationCount
        FaberAppleEvents.dispatch(route: TICK_ROUTE, payload: "heartbeat-1")
        try expectEqual(store.invalidationCount, storeInvAfterTeardown, "torn-down store must stop receiving invalidations")
        try expectEqual(secondObserver.topics, ["tick", "tick"], "second observer must remain undisturbed after removing store token")

        // Re-attach the store observer, then remove the second token; the store must keep receiving notifications.
        store.startObserving()
        try expect(store.isObserving)
        try expect(store.activeObserverToken != secondToken)
        FaberAppleEvents.removeUIInvalidationObserver(secondToken)

        let storeInvBeforeTick3 = store.invalidationCount
        FaberAppleEvents.dispatch(route: TICK_ROUTE, payload: "heartbeat-1")
        try expectEqual(store.invalidationCount, storeInvBeforeTick3 + 1, "store observer must remain undisturbed after removing second token")
        try expectEqual(store.tickCount, 3, "store tick count reflects all accepted ticks")
        try expectEqual(secondObserver.count, 2, "removed second observer must stop receiving invalidations")

        // Verify edit, durable save acknowledgement, background flush, and resume through store.
        store.editNote(id: 1, title: "Edited", body: "Saved explicitly")
        try expect(store.dirty)
        try expectEqual(store.revision, 2)
        store.save()
        try expect(!store.dirty)
        try expectEqual(store.loadState, Models.LOAD_LOADED)
        try expectEqual(store.lastSavedRevision, 2)
        try expectEqual(store.saveError, "")
        try expect(FileManager.default.fileExists(atPath: expectedPath))

        store.editNote(id: 1, title: "Edited", body: "Flushed on background")
        try expect(store.dirty)
        try expectEqual(store.revision, 3)
        store.handleScenePhase("background")
        try expectEqual(host.stoppedTimers, ["heartbeat-1"])
        try expect(!store.timerRunning)
        try expect(!store.dirty, "background transition must flush dirty edits via Faber core")
        try expectEqual(store.lastSavedRevision, 3)
        let flushedContent = try String(contentsOf: fileURL, encoding: .utf8)
        try expect(flushedContent.contains("Flushed on background"), "persisted file must contain flushed edit")

        store.handleScenePhase("active")
        try expectEqual(host.startedTimers.map(\.name), ["heartbeat-1", "heartbeat-2"])
        try expect(store.timerRunning)
        try expectEqual(store.tickCount, 3, "resume must preserve tick count")

        // Verify a second temporary store sharing the same bootstrap releases without reinstalling or leaking.
        weak var weakTempStore: HelloIOSStore?
        do {
            let tempStore = HelloIOSStore(bootstrap: bootstrap, heartbeatIntervalMs: 50)
            weakTempStore = tempStore
            tempStore.startObserving()
            try expect(tempStore.activeObserverToken != nil)
            try expectEqual(bootstrap.installCount, 1, "second store sharing bootstrap must not reinstall Sermo")
        }
        try expect(weakTempStore == nil, "released temporary store must not leak")

        let thirdObserver = InvalidationCounter()
        let thirdToken = FaberAppleEvents.addUIInvalidationObserver { topic in
            thirdObserver.record(topic)
        }
        FaberAppleEvents.notifyUI(topic: "post-release")
        try expectEqual(thirdObserver.topics, ["post-release"])
        FaberAppleEvents.removeUIInvalidationObserver(thirdToken)

        store.teardown()
    }

    // 8. Store surfaces protected-load error, blocks edits/writes, and preserves exact bytes.
    runCase("store-protected-load-error-blocks-edits-and-preserves-bytes") { root, host, _ in
        let fileURL = root
            .appendingPathComponent(APP_STORAGE_DIR, isDirectory: true)
            .appendingPathComponent(NOTES_FILENAME)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let corruptBytes = Data([0xff, 0xfe, 0x00, 0x80, 0xc3, 0x28])
        try corruptBytes.write(to: fileURL)

        var installCalls = 0
        let bootstrap = HelloIOSProcessBootstrap {
            installCalls += 1
            faberInstallRoutes()
            installHelloIOSHost(host)
        }

        let store = HelloIOSStore(bootstrap: bootstrap, heartbeatIntervalMs: 50)
        store.handleScenePhase("inactive")

        try expectEqual(installCalls, 1)
        try expect(store.isProtected, "corrupt file must enter protected state")
        try expect(!store.canEdit, "protected state must disable editing")
        try expectEqual(store.loadState, Models.LOAD_ERROR)
        try expect(!store.loadError.isEmpty, "protected state must expose loadError")
        try expect(!store.dirty)
        try expectEqual(store.saveStatusSummary, "Protected · read-only")

        store.addNote(title: "Blocked", body: "Should not persist")
        store.editNote(id: 1, title: "Blocked", body: "Should not persist")
        store.deleteNote(id: 1)
        store.save()
        store.handleScenePhase("background")

        try expectEqual(host.writePaths.count, 0, "protected store must emit zero writes")
        try expectEqual(try Data(contentsOf: fileURL), corruptBytes, "exact corrupt bytes must remain preserved")

        store.teardown()
    }

    // 9. Shared lifecycle subscription: initial inactive/background (pre-reported & normal),
    //    duplicates, stale ticks, pause/resume, replacement, removal, and start_timer fault.
    runCase("store-shared-lifecycle-initial-phases-duplicates-replace-and-fault") { root, host, _ in
        let fileURL = root
            .appendingPathComponent(APP_STORAGE_DIR, isDirectory: true)
            .appendingPathComponent(NOTES_FILENAME)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let bootstrap = HelloIOSProcessBootstrap {
            faberInstallRoutes()
            installHelloIOSHost(host)
        }

        // Case A: initial inactive via shared lifecycle contract does not start timer.
        try Data("v1\n1\tTitle\tBody".utf8).write(to: fileURL)
        let inactiveStore = HelloIOSStore(bootstrap: bootstrap, heartbeatIntervalMs: 50)
        inactiveStore.handleScenePhase("inactive")
        try expectEqual(inactiveStore.phase, Models.PHASE_INACTIVE)
        try expect(!inactiveStore.timerRunning)
        try expectEqual(host.startedTimers.count, 0, "initial inactive must not start timer")
        try expectEqual(host.writePaths.count, 0, "initial inactive clean store must not write")
        let invAfterInactive = inactiveStore.invalidationCount

        // Duplicate inactive is deduplicated with zero timer actions or invalidations.
        inactiveStore.handleScenePhase("inactive")
        try expectEqual(host.startedTimers.count, 0)
        try expectEqual(inactiveStore.invalidationCount, invAfterInactive, "duplicate inactive must not invalidate")

        // Stale tick while inactive is rejected.
        FaberAppleEvents.dispatch(route: TICK_ROUTE, payload: "heartbeat-1")
        try expectEqual(inactiveStore.tickCount, 0)
        try expectEqual(inactiveStore.invalidationCount, invAfterInactive)

        // Pause -> active -> stale tick check -> background -> active.
        inactiveStore.handleScenePhase("active")
        try expectEqual(host.startedTimers.map(\.name), ["heartbeat-1"])
        try expect(inactiveStore.timerRunning)
        FaberAppleEvents.dispatch(route: TICK_ROUTE, payload: "heartbeat-1")
        try expectEqual(inactiveStore.tickCount, 1)
        inactiveStore.handleScenePhase("background")
        try expectEqual(host.stoppedTimers, ["heartbeat-1"])
        try expect(!inactiveStore.timerRunning)
        FaberAppleEvents.dispatch(route: TICK_ROUTE, payload: "heartbeat-1")
        try expectEqual(inactiveStore.tickCount, 1, "tick while backgrounded must be rejected")

        // Inject start_timer fault on resume and verify host_error surfaces through answer 'app:lifecycle'.
        host.throwOnStartTimer = FaberSermoFault(kind: "unavailable", message: "timer backend down")
        inactiveStore.handleScenePhase("active")
        try expect(!inactiveStore.timerRunning, "failed start_timer must leave timer stopped")
        try expect(inactiveStore.hostError.contains("timer backend down"), "start_timer fault must surface in hostError")
        host.throwOnStartTimer = nil

        // Replace shared lifecycle subscription and verify old store stops receiving future transitions.
        var replacedEvents: [String] = []
        FaberSermo.registerRoute("@test/hello-ios:replacement_lc") { opener in
            replacedEvents.append((opener as? String) ?? "")
            return nil
        }
        try expect(FaberAppleApp.subscribeLifecycle(name: LIFECYCLE_SUBSCRIPTION_NAME, callbackRoute: "@test/hello-ios:replacement_lc"))
        try expectEqual(replacedEvents, ["active"], "replacement receives current aggregate phase immediately")
        let invBeforeReplacedBg = inactiveStore.invalidationCount
        inactiveStore.handleScenePhase("background")
        try expectEqual(replacedEvents, ["active", "background"])
        try expectEqual(inactiveStore.invalidationCount, invBeforeReplacedBg, "replaced subscription must not notify old route")
        inactiveStore.teardown()

        // Case B: shell pre-reports background before store opens a seeded session.
        host.resetCounts()
        FaberAppleApp.resetLifecycle()
        try? FileManager.default.removeItem(at: fileURL)
        try expect(FaberAppleApp.reportLifecyclePhase("background"))
        let bgStore = HelloIOSStore(bootstrap: bootstrap, heartbeatIntervalMs: 50)
        bgStore.handleScenePhase("background")
        try expectEqual(bgStore.phase, Models.PHASE_BACKGROUND)
        try expect(!bgStore.timerRunning)
        try expectEqual(host.startedTimers.count, 0, "initial background must not start timer")
        try expectEqual(host.writePaths, [fileURL.path], "initial background of seeded store must flush once")
        try expect(!bgStore.dirty, "flushed seeded store must be clean")
        try expectEqual(bgStore.loadState, Models.LOAD_LOADED)
        bgStore.teardown()
        try expect(!bgStore.isLifecycleSubscribed)
        try expectEqual(FaberAppleApp.unsubscribeLifecycle(name: LIFECYCLE_SUBSCRIPTION_NAME), false)
    }

    if failed > 0 {
        fputs("hello-ios host test failed: \(failed) failure(s), \(passed) pass(es).\n", stderr)
        exit(1)
    }
    print("hello-ios host test passed: \(passed) check(s).")
}

@main
struct HelloIOSHostTestCLI {
    static func main() {
        MainActor.assumeIsolated {
            do {
                try runAllChecks()
            } catch {
                fputs("ERROR: \(error)\n", stderr)
                exit(1)
            }
        }
    }
}
