import Foundation
import FaberRuntime

/// Default Apple platform host implementing the standard `apple:*` Faber routes.
///
/// Subclass `FaberAppleHost` and conform to your generated `FaberHost` protocol
/// to inherit all standard `apple:os/*`, `apple:fs/*`, `apple:defaults/*`,
/// `apple:clipboard/*`, and `apple:url/*` implementations automatically while
/// adding only your application's custom routes:
///
/// ```swift
/// final class MyAppHost: FaberAppleHost, FaberHost {
///     func myapp_notify(_ message: String) throws { ... }
/// }
/// ```
///
/// Alternatively, call `FaberAppleHost().install()` to register `apple:*` routes
/// directly on `FaberSermo` without a generated protocol.
open class FaberAppleHost: @unchecked Sendable {
    public let defaults: FaberAppleDefaults
    public let logSubsystem: String
    public let logCategory: String

    public init(
        defaultsSuiteName: String? = nil,
        logSubsystem: String = "org.faberlang.apple",
        logCategory: String = "faber"
    ) {
        self.defaults = FaberAppleDefaults(suiteName: defaultsSuiteName)
        self.logSubsystem = logSubsystem
        self.logCategory = logCategory
    }

    // MARK: - apple:os/*

    open func apple_os_home_dir() throws -> String {
        FaberAppleOS.homeDir()
    }

    open func apple_os_env(_ key: String) throws -> String {
        FaberAppleOS.env(key)
    }

    open func apple_os_now_secs() throws -> Int {
        FaberAppleOS.nowSecs()
    }

    open func apple_os_log(_ message: String) throws {
        FaberAppleOS.log(message, subsystem: logSubsystem, category: logCategory)
    }

    open func apple_os_platform() throws -> String {
        FaberAppleOS.platform()
    }

    open func apple_os_device_model() throws -> String {
        FaberAppleOS.deviceModel()
    }

    // MARK: - apple:fs/*

    open func apple_fs_read_text(_ path: String) throws -> String {
        FaberAppleFS.readText(path)
    }

    open func apple_fs_write_text(_ args: [String]) throws -> Bool {
        guard args.count >= 2 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:fs/write_text expects [path, content]"
            )
        }
        return FaberAppleFS.writeText(path: args[0], content: args[1])
    }

    open func apple_fs_exists(_ path: String) throws -> Bool {
        FaberAppleFS.exists(path)
    }

    open func apple_fs_documents_dir() throws -> String {
        FaberAppleFS.documentsDir()
    }

    open func apple_fs_caches_dir() throws -> String {
        FaberAppleFS.cachesDir()
    }

    // MARK: - apple:defaults/*

    open func apple_defaults_get_string(_ key: String) throws -> String {
        defaults.getString(key)
    }

    open func apple_defaults_set_string(_ args: [String]) throws {
        guard args.count >= 2 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:defaults/set_string expects [key, value]"
            )
        }
        defaults.setString(args[0], args[1])
    }

    open func apple_defaults_get_bool(_ key: String) throws -> Bool {
        defaults.getBool(key)
    }

    open func apple_defaults_set_bool(_ args: [String]) throws {
        guard args.count >= 2 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:defaults/set_bool expects [key, value]"
            )
        }
        let lowered = args[1].lowercased()
        let flag = lowered == "true" || lowered == "1" || lowered == "yes"
        defaults.setBool(args[0], flag)
    }

    open func apple_defaults_get_int(_ key: String) throws -> Int {
        defaults.getInt(key)
    }

    open func apple_defaults_set_int(_ args: [String]) throws {
        guard args.count >= 2, let parsed = Int(args[1]) else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:defaults/set_int expects [key, integerString]"
            )
        }
        defaults.setInt(args[0], parsed)
    }

    open func apple_defaults_remove(_ key: String) throws {
        defaults.remove(key)
    }

    // MARK: - apple:clipboard/*

    open func apple_clipboard_get_text() throws -> String {
        FaberAppleClipboard.getText()
    }

    open func apple_clipboard_set_text(_ text: String) throws {
        FaberAppleClipboard.setText(text)
    }

    // MARK: - apple:url/*

    open func apple_url_open(_ url: String) throws -> Bool {
        FaberAppleURL.open(url)
    }

    // MARK: - Dynamic FaberSermo Dispatch

    /// Install this host directly onto `FaberSermo` for dynamic route dispatch.
    public func install() {
        FaberSermo.installHost { [self] route, opener in
            try self.dispatch(route: route, opener: opener)
        }
    }

    /// Dispatch a standard `apple:*` (or canonical `@faberlang/apple:*`) route dynamically.
    open func dispatch(route: String, opener: Any?) throws -> Any? {
        let normalized: String
        if route.hasPrefix("@faberlang/apple:") {
            normalized = "apple:" + route.dropFirst("@faberlang/apple:".count)
        } else {
            normalized = route
        }
        switch normalized {
        case "apple:os/home_dir":
            return try apple_os_home_dir()
        case "apple:os/env":
            let key: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_os_env(key)
        case "apple:os/now_secs":
            return try apple_os_now_secs()
        case "apple:os/log":
            let msg: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            try apple_os_log(msg)
            return nil
        case "apple:os/platform":
            return try apple_os_platform()
        case "apple:os/device_model":
            return try apple_os_device_model()
        case "apple:fs/read_text":
            let path: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_fs_read_text(path)
        case "apple:fs/write_text":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_fs_write_text(args)
        case "apple:fs/exists":
            let path: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_fs_exists(path)
        case "apple:fs/documents_dir":
            return try apple_fs_documents_dir()
        case "apple:fs/caches_dir":
            return try apple_fs_caches_dir()
        case "apple:defaults/get_string":
            let key: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_defaults_get_string(key)
        case "apple:defaults/set_string":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            try apple_defaults_set_string(args)
            return nil
        case "apple:defaults/get_bool":
            let key: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_defaults_get_bool(key)
        case "apple:defaults/set_bool":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            try apple_defaults_set_bool(args)
            return nil
        case "apple:defaults/get_int":
            let key: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_defaults_get_int(key)
        case "apple:defaults/set_int":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            try apple_defaults_set_int(args)
            return nil
        case "apple:defaults/remove":
            let key: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            try apple_defaults_remove(key)
            return nil
        case "apple:clipboard/get_text":
            return try apple_clipboard_get_text()
        case "apple:clipboard/set_text":
            let text: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            try apple_clipboard_set_text(text)
            return nil
        case "apple:url/open":
            let raw: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_url_open(raw)
        default:
            throw FaberSermoFault(kind: "unavailable", message: "unsupported ad route: \(route)")
        }
    }
}
