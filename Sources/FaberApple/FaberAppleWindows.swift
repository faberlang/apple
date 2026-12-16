import Foundation
#if os(macOS)
import AppKit
import ApplicationServices
#endif

/// Top-left-origin display geometry returned by `apple:macos/windows/screens`.
public struct FaberAppleScreenInfo: Codable, Sendable, Equatable {
    public let id: Int
    public let name: String
    public let main: Bool
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let visible_x: Double
    public let visible_y: Double
    public let visible_width: Double
    public let visible_height: Double

    public init(
        id: Int,
        name: String,
        main: Bool,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        visible_x: Double,
        visible_y: Double,
        visible_width: Double,
        visible_height: Double
    ) {
        self.id = id
        self.name = name
        self.main = main
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.visible_x = visible_x
        self.visible_y = visible_y
        self.visible_width = visible_width
        self.visible_height = visible_height
    }
}

/// Window metadata and top-left global frame returned by `apple:macos/windows/focused` & `list`.
public struct FaberAppleWindowInfo: Codable, Sendable, Equatable {
    public let pid: Int
    public let app: String
    public let bundle_id: String
    public let window_index: Int
    public let title: String
    public let role: String
    public let subrole: String
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let minimized: Bool

    public init(
        pid: Int,
        app: String,
        bundle_id: String,
        window_index: Int,
        title: String,
        role: String,
        subrole: String,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        minimized: Bool
    ) {
        self.pid = pid
        self.app = app
        self.bundle_id = bundle_id
        self.window_index = window_index
        self.title = title
        self.role = role
        self.subrole = subrole
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.minimized = minimized
    }
}

/// Top-left rectangle helper used to normalize AppKit bottom-left screen frames to AX coordinates.
public struct FaberAppleRect: Sendable, Equatable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// macOS Accessibility trust & window management (`AXUIElement` + `NSScreen`) backing
/// `apple:macos/accessibility/*` and `apple:macos/windows/*`.
public enum FaberAppleWindows {
    /// Convert an AppKit bottom-left coordinate rectangle into Accessibility top-left coordinates
    /// relative to the primary display's height (`NSScreen.screens.first?.frame.height`).
    public static func cocoaRectToTopLeft(
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        primaryHeight: Double
    ) -> FaberAppleRect {
        FaberAppleRect(
            x: x,
            y: primaryHeight - y - height,
            width: width,
            height: height
        )
    }

    /// Check whether this process is trusted for macOS Accessibility (`AXIsProcessTrusted()`).
    public static func isAccessibilityTrusted() -> Bool {
        #if os(macOS)
        return AXIsProcessTrusted()
        #else
        return false
        #endif
    }

    /// Check Accessibility trust and show the system Accessibility prompt if not yet granted.
    @discardableResult
    public static func requestAccessibilityTrust() -> Bool {
        #if os(macOS)
        let options = ["AXTrustedCheckOptionPrompt" as CFString: kCFBooleanTrue as Any] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
        #else
        return false
        #endif
    }

    /// Return all connected screens with full and visible frames in top-left global AX coordinates.
    public static func screens() -> [FaberAppleScreenInfo] {
        #if os(macOS)
        return FaberAppleMain.sync {
            let allScreens = NSScreen.screens
            let primaryHeight = Double(allScreens.first?.frame.height ?? 0)
            let mainScreen = NSScreen.main
            return allScreens.enumerated().map { index, screen in
                let number = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.intValue ?? index
                let full = cocoaRectToTopLeft(
                    x: Double(screen.frame.origin.x),
                    y: Double(screen.frame.origin.y),
                    width: Double(screen.frame.size.width),
                    height: Double(screen.frame.size.height),
                    primaryHeight: primaryHeight
                )
                let visible = cocoaRectToTopLeft(
                    x: Double(screen.visibleFrame.origin.x),
                    y: Double(screen.visibleFrame.origin.y),
                    width: Double(screen.visibleFrame.size.width),
                    height: Double(screen.visibleFrame.size.height),
                    primaryHeight: primaryHeight
                )
                return FaberAppleScreenInfo(
                    id: number,
                    name: screen.localizedName,
                    main: screen == mainScreen,
                    x: full.x,
                    y: full.y,
                    width: full.width,
                    height: full.height,
                    visible_x: visible.x,
                    visible_y: visible.y,
                    visible_width: visible.width,
                    visible_height: visible.height
                )
            }
        }
        #else
        return []
        #endif
    }

    /// Return `screens()` encoded as a JSON array string.
    public static func screensJSON() -> String {
        encodeJSON(screens(), fallback: "[]")
    }

    /// Return the currently focused application's focused window, or `nil` if unavailable.
    public static func focusedWindow() -> FaberAppleWindowInfo? {
        #if os(macOS)
        guard AXIsProcessTrusted() else { return nil }
        let systemWide = AXUIElementCreateSystemWide()
        guard let appElement = axElementAttribute(systemWide, kAXFocusedApplicationAttribute) else {
            return nil
        }
        var pid: pid_t = 0
        guard AXUIElementGetPid(appElement, &pid) == .success else { return nil }
        guard let winElement = axElementAttribute(appElement, kAXFocusedWindowAttribute) else {
            return nil
        }
        let running = NSRunningApplication(processIdentifier: pid)
        let appName = running?.localizedName ?? ""
        let bundleId = running?.bundleIdentifier ?? ""
        let allWindows = axWindows(for: appElement)
        let windowIndex = allWindows.firstIndex(where: { CFEqual($0, winElement) }) ?? 0
        return readWindowInfo(
            winElement,
            pid: Int(pid),
            appName: appName,
            bundleId: bundleId,
            windowIndex: windowIndex
        )
        #else
        return nil
        #endif
    }

    /// Return `focusedWindow()` encoded as a JSON object string, or `""` if none.
    public static func focusedWindowJSON() -> String {
        guard let info = focusedWindow() else { return "" }
        return encodeJSON(info, fallback: "")
    }

    /// Enumerate visible windows across running GUI applications via Accessibility.
    public static func listWindows() -> [FaberAppleWindowInfo] {
        #if os(macOS)
        guard AXIsProcessTrusted() else { return [] }
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        var results: [FaberAppleWindowInfo] = []
        for app in apps {
            let pid = app.processIdentifier
            let appElement = AXUIElementCreateApplication(pid)
            let appName = app.localizedName ?? ""
            let bundleId = app.bundleIdentifier ?? ""
            let windows = axWindows(for: appElement)
            for (index, winElement) in windows.enumerated() {
                if let info = readWindowInfo(
                    winElement,
                    pid: Int(pid),
                    appName: appName,
                    bundleId: bundleId,
                    windowIndex: index
                ) {
                    if info.width > 0 && info.height > 0 {
                        results.append(info)
                    }
                }
            }
        }
        return results
        #else
        return []
        #endif
    }

    /// Return `listWindows()` encoded as a JSON array string.
    public static func listWindowsJSON() -> String {
        encodeJSON(listWindows(), fallback: "[]")
    }

    /// Move and resize a specific window (identified by `pid` and `windowIndex`) in top-left global AX coordinates.
    @discardableResult
    public static func setWindowFrame(
        pid: Int,
        windowIndex: Int,
        x: Double,
        y: Double,
        width: Double,
        height: Double
    ) -> Bool {
        #if os(macOS)
        guard AXIsProcessTrusted(), pid > 0, windowIndex >= 0 else { return false }
        let appElement = AXUIElementCreateApplication(pid_t(pid))
        let windows = axWindows(for: appElement)
        guard windowIndex < windows.count else { return false }
        return applyFrame(windows[windowIndex], x: x, y: y, width: width, height: height)
        #else
        _ = (pid, windowIndex, x, y, width, height)
        return false
        #endif
    }

    /// Move and resize the currently focused window in top-left global AX coordinates.
    @discardableResult
    public static func setFocusedWindowFrame(
        x: Double,
        y: Double,
        width: Double,
        height: Double
    ) -> Bool {
        #if os(macOS)
        guard AXIsProcessTrusted() else { return false }
        let systemWide = AXUIElementCreateSystemWide()
        guard let appElement = axElementAttribute(systemWide, kAXFocusedApplicationAttribute),
              let winElement = axElementAttribute(appElement, kAXFocusedWindowAttribute)
        else {
            return false
        }
        return applyFrame(winElement, x: x, y: y, width: width, height: height)
        #else
        _ = (x, y, width, height)
        return false
        #endif
    }

    /// Activate the owning app and raise the specified window.
    @discardableResult
    public static func focusWindow(pid: Int, windowIndex: Int) -> Bool {
        #if os(macOS)
        guard AXIsProcessTrusted(), pid > 0, windowIndex >= 0 else { return false }
        let appElement = AXUIElementCreateApplication(pid_t(pid))
        let windows = axWindows(for: appElement)
        guard windowIndex < windows.count else { return false }
        NSRunningApplication(processIdentifier: pid_t(pid))?.activate(options: [])
        let raiseStatus = AXUIElementPerformAction(windows[windowIndex], kAXRaiseAction as CFString)
        return raiseStatus == .success
        #else
        _ = (pid, windowIndex)
        return false
        #endif
    }

    // MARK: - Private helpers

    private static func encodeJSON<T: Encodable>(_ value: T, fallback: String) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let json = String(data: data, encoding: .utf8)
        else {
            return fallback
        }
        return json
    }

    #if os(macOS)
    private static func axElementAttribute(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let unwrapped = value,
              CFGetTypeID(unwrapped) == AXUIElementGetTypeID()
        else {
            return nil
        }
        return unsafeDowncast(unwrapped, to: AXUIElement.self)
    }

    private static func axWindows(for appElement: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success,
              let array = value as? [AXUIElement]
        else {
            return []
        }
        return array
    }

    private static func axStringAttribute(_ element: AXUIElement, _ attribute: String) -> String {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let str = value as? String
        else {
            return ""
        }
        return str
    }

    private static func axBoolAttribute(_ element: AXUIElement, _ attribute: String) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let num = value as? NSNumber
        else {
            return false
        }
        return num.boolValue
    }

    private static func axPointAttribute(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let unwrapped = value,
              CFGetTypeID(unwrapped) == AXValueGetTypeID()
        else {
            return nil
        }
        let axVal = unsafeDowncast(unwrapped, to: AXValue.self)
        var point = CGPoint.zero
        guard AXValueGetValue(axVal, .cgPoint, &point) else { return nil }
        return point
    }

    private static func axSizeAttribute(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let unwrapped = value,
              CFGetTypeID(unwrapped) == AXValueGetTypeID()
        else {
            return nil
        }
        let axVal = unsafeDowncast(unwrapped, to: AXValue.self)
        var size = CGSize.zero
        guard AXValueGetValue(axVal, .cgSize, &size) else { return nil }
        return size
    }

    private static func readWindowInfo(
        _ winElement: AXUIElement,
        pid: Int,
        appName: String,
        bundleId: String,
        windowIndex: Int
    ) -> FaberAppleWindowInfo? {
        let pos = axPointAttribute(winElement, kAXPositionAttribute) ?? .zero
        let size = axSizeAttribute(winElement, kAXSizeAttribute) ?? .zero
        return FaberAppleWindowInfo(
            pid: pid,
            app: appName,
            bundle_id: bundleId,
            window_index: windowIndex,
            title: axStringAttribute(winElement, kAXTitleAttribute),
            role: axStringAttribute(winElement, kAXRoleAttribute),
            subrole: axStringAttribute(winElement, kAXSubroleAttribute),
            x: Double(pos.x),
            y: Double(pos.y),
            width: Double(size.width),
            height: Double(size.height),
            minimized: axBoolAttribute(winElement, kAXMinimizedAttribute)
        )
    }

    private static func applyFrame(
        _ winElement: AXUIElement,
        x: Double,
        y: Double,
        width: Double,
        height: Double
    ) -> Bool {
        // Position -> Size -> Position handles cross-display scaling and window size constraints cleanly.
        var point = CGPoint(x: x, y: y)
        var size = CGSize(width: max(1, width), height: max(1, height))
        guard let posVal = AXValueCreate(.cgPoint, &point),
              let sizeVal = AXValueCreate(.cgSize, &size)
        else {
            return false
        }
        let p1 = AXUIElementSetAttributeValue(winElement, kAXPositionAttribute as CFString, posVal)
        let s1 = AXUIElementSetAttributeValue(winElement, kAXSizeAttribute as CFString, sizeVal)
        let p2 = AXUIElementSetAttributeValue(winElement, kAXPositionAttribute as CFString, posVal)
        return (p1 == .success || p2 == .success) && s1 == .success
    }
    #endif
}
