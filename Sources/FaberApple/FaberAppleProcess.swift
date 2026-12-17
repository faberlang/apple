import Foundation
#if os(macOS)
import Darwin
#endif

/// Line-buffered stdout/stderr event dispatched to `stdoutRoute` / `stderrRoute` for `apple:macos/process/*`.
public struct FaberAppleProcessLineEvent: Codable, Sendable, Equatable {
    public let id: String
    public let line: String

    public init(id: String, line: String) {
        self.id = id
        self.line = line
    }
}

/// Termination event dispatched to `exitRoute` for `apple:macos/process/*`.
public struct FaberAppleProcessExitEvent: Codable, Sendable, Equatable {
    public let id: String
    public let code: Int
    public let reason: String

    public init(id: String, code: Int, reason: String) {
        self.id = id
        self.code = code
        self.reason = reason
    }
}

/// Active managed process entry returned in the JSON array from `apple:macos/process/list`.
public struct FaberAppleProcessInfo: Codable, Sendable, Equatable {
    public let id: String
    public let pid: Int

    public init(id: String, pid: Int) {
        self.id = id
        self.pid = pid
    }
}

#if os(macOS)
private final class FaberAppleProcessManager: @unchecked Sendable {
    private final class ManagedProcess: @unchecked Sendable {
        let id: String
        let token: UUID
        let pid: pid_t
        let ioLock = NSLock()
        var stdinFD: Int32

        init(id: String, token: UUID, pid: pid_t, stdinFD: Int32) {
            self.id = id
            self.token = token
            self.pid = pid
            self.stdinFD = stdinFD
        }

        func writeStdin(_ text: String) -> Bool {
            ioLock.lock()
            let fd = stdinFD
            if fd < 0 {
                ioLock.unlock()
                return false
            }
            let bytes = Array(text.utf8)
            var offset = 0
            while offset < bytes.count {
                let written = bytes.withUnsafeBytes { raw -> ssize_t in
                    guard let base = raw.baseAddress else { return 0 }
                    return Darwin.write(fd, base.advanced(by: offset), bytes.count - offset)
                }
                if written < 0 {
                    if errno == EINTR {
                        continue
                    }
                    ioLock.unlock()
                    return false
                }
                if written == 0 {
                    ioLock.unlock()
                    return false
                }
                offset += written
            }
            ioLock.unlock()
            return true
        }

        func closeStdin() -> Bool {
            ioLock.lock()
            let fd = stdinFD
            stdinFD = -1
            ioLock.unlock()
            guard fd >= 0 else { return false }
            Darwin.close(fd)
            return true
        }
    }

    private let lock = NSLock()
    private var processes: [String: ManagedProcess] = [:]
    private var supersededTokens: Set<UUID> = []

    private static func setCloExec(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFD)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFD, flags | FD_CLOEXEC)
        }
    }

    private static func setNoSigPipe(_ fd: Int32) {
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
    }

    private static func makePipe() -> (read: Int32, write: Int32)? {
        var fds: [Int32] = [-1, -1]
        guard Darwin.pipe(&fds) == 0 else { return nil }
        return (fds[0], fds[1])
    }

    private static func parseSignal(_ name: String) -> Int32? {
        switch name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "TERM", "SIGTERM": return SIGTERM
        case "INT", "SIGINT": return SIGINT
        case "KILL", "SIGKILL": return SIGKILL
        default: return nil
        }
    }

    func spawn(
        id: String,
        executable: String,
        args: [String],
        cwd: String,
        envOverrides: [String: String],
        stdoutRoute: String,
        stderrRoute: String,
        exitRoute: String
    ) -> Bool {
        guard let stdinPipe = Self.makePipe() else { return false }
        guard let stdoutPipe = Self.makePipe() else {
            Darwin.close(stdinPipe.read)
            Darwin.close(stdinPipe.write)
            return false
        }
        guard let stderrPipe = Self.makePipe() else {
            Darwin.close(stdinPipe.read)
            Darwin.close(stdinPipe.write)
            Darwin.close(stdoutPipe.read)
            Darwin.close(stdoutPipe.write)
            return false
        }

        // Prevent parent pipe ends from leaking into this or other concurrent child spawns.
        Self.setCloExec(stdinPipe.write)
        Self.setCloExec(stdoutPipe.read)
        Self.setCloExec(stderrPipe.read)
        Self.setNoSigPipe(stdinPipe.write)

        var fileActions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&fileActions) == 0 else {
            Self.closeAll([stdinPipe.read, stdinPipe.write, stdoutPipe.read, stdoutPipe.write, stderrPipe.read, stderrPipe.write])
            return false
        }
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        posix_spawn_file_actions_adddup2(&fileActions, stdinPipe.read, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, stdoutPipe.write, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, stderrPipe.write, STDERR_FILENO)
        posix_spawn_file_actions_addclose(&fileActions, stdinPipe.read)
        posix_spawn_file_actions_addclose(&fileActions, stdoutPipe.write)
        posix_spawn_file_actions_addclose(&fileActions, stderrPipe.write)

        let resolvedCwd = cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        if !resolvedCwd.isEmpty {
            let expandedCwd = FaberAppleFS.resolvePath(resolvedCwd)
            let chdirStatus = expandedCwd.withCString { cPath in
                posix_spawn_file_actions_addchdir_np(&fileActions, cPath)
            }
            if chdirStatus != 0 {
                Self.closeAll([stdinPipe.read, stdinPipe.write, stdoutPipe.read, stdoutPipe.write, stderrPipe.read, stderrPipe.write])
                return false
            }
        }

        var attr: posix_spawnattr_t?
        guard posix_spawnattr_init(&attr) == 0 else {
            Self.closeAll([stdinPipe.read, stdinPipe.write, stdoutPipe.read, stdoutPipe.write, stderrPipe.read, stderrPipe.write])
            return false
        }
        defer { posix_spawnattr_destroy(&attr) }

        // Place the child in its own isolated process group (pgid == child pid).
        let flags = Int16(POSIX_SPAWN_SETPGROUP)
        posix_spawnattr_setflags(&attr, flags)
        posix_spawnattr_setpgroup(&attr, 0)

        let resolvedExec = executable.contains("/") ? FaberAppleFS.resolvePath(executable) : executable
        let argvStrings = [resolvedExec] + args
        let argvPointers: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) } + [nil]
        defer {
            for ptr in argvPointers {
                if let ptr { free(ptr) }
            }
        }

        var envDict = ProcessInfo.processInfo.environment
        for (k, v) in envOverrides {
            envDict[k] = v
        }
        let envStrings = envDict.map { "\($0.key)=\($0.value)" }
        let envPointers: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) } + [nil]
        defer {
            for ptr in envPointers {
                if let ptr { free(ptr) }
            }
        }

        // If an existing process with the same id is active, terminate its process group first.
        var previous: ManagedProcess?
        lock.lock()
        if let existing = processes.removeValue(forKey: id) {
            supersededTokens.insert(existing.token)
            previous = existing
        }
        lock.unlock()
        if let previous {
            _ = previous.closeStdin()
            _ = Darwin.kill(-previous.pid, SIGTERM)
        }

        var pid: pid_t = 0
        let spawnStatus: Int32 = resolvedExec.withCString { cExec in
            argvPointers.withUnsafeBufferPointer { argvBuf in
                envPointers.withUnsafeBufferPointer { envBuf in
                    if resolvedExec.contains("/") {
                        return posix_spawn(&pid, cExec, &fileActions, &attr, argvBuf.baseAddress, envBuf.baseAddress)
                    } else {
                        return posix_spawnp(&pid, cExec, &fileActions, &attr, argvBuf.baseAddress, envBuf.baseAddress)
                    }
                }
            }
        }

        // Close child pipe ends in parent regardless of outcome.
        Darwin.close(stdinPipe.read)
        Darwin.close(stdoutPipe.write)
        Darwin.close(stderrPipe.write)

        guard spawnStatus == 0, pid > 0 else {
            Darwin.close(stdinPipe.write)
            Darwin.close(stdoutPipe.read)
            Darwin.close(stderrPipe.read)
            return false
        }

        let childPid = pid
        let token = UUID()
        let managed = ManagedProcess(id: id, token: token, pid: childPid, stdinFD: stdinPipe.write)
        lock.lock()
        processes[id] = managed
        lock.unlock()

        let drainGroup = DispatchGroup()
        let stdoutFD = stdoutPipe.read
        let stderrFD = stderrPipe.read

        drainGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer {
                Darwin.close(stdoutFD)
                drainGroup.leave()
            }
            self?.streamLines(fd: stdoutFD, id: id, token: token, route: stdoutRoute)
        }

        drainGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer {
                Darwin.close(stderrFD)
                drainGroup.leave()
            }
            self?.streamLines(fd: stderrFD, id: id, token: token, route: stderrRoute)
        }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            var rawStatus: Int32 = 0
            while true {
                let waited = Darwin.waitpid(childPid, &rawStatus, 0)
                if waited < 0 && errno == EINTR {
                    continue
                }
                break
            }

            // Ensure all stdout/stderr lines are queued before the exit callback.
            drainGroup.wait()
            _ = managed.closeStdin()

            guard let self else { return }
            let wasSuperseded = self.finish(id: id, token: token)
            if wasSuperseded {
                return
            }

            let sig = rawStatus & 0x7f
            let exitEvent: FaberAppleProcessExitEvent
            if sig == 0 {
                let exitCode = Int((rawStatus >> 8) & 0xff)
                exitEvent = FaberAppleProcessExitEvent(id: id, code: exitCode, reason: "exit")
            } else {
                exitEvent = FaberAppleProcessExitEvent(id: id, code: Int(sig), reason: "signal")
            }

            FaberAppleEvents.dispatch(
                route: exitRoute,
                payload: FaberAppleProcess.encodeExitEvent(exitEvent)
            )
        }

        return true
    }

    private func streamLines(fd: Int32, id: String, token: UUID, route: String) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)

        while true {
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count < 0 {
                if errno == EINTR { continue }
                break
            }
            if count == 0 {
                break
            }
            buffer.append(contentsOf: chunk[0 ..< count])

            while let newlineIndex = buffer.firstIndex(of: 0x0A) {
                var lineData = buffer[buffer.startIndex ..< newlineIndex]
                if lineData.last == 0x0D {
                    lineData = lineData.dropLast()
                }
                let line = String(decoding: lineData, as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex ... newlineIndex)
                dispatchLineIfActive(id: id, token: token, route: route, line: line)
            }
        }

        if !buffer.isEmpty {
            var trailing = buffer
            if trailing.last == 0x0D {
                trailing = trailing.dropLast()
            }
            let line = String(decoding: trailing, as: UTF8.self)
            dispatchLineIfActive(id: id, token: token, route: route, line: line)
        }
    }

    private func dispatchLineIfActive(id: String, token: UUID, route: String, line: String) {
        guard !route.isEmpty else { return }
        lock.lock()
        let superseded = supersededTokens.contains(token)
        lock.unlock()
        guard !superseded else { return }
        let payload = FaberAppleProcess.encodeLineEvent(FaberAppleProcessLineEvent(id: id, line: line))
        FaberAppleEvents.dispatch(route: route, payload: payload)
    }

    private func finish(id: String, token: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if supersededTokens.remove(token) != nil {
            return true
        }
        if let current = processes[id], current.token == token {
            processes.removeValue(forKey: id)
        }
        return false
    }

    func writeStdin(id: String, text: String) -> Bool {
        lock.lock()
        let entry = processes[id]
        lock.unlock()
        guard let entry else { return false }
        return entry.writeStdin(text)
    }

    func closeStdin(id: String) -> Bool {
        lock.lock()
        let entry = processes[id]
        lock.unlock()
        guard let entry else { return false }
        return entry.closeStdin()
    }

    func signal(id: String, signalName: String) -> Bool {
        guard let sig = Self.parseSignal(signalName) else { return false }
        lock.lock()
        let entry = processes[id]
        lock.unlock()
        guard let entry else { return false }
        return Darwin.kill(-entry.pid, sig) == 0
    }

    func isRunning(id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return processes[id] != nil
    }

    func list() -> [FaberAppleProcessInfo] {
        lock.lock()
        defer { lock.unlock() }
        return processes.values
            .sorted { $0.id < $1.id }
            .map { FaberAppleProcessInfo(id: $0.id, pid: Int($0.pid)) }
    }

    func terminateAll() {
        lock.lock()
        let active = Array(processes.values)
        for entry in active {
            supersededTokens.insert(entry.token)
        }
        processes.removeAll()
        lock.unlock()

        for entry in active {
            _ = entry.closeStdin()
            _ = Darwin.kill(-entry.pid, SIGTERM)
        }
        guard !active.isEmpty else { return }

        // Brief grace window before escalating remaining process groups to SIGKILL.
        let deadline = Date().addingTimeInterval(0.25)
        while Date() < deadline {
            let anyAlive = active.contains { Darwin.kill(-$0.pid, 0) == 0 }
            if !anyAlive {
                return
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        for entry in active {
            _ = Darwin.kill(-entry.pid, SIGKILL)
        }
    }

    private static func closeAll(_ fds: [Int32]) {
        for fd in fds where fd >= 0 {
            Darwin.close(fd)
        }
    }
}
#endif

/// Managed macOS child process-group supervisor backing `apple:macos/process/*` routes.
///
/// Spawns each child in its own isolated process group (`POSIX_SPAWN_SETPGROUP`), streams
/// line-buffered stdout/stderr and exit events to Faber callback routes on `@MainActor`,
/// and guarantees zero orphaned sub-processes on `signal` or `FaberAppleApp.quit()`.
public enum FaberAppleProcess {
    #if os(macOS)
    private static let manager = FaberAppleProcessManager()
    #endif

    /// Parse a JSON string array for `argsJson`. Empty string yields `[]`; invalid JSON returns `nil`.
    public static func parseArgsJSON(_ raw: String) -> [String]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return []
        }
        guard let data = trimmed.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String].self, from: data)
        else {
            return nil
        }
        return decoded
    }

    /// Encode a line event as deterministic JSON (`{"id":"...","line":"..."}`).
    public static func encodeLineEvent(_ event: FaberAppleProcessLineEvent) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(event),
              let json = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return json
    }

    /// Encode a termination event as deterministic JSON (`{"code":0,"id":"...","reason":"exit"}`).
    public static func encodeExitEvent(_ event: FaberAppleProcessExitEvent) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(event),
              let json = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return json
    }

    /// Spawn a child process in its own process group.
    @discardableResult
    public static func spawn(
        id: String,
        executable: String,
        argsJSON: String = "[]",
        cwd: String = "",
        envJSON: String = "",
        stdoutRoute: String = "",
        stderrRoute: String = "",
        exitRoute: String = ""
    ) -> Bool {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedExec = executable.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty,
              !trimmedExec.isEmpty,
              let args = parseArgsJSON(argsJSON),
              let env = FaberAppleHTTP.parseHeadersJSON(envJSON)
        else {
            return false
        }
        #if os(macOS)
        return manager.spawn(
            id: trimmedID,
            executable: trimmedExec,
            args: args,
            cwd: cwd,
            envOverrides: env,
            stdoutRoute: stdoutRoute,
            stderrRoute: stderrRoute,
            exitRoute: exitRoute
        )
        #else
        _ = (args, cwd, env, stdoutRoute, stderrRoute, exitRoute)
        return false
        #endif
    }

    /// Write UTF-8 text to the managed child's stdin pipe.
    @discardableResult
    public static func writeStdin(id: String, text: String) -> Bool {
        #if os(macOS)
        return manager.writeStdin(id: id, text: text)
        #else
        _ = (id, text)
        return false
        #endif
    }

    /// Close the managed child's stdin pipe (sending EOF).
    @discardableResult
    public static func closeStdin(id: String) -> Bool {
        #if os(macOS)
        return manager.closeStdin(id: id)
        #else
        _ = id
        return false
        #endif
    }

    /// Send `"TERM"`, `"INT"`, or `"KILL"` to the managed child's entire process group (`-pgid`).
    @discardableResult
    public static func signal(id: String, signalName: String) -> Bool {
        #if os(macOS)
        return manager.signal(id: id, signalName: signalName)
        #else
        _ = (id, signalName)
        return false
        #endif
    }

    /// Whether a managed process with `id` is currently running.
    public static func isRunning(id: String) -> Bool {
        #if os(macOS)
        return manager.isRunning(id: id)
        #else
        _ = id
        return false
        #endif
    }

    /// Return a JSON array of active managed processes (`[{"id":"...","pid":123}]`).
    public static func listJSON() -> String {
        #if os(macOS)
        let entries = manager.list()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(entries),
              let json = String(data: data, encoding: .utf8)
        else {
            return "[]"
        }
        return json
        #else
        return "[]"
        #endif
    }

    /// Terminate all active managed child process groups (called automatically by `FaberAppleApp.quit()`).
    public static func terminateAll() {
        #if os(macOS)
        manager.terminateAll()
        #endif
    }
}
