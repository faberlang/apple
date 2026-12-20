import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Parsed result of a checked single-attempt UTF-8 file read (`apple:fs/read_text_checked`).
///
/// Canonical wire payload encoding:
/// - `.ok(text)` -> `"ok\n" + text` (an empty file encodes as `"ok\n"`).
/// - `.missing` -> `"missing"` (returned only for a confirmed no-file error).
/// - `.error(reason)` -> `"error\n" + reason`.
public enum FaberAppleFSReadResult: Equatable, Sendable {
    case ok(String)
    case missing
    case error(String)

    /// Canonical wire payload returned by `apple:fs/read_text_checked`.
    public var wirePayload: String {
        switch self {
        case .ok(let text):
            return "ok\n" + text
        case .missing:
            return "missing"
        case .error(let reason):
            return reason.isEmpty ? "error\nread failed" : "error\n" + reason
        }
    }

    /// Decode a canonical wire payload, returning `nil` for malformed or ambiguous strings.
    public static func parse(_ wirePayload: String) -> FaberAppleFSReadResult? {
        if wirePayload == "missing" {
            return .missing
        }
        if wirePayload.hasPrefix("ok\n") {
            return .ok(String(wirePayload.dropFirst(3)))
        }
        if wirePayload.hasPrefix("error\n") {
            return .error(String(wirePayload.dropFirst(6)))
        }
        return nil
    }
}

/// Cross-Apple filesystem helpers backing `apple:fs/*` routes.
public enum FaberAppleFS {
    /// Expand leading `~` references in a filesystem path.
    public static func resolvePath(_ raw: String) -> String {
        (raw as NSString).expandingTildeInPath
    }

    /// Read a UTF-8 text file, returning an empty string if the file cannot be read.
    public static func readText(_ path: String) -> String {
        let resolved = resolvePath(path)
        return (try? String(contentsOfFile: resolved, encoding: .utf8)) ?? ""
    }

    /// Read a UTF-8 text file once and return an unambiguous status payload (`apple:fs/read_text_checked`).
    ///
    /// - `"ok\n" + text` for a readable UTF-8 file (including empty `""` -> `"ok\n"`).
    /// - `"missing"` only for a confirmed no-file error (`ENOENT` / `CocoaError.fileReadNoSuchFile`).
    /// - `"error\n" + reason` for invalid paths, invalid UTF-8, directories, permission denial, or any other I/O error.
    ///
    /// Performs a single read with strict UTF-8 decoding and never runs an existence preflight.
    public static func readTextChecked(_ path: String) -> String {
        readTextChecked(path, readData: defaultReadData)
    }

    /// Injectable single-read variant of `readTextChecked(_:)` for deterministic fault testing.
    public static func readTextChecked(
        _ path: String,
        readData: (String) throws -> Data
    ) -> String {
        guard !path.isEmpty, !path.utf8.contains(0) else {
            return FaberAppleFSReadResult.error("invalid path").wirePayload
        }
        let resolved: String
        if path.hasPrefix("~") {
            let expanded = resolvePath(path)
            resolved = path.hasSuffix("/") && !expanded.hasSuffix("/") ? expanded + "/" : expanded
        } else {
            resolved = path
        }
        guard !resolved.isEmpty, !resolved.utf8.contains(0) else {
            return FaberAppleFSReadResult.error("invalid path").wirePayload
        }
        let data: Data
        do {
            data = try readData(resolved)
        } catch {
            return classifyReadError(error).wirePayload
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return FaberAppleFSReadResult.error("invalid utf-8").wirePayload
        }
        return FaberAppleFSReadResult.ok(text).wirePayload
    }

    private static func defaultReadData(_ resolvedPath: String) throws -> Data {
        #if canImport(Darwin)
        let fd = resolvedPath.withCString { open($0, O_RDONLY | O_CLOEXEC) }
        if fd < 0 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { close(fd) }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                read(fd, raw.baseAddress, raw.count)
            }
            if count > 0 {
                data.append(buffer, count: count)
            } else if count == 0 {
                return data
            } else if errno == EINTR {
                continue
            } else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
        #else
        return try Data(contentsOf: URL(fileURLWithPath: resolvedPath))
        #endif
    }

    private static func findPOSIXErrorCode(_ error: NSError) -> Int32? {
        var current: NSError? = error
        var depth = 0
        while let err = current, depth < 8 {
            if err.domain == NSPOSIXErrorDomain {
                return Int32(err.code)
            }
            current = err.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return nil
    }

    private static func posixErrorMessage(_ code: Int32) -> String {
        #if canImport(Darwin)
        var buffer = [CChar](repeating: 0, count: 256)
        if strerror_r(code, &buffer, buffer.count) == 0 {
            let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            let message = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !message.isEmpty {
                return message
            }
        }
        #endif
        return "posix error \(code)"
    }

    private static func classifyReadError(_ error: Error) -> FaberAppleFSReadResult {
        let nsError = error as NSError
        if let posixCode = findPOSIXErrorCode(nsError) {
            if posixCode == ENOENT {
                return .missing
            }
            return .error(posixErrorMessage(posixCode))
        }
        if nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.fileReadNoSuchFile.rawValue {
            return .missing
        }
        let detail = nsError.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return .error(detail.isEmpty ? "read failed" : detail)
    }

    /// Write UTF-8 text to a file, creating parent directories as needed.
    @discardableResult
    public static func writeText(path: String, content: String) -> Bool {
        let resolved = resolvePath(path)
        let url = URL(fileURLWithPath: resolved)
        let parent = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }

    /// Whether a file or directory exists at `path`.
    public static func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: resolvePath(path))
    }

    /// App/user Documents directory path (preferred writable location on iOS).
    public static func documentsDir() -> String {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.path ?? ""
    }

    /// App/user Caches directory path.
    public static func cachesDir() -> String {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.path ?? ""
    }

    /// App/user Application Support directory path.
    public static func appSupportDir() -> String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.path ?? ""
    }

    /// Return a sorted JSON array of directory entry names at `path`, or `"[]"` if unreadable.
    public static func listDir(_ path: String) -> String {
        let resolved = resolvePath(path)
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: resolved) else {
            return "[]"
        }
        let sorted = entries.sorted()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(sorted),
              let json = String(data: data, encoding: .utf8)
        else {
            return "[]"
        }
        return json
    }

    /// Whether `path` exists and is a directory.
    public static func isDir(_ path: String) -> Bool {
        let resolved = resolvePath(path)
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: resolved, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Create `path` and any missing intermediate parent directories.
    @discardableResult
    public static func mkdirAll(_ path: String) -> Bool {
        let resolved = resolvePath(path)
        guard !resolved.isEmpty else { return false }
        do {
            try FileManager.default.createDirectory(atPath: resolved, withIntermediateDirectories: true)
            return true
        } catch {
            return false
        }
    }

    /// Remove the file or directory tree at `path`.
    @discardableResult
    public static func remove(_ path: String) -> Bool {
        let resolved = resolvePath(path)
        guard !resolved.isEmpty else { return false }
        do {
            try FileManager.default.removeItem(atPath: resolved)
            return true
        } catch {
            return false
        }
    }
}
