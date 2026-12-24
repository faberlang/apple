import Foundation
#if canImport(OSLog)
import OSLog
#endif
#if os(macOS)
import IOKit.ps
#endif

/// Cross-Apple operating system helpers backing `apple:os/*` routes.
public enum FaberAppleOS {
    /// Current user or app container home directory.
    public static func homeDir() -> String {
        NSHomeDirectory()
    }

    /// Environment variable value, or empty string when unset.
    public static func env(_ key: String) -> String {
        ProcessInfo.processInfo.environment[key] ?? ""
    }

    /// Current Unix timestamp in whole seconds.
    public static func nowSecs() -> Int {
        Int(Date().timeIntervalSince1970)
    }

    /// Current Unix timestamp in milliseconds.
    public static func nowMs() -> Int {
        Int(Date().timeIntervalSince1970 * 1000.0)
    }

    /// Current macOS power source: `"ac"`, `"battery"`, or `"unknown"` (`"unknown"` on non-macOS).
    public static func powerSource() -> String {
        #if os(macOS)
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let rawType = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String?
        else {
            return "unknown"
        }
        if rawType == kIOPSACPowerValue {
            return "ac"
        }
        if rawType == kIOPSBatteryPowerValue {
            return "battery"
        }
        return "unknown"
        #else
        return "unknown"
        #endif
    }

    /// Current macOS power mode, or unknown when it cannot be distinguished.
    public static func powerMode() -> String {
        #if os(macOS)
        // This API identifies low power mode but does not distinguish automatic from high.
        return ProcessInfo.processInfo.isLowPowerModeEnabled ? "low" : "unknown"
        #else
        return "unknown"
        #endif
    }

    /// Current thermal state, or unknown on unsupported platforms.
    public static func thermalState() -> String {
        #if canImport(Darwin)
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
        #else
        return "unknown"
        #endif
    }

    /// Emit a diagnostic message through Apple's unified logging system.
    public static func log(_ message: String, subsystem: String = "org.faberlang.apple", category: String = "faber") {
        #if canImport(OSLog)
        let logger = Logger(subsystem: subsystem, category: category)
        logger.notice("\(message, privacy: .public)")
        #else
        fputs("\(message)\n", stderr)
        #endif
    }

    /// Canonical Apple platform name for the compiled target.
    public static func platform() -> String {
        #if os(macOS)
        return "macOS"
        #elseif os(iOS)
        return "iOS"
        #elseif os(tvOS)
        return "tvOS"
        #elseif os(watchOS)
        return "watchOS"
        #elseif os(visionOS)
        return "visionOS"
        #else
        return "unknown"
        #endif
    }

    /// Hardware machine identifier (for example `"arm64"` or `"iPhone17,1"`).
    ///
    /// Uses `uname` so it is thread-safe and requires no `@MainActor` isolation.
    public static func deviceModel() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafePointer(to: &systemInfo.machine) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) { cString in
                String(cString: cString)
            }
        }
    }
}
