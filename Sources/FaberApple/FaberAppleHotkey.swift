import Foundation
#if os(macOS)
import Carbon
import CoreGraphics
#endif

/// Parsed keyboard shortcut (virtual keyCode + Carbon modifier flags).
public struct FaberAppleShortcut: Sendable, Equatable {
    public let keyCode: UInt32
    public let carbonModifiers: UInt32

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }
}

private struct FaberHotkeyListEntry: Codable, Sendable {
    let id: String
    let shortcut: String
}

#if os(macOS)
private let faberHotkeySignature: OSType = 0x4641_4248 // 'FABH'

@MainActor
private final class FaberAppleHotkeyManager {
    private struct Registration {
        let id: String
        let shortcut: String
        let callbackRoute: String
        let numericId: UInt32
        let ref: EventHotKeyRef
    }

    private var registrationsById: [String: Registration] = [:]
    private var idByNumeric: [UInt32: String] = [:]
    private var nextNumericId: UInt32 = 1
    private var handlerInstalled = false

    private func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                guard let event else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr, hotKeyID.signature == faberHotkeySignature else {
                    return OSStatus(eventNotHandledErr)
                }
                let triggeredNumeric = hotKeyID.id
                MainActor.assumeIsolated {
                    FaberAppleHotkey.handleTriggered(numericId: triggeredNumeric)
                }
                return noErr
            },
            1,
            &eventSpec,
            nil,
            nil
        )
        if status == noErr {
            handlerInstalled = true
        }
    }

    func register(id: String, shortcut: String, callbackRoute: String) -> Bool {
        guard !id.isEmpty, let parsed = FaberAppleHotkey.parseShortcut(shortcut) else {
            return false
        }
        installHandlerIfNeeded()
        _ = unregister(id: id)

        let numericId = nextNumericId
        nextNumericId &+= 1
        if nextNumericId == 0 { nextNumericId = 1 }

        let hotKeyID = EventHotKeyID(signature: faberHotkeySignature, id: numericId)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            parsed.keyCode,
            parsed.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref else {
            return false
        }
        let reg = Registration(
            id: id,
            shortcut: shortcut,
            callbackRoute: callbackRoute,
            numericId: numericId,
            ref: ref
        )
        registrationsById[id] = reg
        idByNumeric[numericId] = id
        return true
    }

    func unregister(id: String) -> Bool {
        guard let reg = registrationsById.removeValue(forKey: id) else {
            return false
        }
        idByNumeric.removeValue(forKey: reg.numericId)
        UnregisterEventHotKey(reg.ref)
        return true
    }

    func unregisterAll() {
        let all = Array(registrationsById.values)
        registrationsById.removeAll()
        idByNumeric.removeAll()
        for reg in all {
            UnregisterEventHotKey(reg.ref)
        }
    }

    func listJSON() -> String {
        let entries = registrationsById.values
            .sorted { $0.id < $1.id }
            .map { FaberHotkeyListEntry(id: $0.id, shortcut: $0.shortcut) }
        guard let data = try? JSONEncoder().encode(entries),
              let json = String(data: data, encoding: .utf8)
        else {
            return "[]"
        }
        return json
    }

    func handleTriggered(numericId: UInt32) {
        guard let id = idByNumeric[numericId], let reg = registrationsById[id] else { return }
        FaberAppleEvents.dispatch(route: reg.callbackRoute, payload: reg.id)
    }
}
#endif

/// Global macOS hotkeys (Carbon `RegisterEventHotKey`) and modifier polling backing `apple:macos/hotkey/*`.
public enum FaberAppleHotkey {
    // Carbon modifier bit constants (defined cross-platform so shortcut parsing is testable everywhere).
    public static let cmdMask: UInt32 = 0x0100      // cmdKey
    public static let shiftMask: UInt32 = 0x0200    // shiftKey
    public static let optionMask: UInt32 = 0x0800   // optionKey
    public static let controlMask: UInt32 = 0x1000  // controlKey

    private static let keyCodeTable: [String: UInt32] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "return": 36, "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42,
        ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
        "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
        "f17": 64, "f18": 79, "f19": 80, "f20": 90,
        "f5": 96, "f6": 97, "f7": 98, "f3": 99, "f8": 100, "f9": 101,
        "f11": 103, "f13": 105, "f16": 106, "f14": 107, "f10": 109, "f12": 111, "f15": 113,
        "home": 115, "pageup": 116, "forwarddelete": 117, "f4": 118, "end": 119,
        "f2": 120, "pagedown": 121, "f1": 122,
        "left": 123, "right": 124, "down": 125, "up": 126,
    ]

    #if os(macOS)
    @MainActor
    private static let manager = FaberAppleHotkeyManager()

    @MainActor
    fileprivate static func handleTriggered(numericId: UInt32) {
        manager.handleTriggered(numericId: numericId)
    }
    #endif

    /// Parse a human-readable shortcut string such as `"cmd+ctrl+left"`, `"opt+shift+1"`, or `"cmd+key:36"`.
    public static func parseShortcut(_ shortcut: String) -> FaberAppleShortcut? {
        let tokens = shortcut
            .split(separator: "+")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }

        var mods: UInt32 = 0
        var keyCode: UInt32?

        for token in tokens {
            switch token {
            case "cmd", "command", "super", "meta":
                mods |= cmdMask
            case "opt", "option", "alt":
                mods |= optionMask
            case "ctrl", "control":
                mods |= controlMask
            case "shift":
                mods |= shiftMask
            default:
                guard keyCode == nil else { return nil }
                if token.hasPrefix("key:"), let raw = UInt32(token.dropFirst(4)) {
                    keyCode = raw
                } else if let mapped = keyCodeTable[token] {
                    keyCode = mapped
                } else {
                    return nil
                }
            }
        }

        guard let finalKey = keyCode else { return nil }
        return FaberAppleShortcut(keyCode: finalKey, carbonModifiers: mods)
    }

    /// Register a global hotkey. When triggered, dispatches `id` to `callbackRoute` via `FaberSermo.answer`.
    @discardableResult
    public static func register(id: String, shortcut: String, callbackRoute: String) -> Bool {
        #if os(macOS)
        return FaberAppleMain.sync {
            manager.register(id: id, shortcut: shortcut, callbackRoute: callbackRoute)
        }
        #else
        _ = (id, shortcut, callbackRoute)
        return false
        #endif
    }

    /// Unregister a previously registered global hotkey by `id`.
    @discardableResult
    public static func unregister(id: String) -> Bool {
        #if os(macOS)
        return FaberAppleMain.sync {
            manager.unregister(id: id)
        }
        #else
        _ = id
        return false
        #endif
    }

    /// Unregister all active global hotkeys.
    public static func unregisterAll() {
        #if os(macOS)
        FaberAppleMain.sync {
            manager.unregisterAll()
        }
        #endif
    }

    /// Return a JSON array of currently registered hotkeys (`[{"id":"...","shortcut":"..."}]`).
    public static func listJSON() -> String {
        #if os(macOS)
        return FaberAppleMain.sync {
            manager.listJSON()
        }
        #else
        return "[]"
        #endif
    }

    /// Return the current combined system modifier key flags (`CGEventFlags.rawValue`) as `Int`.
    public static func modifierFlags() -> Int {
        #if os(macOS)
        return Int(CGEventSource.flagsState(.combinedSessionState).rawValue)
        #else
        return 0
        #endif
    }
}
