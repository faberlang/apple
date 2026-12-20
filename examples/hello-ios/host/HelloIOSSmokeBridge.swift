#if DEBUG && targetEnvironment(simulator)
import Foundation
import FaberApple
import FaberRuntime

/// Thread-safe recorder for `apple:app/start_timer` and `apple:app/stop_timer` calls
/// during unattended Simulator smoke verification.
final class HelloIOSSmokeTimerTracker: @unchecked Sendable {
    struct Summary: Codable, Sendable, Equatable {
        let startCount: Int
        let stopCount: Int
        let activeTimers: [String]
        let maxConcurrentTimers: Int
        let startedNames: [String]
        let stoppedNames: [String]
    }

    private let lock = NSLock()
    private var startCount = 0
    private var stopCount = 0
    private var activeTimers: Set<String> = []
    private var maxConcurrentTimers = 0
    private var startedNames: [String] = []
    private var stoppedNames: [String] = []

    func recordStart(name: String) {
        lock.lock()
        startCount += 1
        activeTimers.insert(name)
        if activeTimers.count > maxConcurrentTimers {
            maxConcurrentTimers = activeTimers.count
        }
        startedNames.append(name)
        lock.unlock()
    }

    func recordStop(name: String) {
        lock.lock()
        stopCount += 1
        activeTimers.remove(name)
        stoppedNames.append(name)
        lock.unlock()
    }

    func summary() -> Summary {
        lock.lock()
        defer { lock.unlock() }
        return Summary(
            startCount: startCount,
            stopCount: stopCount,
            activeTimers: activeTimers.sorted(),
            maxConcurrentTimers: maxConcurrentTimers,
            startedNames: startedNames,
            stoppedNames: stoppedNames
        )
    }
}

/// Subclass of `FaberAppleHost` used strictly in Debug Simulator smoke runs to observe
/// real timer start/stop ownership and optionally inject negative-control faults.
final class HelloIOSSmokeHost: FaberAppleHost, @unchecked Sendable {
    private let tracker: HelloIOSSmokeTimerTracker
    private let fault: String

    init(
        logSubsystem: String,
        tracker: HelloIOSSmokeTimerTracker,
        fault: String
    ) {
        self.tracker = tracker
        self.fault = fault
        super.init(logSubsystem: logSubsystem)
    }

    override func apple_app_start_timer(_ args: [String]) throws {
        guard args.count >= 4, Int(args[1]) != nil else {
            try super.apple_app_start_timer(args)
            return
        }
        let name = args[0]
        tracker.recordStart(name: name)
        if fault == "frozen-tick" {
            // Negative control: report timer started without scheduling it so the
            // live app heartbeat genuinely freezes.
            return
        }
        try super.apple_app_start_timer(args)
    }

    override func apple_app_stop_timer(_ name: String) throws {
        tracker.recordStop(name: name)
        if fault == "frozen-tick" {
            return
        }
        try super.apple_app_stop_timer(name)
    }
}

/// Opt-in, Debug+Simulator-only telemetry and command bridge for unattended smoke tests.
///
/// Completely inert unless `HELLO_IOS_SMOKE_SUBDIR` and `HELLO_IOS_SMOKE_RUN_ID` are set
/// in the launched process environment. Reads actual state projected by `HelloIOSStore`
/// from generated Faber `session_snapshot` and executes user intents via the exact same
/// `HelloIOSStore` methods bound to the SwiftUI controls.
@MainActor
final class HelloIOSSmokeBridge {
    static let shared = HelloIOSSmokeBridge()

    private struct Config: Sendable {
        let directory: URL
        let stateURL: URL
        let eventsURL: URL
        let commandURL: URL
        let launchNonce: String
        let fault: String
    }

    private struct NoteRecord: Codable, Sendable {
        let id: Int
        let title: String
        let body: String
    }

    private struct SnapshotPayload: Codable, Sendable {
        let schemaVersion: Int
        let pid: Int32
        let launchNonce: String
        let sequence: Int
        let timestampMs: Int64
        let fault: String
        let lastCommandId: String
        let lastCommandError: String
        let invalidationCount: Int
        let lastInvalidationTopic: String
        let sessionStartCount: Int
        let phaseDeliveryCount: Int
        let isLoaded: Bool
        let loadState: String
        let notes: [NoteRecord]
        let noteCount: Int
        let dirty: Bool
        let revision: Int
        let lastSavedRevision: Int
        let loadError: String
        let saveError: String
        let hostError: String
        let isProtected: Bool
        let canEdit: Bool
        let phase: String
        let timerRunning: Bool
        let timerGeneration: Int
        let activeTimerName: String
        let tickCount: Int
        let storagePath: String
        let timerStatusSummary: String
        let saveStatusSummary: String
        let timerEvents: HelloIOSSmokeTimerTracker.Summary
    }

    private struct CommandPayload: Codable, Sendable {
        let id: String
        let launchNonce: String
        let action: String
        let noteId: Int?
        let title: String?
        let body: String?
    }

    private let config: Config?
    private let timerTracker = HelloIOSSmokeTimerTracker()
    private let ioQueue = DispatchQueue(label: "org.faberlang.hello-ios.smoke.io")
    private var pollTimer: DispatchSourceTimer?
    private weak var attachedStore: HelloIOSStore?
    private var sequence = 0
    private var lastCommandId = ""
    private var lastCommandError = ""
    private var corruptFaultInjected = false

    private init() {
        let env = ProcessInfo.processInfo.environment
        guard let rawSubdir = env["HELLO_IOS_SMOKE_SUBDIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawSubdir.isEmpty,
              let rawNonce = env["HELLO_IOS_SMOKE_RUN_ID"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawNonce.isEmpty,
              Self.isSafeComponent(rawSubdir),
              Self.isSafeComponent(rawNonce)
        else {
            self.config = nil
            return
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(rawSubdir, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            self.config = nil
            return
        }

        let rawFault = env["HELLO_IOS_SMOKE_FAULT"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.config = Config(
            directory: dir,
            stateURL: dir.appendingPathComponent("state.json"),
            eventsURL: dir.appendingPathComponent("events-\(rawNonce).jsonl"),
            commandURL: dir.appendingPathComponent("cmd.json"),
            launchNonce: rawNonce,
            fault: rawFault
        )
    }

    var isEnabled: Bool { config != nil }

    func makeHost() -> FaberAppleHost {
        guard let config else {
            return FaberAppleHost(logSubsystem: APP_STORAGE_DIR)
        }
        return HelloIOSSmokeHost(
            logSubsystem: APP_STORAGE_DIR,
            tracker: timerTracker,
            fault: config.fault
        )
    }

    func attach(to store: HelloIOSStore) {
        guard let config else { return }
        attachedStore = store
        guard pollTimer == nil else { return }

        pollTimer = Self.startCommandPoller(queue: ioQueue, config: config, bridge: self)
    }

    private nonisolated static func startCommandPoller(
        queue: DispatchQueue,
        config: Config,
        bridge: HelloIOSSmokeBridge
    ) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(50), repeating: .milliseconds(75))
        timer.setEventHandler { [weak bridge] in
            guard let raw = try? Data(contentsOf: config.commandURL),
                  let cmd = try? JSONDecoder().decode(CommandPayload.self, from: raw),
                  cmd.launchNonce == config.launchNonce,
                  !cmd.id.isEmpty
            else {
                return
            }
            Task { @MainActor [weak bridge] in
                bridge?.handleCommand(cmd)
            }
        }
        timer.resume()
        return timer
    }

    func recordSnapshot(from store: HelloIOSStore) {
        guard let config else { return }

        // Negative control: simulate a regression that overwrites a protected corrupt
        // file during backgrounding so exact-byte verification fails.
        if config.fault == "corrupt-overwrite",
           !corruptFaultInjected,
           store.phase == Models.PHASE_BACKGROUND,
           store.isProtected,
           !store.storagePath.isEmpty
        {
            corruptFaultInjected = true
            let url = URL(fileURLWithPath: store.storagePath)
            try? Data("overwritten-by-fault".utf8).write(to: url, options: .atomic)
        }

        sequence += 1
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        let noteRecords = store.notes.map { NoteRecord(id: $0.id, title: $0.title, body: $0.body) }
        let payload = SnapshotPayload(
            schemaVersion: 1,
            pid: ProcessInfo.processInfo.processIdentifier,
            launchNonce: config.launchNonce,
            sequence: sequence,
            timestampMs: nowMs,
            fault: config.fault,
            lastCommandId: lastCommandId,
            lastCommandError: lastCommandError,
            invalidationCount: store.invalidationCount,
            lastInvalidationTopic: store.lastInvalidationTopic,
            sessionStartCount: store.sessionStartCount,
            phaseDeliveryCount: store.phaseDeliveryCount,
            isLoaded: store.isLoaded,
            loadState: store.loadState,
            notes: noteRecords,
            noteCount: store.noteCount,
            dirty: store.dirty,
            revision: store.revision,
            lastSavedRevision: store.lastSavedRevision,
            loadError: store.loadError,
            saveError: store.saveError,
            hostError: store.hostError,
            isProtected: store.isProtected,
            canEdit: store.canEdit,
            phase: store.phase,
            timerRunning: store.timerRunning,
            timerGeneration: store.timerGeneration,
            activeTimerName: store.activeTimerName,
            tickCount: store.tickCount,
            storagePath: store.storagePath,
            timerStatusSummary: store.timerStatusSummary,
            saveStatusSummary: store.saveStatusSummary,
            timerEvents: timerTracker.summary()
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload) else { return }

        Self.writeSnapshot(data: data, queue: ioQueue, stateURL: config.stateURL, eventsURL: config.eventsURL)
    }

    private nonisolated static func writeSnapshot(
        data: Data,
        queue: DispatchQueue,
        stateURL: URL,
        eventsURL: URL
    ) {
        queue.async {
            try? data.write(to: stateURL, options: .atomic)
            var line = data
            line.append(0x0A)
            if let handle = try? FileHandle(forWritingTo: eventsURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: line)
            } else {
                try? line.write(to: eventsURL, options: .atomic)
            }
        }
    }

    private func handleCommand(_ cmd: CommandPayload) {
        guard cmd.id != lastCommandId else { return }
        guard let store = attachedStore else { return }

        lastCommandId = cmd.id
        lastCommandError = ""

        if !store.isLoaded && cmd.action != "ping" {
            lastCommandError = "store not loaded"
            recordSnapshot(from: store)
            return
        }

        switch cmd.action {
        case "ping":
            break
        case "add_note":
            store.addNote(title: cmd.title ?? "", body: cmd.body ?? "")
        case "edit_note":
            guard let id = cmd.noteId else {
                lastCommandError = "missing noteId for edit_note"
                break
            }
            store.editNote(id: id, title: cmd.title ?? "", body: cmd.body ?? "")
        case "delete_note":
            guard let id = cmd.noteId else {
                lastCommandError = "missing noteId for delete_note"
                break
            }
            store.deleteNote(id: id)
        case "save":
            store.save()
        case "reload":
            store.reload()
        default:
            lastCommandError = "unknown smoke action: \(cmd.action)"
        }

        // Always emit a snapshot after handling a command so the runner observes
        // `lastCommandId` even for no-op or rejected operations.
        recordSnapshot(from: store)
    }

    private nonisolated static func isSafeComponent(_ value: String) -> Bool {
        guard !value.isEmpty, value != ".", value != ".." else { return false }
        return value.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) // 0-9
                || (byte >= 0x41 && byte <= 0x5A) // A-Z
                || (byte >= 0x61 && byte <= 0x7A) // a-z
                || byte == 0x2D // -
                || byte == 0x5F // _
                || byte == 0x2E // .
        }
    }
}
#endif
