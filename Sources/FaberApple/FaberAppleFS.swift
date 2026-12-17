import Foundation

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
