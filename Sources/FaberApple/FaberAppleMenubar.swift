import Foundation
#if os(macOS)
import AppKit
#endif

/// Declarative menu item specification decoded from JSON for `apple:macos/menubar/set_menu`.
public struct FaberAppleMenuItemSpec: Codable, Sendable, Equatable {
    public let kind: String
    public let title: String
    public let id: String
    public let payload: String
    public let key: String
    public let checked: Bool
    public let enabled: Bool
    public let tooltip: String
    public let children: [FaberAppleMenuItemSpec]

    public init(
        kind: String = "item",
        title: String = "",
        id: String = "",
        payload: String = "",
        key: String = "",
        checked: Bool = false,
        enabled: Bool = true,
        tooltip: String = "",
        children: [FaberAppleMenuItemSpec] = []
    ) {
        self.kind = kind
        self.title = title
        self.id = id
        self.payload = payload
        self.key = key
        self.checked = checked
        self.enabled = enabled
        self.tooltip = tooltip
        self.children = children
    }

    private enum CodingKeys: String, CodingKey {
        case kind, title, id, payload, key, checked, enabled, tooltip, children
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "item"
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        self.payload = try c.decodeIfPresent(String.self, forKey: .payload) ?? ""
        self.key = try c.decodeIfPresent(String.self, forKey: .key) ?? ""
        self.checked = try c.decodeIfPresent(Bool.self, forKey: .checked) ?? false
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.tooltip = try c.decodeIfPresent(String.self, forKey: .tooltip) ?? ""
        self.children = try c.decodeIfPresent([FaberAppleMenuItemSpec].self, forKey: .children) ?? []
    }
}

#if os(macOS)
@MainActor
private final class FaberAppleMenuController: NSObject, NSMenuDelegate {
    var statusItem: NSStatusItem?
    var actionRoute: String = ""
    var openRoute: String = ""

    func ensureStatusItem() -> NSStatusItem {
        if let existing = statusItem {
            return existing
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        return item
    }

    func setButton(symbol: String, title: String, tooltip: String) {
        let item = ensureStatusItem()
        guard let button = item.button else { return }
        if !symbol.isEmpty,
           let img = NSImage(systemSymbolName: symbol, accessibilityDescription: title.isEmpty ? symbol : title)
        {
            img.isTemplate = true
            button.image = img
            button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        } else {
            button.image = nil
        }
        button.title = title
        button.toolTip = tooltip.isEmpty ? nil : tooltip
    }

    func setMenu(items: [FaberAppleMenuItemSpec], actionRoute: String, openRoute: String) {
        self.actionRoute = actionRoute
        self.openRoute = openRoute
        let status = ensureStatusItem()
        let menu = buildMenu(from: items)
        menu.delegate = self
        status.menu = menu
    }

    func remove() {
        if let existing = statusItem {
            NSStatusBar.system.removeStatusItem(existing)
            statusItem = nil
        }
        actionRoute = ""
        openRoute = ""
    }

    private func buildMenu(from specs: [FaberAppleMenuItemSpec]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for spec in specs {
            switch spec.kind.lowercased() {
            case "separator":
                menu.addItem(.separator())
            case "header":
                let item = NSMenuItem.sectionHeader(title: spec.title)
                menu.addItem(item)
            case "submenu":
                let item = NSMenuItem(title: spec.title, action: nil, keyEquivalent: "")
                item.isEnabled = spec.enabled
                item.toolTip = spec.tooltip.isEmpty ? nil : spec.tooltip
                item.submenu = buildMenu(from: spec.children)
                menu.addItem(item)
            default:
                let (keyChar, modifiers) = parseKeyEquivalent(spec.key)
                let item = NSMenuItem(
                    title: spec.title,
                    action: #selector(handleMenuItem(_:)),
                    keyEquivalent: keyChar
                )
                item.keyEquivalentModifierMask = modifiers
                item.target = self
                item.isEnabled = spec.enabled
                item.state = spec.checked ? .on : .off
                item.toolTip = spec.tooltip.isEmpty ? nil : spec.tooltip
                item.representedObject = spec.payload.isEmpty ? spec.id : spec.payload
                menu.addItem(item)
            }
        }
        return menu
    }

    private func parseKeyEquivalent(_ raw: String) -> (String, NSEvent.ModifierFlags) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", []) }
        let parts = trimmed.split(separator: "+").map { String($0).trimmingCharacters(in: .whitespaces) }
        if parts.count == 1 {
            return (parts[0], [.command])
        }
        var mods: NSEvent.ModifierFlags = []
        for mod in parts.dropLast() {
            switch mod.lowercased() {
            case "cmd", "command": mods.insert(.command)
            case "opt", "option", "alt": mods.insert(.option)
            case "ctrl", "control": mods.insert(.control)
            case "shift": mods.insert(.shift)
            default: break
            }
        }
        return (parts.last ?? "", mods)
    }

    @objc private func handleMenuItem(_ sender: NSMenuItem) {
        let payload = sender.representedObject as? String ?? ""
        FaberAppleEvents.dispatch(route: actionRoute, payload: payload)
    }

    func menuWillOpen(_ menu: NSMenu) {
        FaberAppleEvents.dispatch(route: openRoute, payload: "")
    }
}
#endif

/// macOS menu bar (`NSStatusItem` + `NSMenu`) controller backing `apple:macos/menubar/*` routes.
public enum FaberAppleMenubar {
    #if os(macOS)
    @MainActor
    private static let controller = FaberAppleMenuController()
    #endif

    /// Parse a JSON array of menu item specifications. Returns `nil` if invalid JSON.
    public static func parseMenuItems(_ json: String) -> [FaberAppleMenuItemSpec]? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode([FaberAppleMenuItemSpec].self, from: data)
    }

    /// Create or update the menu bar status item button with an SF Symbol, title, and tooltip.
    public static func setButton(symbol: String, title: String = "", tooltip: String = "") {
        #if os(macOS)
        FaberAppleMain.async {
            controller.setButton(symbol: symbol, title: title, tooltip: tooltip)
        }
        #else
        _ = (symbol, title, tooltip)
        #endif
    }

    /// Replace the status item's menu from a JSON array of `FaberAppleMenuItemSpec`.
    /// Clicking an item dispatches its `payload` (or `id`) to `actionRoute`; opening dispatches to `openRoute`.
    @discardableResult
    public static func setMenu(
        itemsJSON: String,
        actionRoute: String,
        openRoute: String = ""
    ) -> Bool {
        guard let items = parseMenuItems(itemsJSON) else { return false }
        #if os(macOS)
        FaberAppleMain.async {
            controller.setMenu(items: items, actionRoute: actionRoute, openRoute: openRoute)
        }
        return true
        #else
        _ = (items, actionRoute, openRoute)
        return false
        #endif
    }

    /// Remove the menu bar status item if present.
    public static func remove() {
        #if os(macOS)
        FaberAppleMain.async {
            controller.remove()
        }
        #endif
    }
}
