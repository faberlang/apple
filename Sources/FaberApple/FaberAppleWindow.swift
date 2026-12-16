import Foundation
#if os(macOS)
import AppKit
import WebKit
#endif

#if os(macOS)
@MainActor
private final class FaberWindowScriptBridge: NSObject, WKScriptMessageHandler {
    var actionRoute: String

    init(actionRoute: String) {
        self.actionRoute = actionRoute
        super.init()
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        let payload: String
        if let str = message.body as? String {
            payload = str
        } else if JSONSerialization.isValidJSONObject(message.body),
                  let data = try? JSONSerialization.data(withJSONObject: message.body),
                  let json = String(data: data, encoding: .utf8)
        {
            payload = json
        } else {
            payload = String(describing: message.body)
        }
        FaberAppleEvents.dispatch(route: actionRoute, payload: payload)
    }
}

@MainActor
private final class FaberWindowEntry: NSObject, NSWindowDelegate {
    let id: String
    let window: NSWindow
    let style: String
    var closeRoute: String
    var actionRoute: String
    var webView: WKWebView?
    var textView: NSTextView?
    var scriptBridge: FaberWindowScriptBridge?
    var onClosed: ((String) -> Void)?

    init(
        id: String,
        window: NSWindow,
        style: String,
        closeRoute: String,
        actionRoute: String
    ) {
        self.id = id
        self.window = window
        self.style = style
        self.closeRoute = closeRoute
        self.actionRoute = actionRoute
        super.init()
        window.delegate = self
    }

    func applyContent(mode: String, content: String) {
        if mode.lowercased() == "html" {
            let web: WKWebView
            if let existing = webView {
                web = existing
            } else {
                let config = WKWebViewConfiguration()
                let bridge = FaberWindowScriptBridge(actionRoute: actionRoute)
                config.userContentController.add(bridge, name: "faber")
                let created = WKWebView(frame: window.contentView?.bounds ?? .zero, configuration: config)
                created.autoresizingMask = [.width, .height]
                if style == "hud" {
                    created.setValue(false, forKey: "drawsBackground")
                }
                window.contentView = created
                webView = created
                textView = nil
                scriptBridge = bridge
                web = created
            }
            scriptBridge?.actionRoute = actionRoute
            web.loadHTMLString(content, baseURL: nil)
        } else {
            let tv: NSTextView
            if let existing = textView {
                tv = existing
            } else {
                let bounds = window.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 400, height: 240)
                let scroll = NSScrollView(frame: bounds)
                scroll.autoresizingMask = [.width, .height]
                scroll.hasVerticalScroller = true
                scroll.drawsBackground = style != "hud"
                let created = NSTextView(frame: bounds)
                created.isEditable = false
                created.isSelectable = true
                created.drawsBackground = style != "hud"
                created.font = NSFont.systemFont(ofSize: 13)
                created.textContainerInset = NSSize(width: 14, height: 14)
                created.autoresizingMask = [.width]
                scroll.documentView = created
                if style == "hud" {
                    let effect = NSVisualEffectView(frame: bounds)
                    effect.material = .hudWindow
                    effect.state = .active
                    effect.blendingMode = .behindWindow
                    effect.autoresizingMask = [.width, .height]
                    effect.addSubview(scroll)
                    window.contentView = effect
                } else {
                    window.contentView = scroll
                }
                textView = created
                webView = nil
                scriptBridge = nil
                tv = created
            }
            tv.string = content
        }
    }

    func windowWillClose(_ notification: Notification) {
        let route = closeRoute
        let windowId = id
        onClosed?(windowId)
        FaberAppleEvents.dispatch(route: route, payload: windowId)
    }
}

@MainActor
private final class FaberAppleWindowManager {
    private var windows: [String: FaberWindowEntry] = [:]

    func open(
        id: String,
        title: String,
        width: Double,
        height: Double,
        style: String,
        mode: String,
        content: String,
        closeRoute: String,
        actionRoute: String
    ) -> Bool {
        let key = id.isEmpty ? "main" : id
        if let existing = windows[key] {
            existing.window.title = title
            existing.closeRoute = closeRoute
            existing.actionRoute = actionRoute
            existing.applyContent(mode: mode, content: content)
            present(existing)
            return true
        }

        let rect = NSRect(x: 0, y: 0, width: max(120, width), height: max(60, height))
        let normalizedStyle = style.lowercased()
        let window: NSWindow
        switch normalizedStyle {
        case "hud":
            let panel = NSPanel(
                contentRect: rect,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .floating
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isMovableByWindowBackground = true
            window = panel
        case "floating":
            let panel = NSPanel(
                contentRect: rect,
                styleMask: [.titled, .closable, .resizable, .utilityWindow],
                backing: .buffered,
                defer: false
            )
            panel.level = .floating
            panel.isReleasedWhenClosed = false
            window = panel
        default:
            let standard = NSWindow(
                contentRect: rect,
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            standard.isReleasedWhenClosed = false
            window = standard
        }

        window.title = title
        window.center()

        let entry = FaberWindowEntry(
            id: key,
            window: window,
            style: normalizedStyle,
            closeRoute: closeRoute,
            actionRoute: actionRoute
        )
        entry.onClosed = { [weak self] closedId in
            self?.windows.removeValue(forKey: closedId)
        }
        entry.applyContent(mode: mode, content: content)
        windows[key] = entry
        present(entry)
        return true
    }

    private func present(_ entry: FaberWindowEntry) {
        if entry.style == "hud" {
            entry.window.orderFrontRegardless()
        } else {
            NSApplication.shared.activate(ignoringOtherApps: true)
            entry.window.makeKeyAndOrderFront(nil)
        }
    }

    func setContent(id: String, mode: String, content: String) -> Bool {
        guard let entry = windows[id] else { return false }
        entry.applyContent(mode: mode, content: content)
        return true
    }

    func setTitle(id: String, title: String) -> Bool {
        guard let entry = windows[id] else { return false }
        entry.window.title = title
        return true
    }

    func setFrame(id: String, x: Double, y: Double, width: Double, height: Double) -> Bool {
        guard let entry = windows[id] else { return false }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let cocoaY = primaryHeight > 0 ? (primaryHeight - y - height) : y
        entry.window.setFrame(
            NSRect(x: x, y: cocoaY, width: max(80, width), height: max(40, height)),
            display: true
        )
        return true
    }

    func show(id: String) -> Bool {
        guard let entry = windows[id] else { return false }
        present(entry)
        return true
    }

    func hide(id: String) -> Bool {
        guard let entry = windows[id] else { return false }
        entry.window.orderOut(nil)
        return true
    }

    func close(id: String) -> Bool {
        guard let entry = windows[id] else { return false }
        entry.window.close()
        return true
    }

    func isVisible(id: String) -> Bool {
        windows[id]?.window.isVisible ?? false
    }
}
#endif

/// macOS app windows and floating HUD panels (`NSWindow`/`NSPanel` + `WKWebView`) backing `apple:macos/window/*`.
///
/// HTML windows expose `window.webkit.messageHandlers.faber.postMessage(payload)` in JavaScript,
/// forwarding messages directly to the window's configured Faber `actionRoute` via `FaberSermo.answer`.
public enum FaberAppleWindow {
    #if os(macOS)
    @MainActor
    private static let manager = FaberAppleWindowManager()
    #endif

    /// Open (or update and bring forward) a native macOS window or floating HUD panel.
    ///
    /// - Parameters:
    ///   - id: Unique window identifier (e.g. `"settings"`, `"hud"`).
    ///   - title: Window title.
    ///   - width: Initial width in points.
    ///   - height: Initial height in points.
    ///   - style: `"standard"`, `"floating"`, or `"hud"`.
    ///   - mode: `"html"` (renders via `WKWebView` with JS->Faber bridge) or `"text"` (native `NSTextView`).
    ///   - content: Initial HTML or plain text body.
    ///   - closeRoute: Optional Faber route invoked with `id` when the window closes.
    ///   - actionRoute: Optional Faber route invoked with message payloads from `window.webkit.messageHandlers.faber.postMessage(...)`.
    @discardableResult
    public static func open(
        id: String,
        title: String,
        width: Double,
        height: Double,
        style: String = "standard",
        mode: String = "html",
        content: String = "",
        closeRoute: String = "",
        actionRoute: String = ""
    ) -> Bool {
        #if os(macOS)
        return FaberAppleMain.sync {
            manager.open(
                id: id,
                title: title,
                width: width,
                height: height,
                style: style,
                mode: mode,
                content: content,
                closeRoute: closeRoute,
                actionRoute: actionRoute
            )
        }
        #else
        _ = (id, title, width, height, style, mode, content, closeRoute, actionRoute)
        return false
        #endif
    }

    @discardableResult
    public static func setContent(id: String, mode: String, content: String) -> Bool {
        #if os(macOS)
        return FaberAppleMain.sync {
            manager.setContent(id: id, mode: mode, content: content)
        }
        #else
        _ = (id, mode, content)
        return false
        #endif
    }

    @discardableResult
    public static func setTitle(id: String, title: String) -> Bool {
        #if os(macOS)
        return FaberAppleMain.sync {
            manager.setTitle(id: id, title: title)
        }
        #else
        _ = (id, title)
        return false
        #endif
    }

    /// Move and resize an app window using top-left global screen coordinates.
    @discardableResult
    public static func setFrame(id: String, x: Double, y: Double, width: Double, height: Double) -> Bool {
        #if os(macOS)
        return FaberAppleMain.sync {
            manager.setFrame(id: id, x: x, y: y, width: width, height: height)
        }
        #else
        _ = (id, x, y, width, height)
        return false
        #endif
    }

    @discardableResult
    public static func show(id: String) -> Bool {
        #if os(macOS)
        return FaberAppleMain.sync { manager.show(id: id) }
        #else
        _ = id
        return false
        #endif
    }

    @discardableResult
    public static func hide(id: String) -> Bool {
        #if os(macOS)
        return FaberAppleMain.sync { manager.hide(id: id) }
        #else
        _ = id
        return false
        #endif
    }

    @discardableResult
    public static func close(id: String) -> Bool {
        #if os(macOS)
        return FaberAppleMain.sync { manager.close(id: id) }
        #else
        _ = id
        return false
        #endif
    }

    public static func isVisible(id: String) -> Bool {
        #if os(macOS)
        return FaberAppleMain.sync { manager.isVisible(id: id) }
        #else
        _ = id
        return false
        #endif
    }
}
