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
private enum _FaberNoOpener {}

open class FaberAppleHost: @unchecked Sendable {
    public let defaults: FaberAppleDefaults
    public let logSubsystem: String
    public let logCategory: String
    public let biometricsContextFactory: FaberAppleBiometricsContextFactory
    private let biometricsCoordinator: FaberAppleBiometricsCoordinator

    public init(
        defaultsSuiteName: String? = nil,
        logSubsystem: String = "org.faberlang.apple",
        logCategory: String = "faber",
        biometricsContextFactory: FaberAppleBiometricsContextFactory? = nil
    ) {
        let factory = biometricsContextFactory ?? FaberAppleBiometrics.defaultContextFactory
        self.defaults = FaberAppleDefaults(suiteName: defaultsSuiteName)
        self.logSubsystem = logSubsystem
        self.logCategory = logCategory
        self.biometricsContextFactory = factory
        self.biometricsCoordinator = FaberAppleBiometricsCoordinator(contextFactory: factory)
    }

    deinit {
        biometricsCoordinator.reset()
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

    open func apple_os_now_ms() throws -> Int {
        FaberAppleOS.nowMs()
    }

    open func apple_macos_power_source() throws -> String {
        FaberAppleOS.powerSource()
    }

    open func apple_macos_power_mode() throws -> String {
        FaberAppleOS.powerMode()
    }

    open func apple_os_thermal_state() throws -> String {
        FaberAppleOS.thermalState()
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

    open func apple_fs_read_text_checked(_ path: String) throws -> String {
        FaberAppleFS.readTextChecked(path)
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

    open func apple_fs_app_support_dir() throws -> String {
        FaberAppleFS.appSupportDir()
    }

    open func apple_fs_list_dir(_ path: String) throws -> String {
        FaberAppleFS.listDir(path)
    }

    open func apple_fs_is_dir(_ path: String) throws -> Bool {
        FaberAppleFS.isDir(path)
    }

    open func apple_fs_mkdir_all(_ path: String) throws -> Bool {
        FaberAppleFS.mkdirAll(path)
    }

    open func apple_fs_remove(_ path: String) throws -> Bool {
        FaberAppleFS.remove(path)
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

    // MARK: - apple:keychain/*

    /// Legacy synchronous Keychain read (`apple:keychain/get`).
    ///
    /// Deprecated for blocking UI / main-actor use: prefer `apple:keychain/get_checked`
    /// (`apple_keychain_get_checked(_:)`) so the UI never blocks and empty values, absence,
    /// and errors remain distinct. Preserved for source compatibility.
    open func apple_keychain_get(_ args: [String]) throws -> String {
        guard args.count >= 2 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:keychain/get expects [service, account]"
            )
        }
        return FaberAppleKeychain.getLegacySync(service: args[0], account: args[1])
    }

    open func apple_keychain_get_checked(_ args: [String]) throws -> Bool {
        guard args.count >= 4 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:keychain/get_checked expects [id, service, account, callbackRoute]"
            )
        }
        return FaberAppleKeychain.getChecked(
            id: args[0],
            service: args[1],
            account: args[2],
            callbackRoute: args[3]
        )
    }

    open func apple_keychain_set(_ args: [String]) throws -> Bool {
        guard args.count >= 3 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:keychain/set expects [service, account, secret]"
            )
        }
        return FaberAppleKeychain.set(service: args[0], account: args[1], secret: args[2])
    }

    open func apple_keychain_delete(_ args: [String]) throws -> Bool {
        guard args.count >= 2 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:keychain/delete expects [service, account]"
            )
        }
        return FaberAppleKeychain.delete(service: args[0], account: args[1])
    }

    /// Legacy synchronous Keychain existence check (`apple:keychain/exists`).
    ///
    /// Deprecated for blocking UI / main-actor use: prefer `apple:keychain/exists_checked`
    /// (`apple_keychain_exists_checked(_:)`) so the UI never blocks and absence and errors
    /// remain distinct. Preserved for source compatibility.
    open func apple_keychain_exists(_ args: [String]) throws -> Bool {
        guard args.count >= 2 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:keychain/exists expects [service, account]"
            )
        }
        return FaberAppleKeychain.existsLegacySync(service: args[0], account: args[1])
    }

    open func apple_keychain_exists_checked(_ args: [String]) throws -> Bool {
        guard args.count >= 4 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:keychain/exists_checked expects [id, service, account, callbackRoute]"
            )
        }
        return FaberAppleKeychain.existsChecked(
            id: args[0],
            service: args[1],
            account: args[2],
            callbackRoute: args[3]
        )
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

    open func apple_url_subscribe_inbound(_ args: [String]) throws -> Bool {
        guard args.count >= 2 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:url/subscribe_inbound expects [name, callbackRoute]"
            )
        }
        return FaberAppleURL.subscribeInbound(name: args[0], callbackRoute: args[1])
    }

    open func apple_url_unsubscribe_inbound(_ name: String) throws -> Bool {
        FaberAppleURL.unsubscribeInbound(name: name)
    }

    // MARK: - apple:json/*

    open func apple_json_has(_ args: [String]) throws -> Bool {
        guard args.count >= 2 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:json/has expects [jsonStr, dotPath]"
            )
        }
        return FaberAppleJSON.has(json: args[0], path: args[1])
    }

    open func apple_json_get(_ args: [String]) throws -> String {
        guard args.count >= 2 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:json/get expects [jsonStr, dotPath]"
            )
        }
        return FaberAppleJSON.get(json: args[0], path: args[1])
    }

    open func apple_json_len(_ args: [String]) throws -> Int {
        guard args.count >= 2 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:json/len expects [jsonStr, dotPath]"
            )
        }
        return FaberAppleJSON.len(json: args[0], path: args[1])
    }

    open func apple_json_raw(_ args: [String]) throws -> String {
        guard args.count >= 2 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:json/raw expects [jsonStr, dotPath]"
            )
        }
        return FaberAppleJSON.raw(json: args[0], path: args[1])
    }

    open func apple_json_quote(_ text: String) throws -> String {
        FaberAppleJSON.quote(text)
    }

    open func apple_json_batch(_ args: [String]) throws -> [String] {
        guard let json = args.first, (args.count - 1) % 2 == 0 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:json/batch expects [jsonStr, op, dotPath, ...]"
            )
        }
        var queries: [FaberAppleJSON.Query] = []
        queries.reserveCapacity((args.count - 1) / 2)
        var i = 1
        while i < args.count {
            let opRaw = args[i]
            let path = args[i + 1]
            i += 2
            guard let op = FaberAppleJSON.QueryOp(rawValue: opRaw) else {
                throw FaberSermoFault(
                    kind: "invalid_argument",
                    message: "apple:json/batch received unknown op '\(opRaw)' (expected has, get, len, or raw)"
                )
            }
            queries.append(FaberAppleJSON.Query(op: op, path: path))
        }
        return FaberAppleJSON.batch(json: json, queries: queries)
    }

    // MARK: - apple:http/*

    open func apple_http_request(_ args: [String]) throws -> Bool {
        guard args.count >= 7 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:http/request expects [id, method, url, headersJson, body, timeoutMs, callbackRoute]"
            )
        }
        let timeoutMs = Int(args[5]) ?? 30_000
        return FaberAppleHTTP.request(
            id: args[0],
            method: args[1],
            url: args[2],
            headersJSON: args[3],
            body: args[4],
            timeoutMs: timeoutMs,
            callbackRoute: args[6]
        )
    }

    open func apple_http_cancel(_ id: String) throws -> Bool {
        FaberAppleHTTP.cancel(id: id)
    }

    // MARK: - apple:ws/*

    open func apple_ws_connect(_ args: [String]) throws -> Bool {
        guard args.count >= 5 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:ws/connect expects [id, url, headersJson, messageRoute, stateRoute]"
            )
        }
        return FaberAppleWebSocket.connect(
            id: args[0],
            url: args[1],
            headersJSON: args[2],
            messageRoute: args[3],
            stateRoute: args[4]
        )
    }

    open func apple_ws_send(_ args: [String]) throws -> Bool {
        guard args.count >= 2 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:ws/send expects [id, text]"
            )
        }
        return FaberAppleWebSocket.send(id: args[0], text: args[1])
    }

    open func apple_ws_ping(_ id: String) throws -> Bool {
        FaberAppleWebSocket.ping(id: id)
    }

    open func apple_ws_close(_ args: [String]) throws -> Bool {
        guard args.count >= 1 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:ws/close expects [id, code?, reason?]"
            )
        }
        let code = args.count > 1 ? (Int(args[1]) ?? 1000) : 1000
        let reason = args.count > 2 ? args[2] : ""
        return FaberAppleWebSocket.close(id: args[0], code: code, reason: reason)
    }

    open func apple_ws_state(_ id: String) throws -> String {
        FaberAppleWebSocket.state(id: id)
    }

    // MARK: - apple:net/*

    open func apple_net_subscribe(_ args: [String]) throws -> Bool {
        guard args.count >= 2 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:net/subscribe expects [name, callbackRoute]"
            )
        }
        return FaberAppleNet.subscribe(name: args[0], callbackRoute: args[1])
    }

    open func apple_net_unsubscribe(_ name: String) throws -> Bool {
        FaberAppleNet.unsubscribe(name: name)
    }

    open func apple_net_current() throws -> String {
        FaberAppleNet.currentJSON()
    }

    // MARK: - apple:app/*

    open func apple_app_run(_ args: [String]) throws {
        let policy = args.count > 0 && !args[0].isEmpty ? args[0] : "accessory"
        let launchRoute = args.count > 1 ? args[1] : ""
        let terminateRoute = args.count > 2 ? args[2] : ""
        FaberAppleApp.run(
            policy: policy,
            launchRoute: launchRoute,
            terminateRoute: terminateRoute
        )
    }

    open func apple_app_set_policy(_ policy: String) throws {
        FaberAppleApp.setPolicy(policy)
    }

    open func apple_app_activate() throws {
        FaberAppleApp.activate()
    }

    open func apple_app_quit() throws {
        FaberAppleApp.quit()
    }

    open func apple_app_start_timer(_ args: [String]) throws {
        guard args.count >= 4, let intervalMs = Int(args[1]) else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:app/start_timer expects [name, intervalMs, repeats, callbackRoute]"
            )
        }
        let lowered = args[2].lowercased()
        let repeats = lowered == "true" || lowered == "1" || lowered == "yes"
        FaberAppleApp.startTimer(
            name: args[0],
            intervalMs: intervalMs,
            repeats: repeats,
            callbackRoute: args[3]
        )
    }

    open func apple_app_stop_timer(_ name: String) throws {
        FaberAppleApp.stopTimer(name: name)
    }

    open func apple_app_launch_at_login_status() throws -> String {
        FaberAppleApp.launchAtLoginStatus()
    }

    open func apple_app_set_launch_at_login(_ enabled: Bool) throws -> Bool {
        FaberAppleApp.setLaunchAtLogin(enabled)
    }

    open func apple_app_notify_ui(_ topic: String) throws {
        FaberAppleApp.notifyUI(topic: topic)
    }

    open func apple_app_subscribe_lifecycle(_ args: [String]) throws -> Bool {
        guard args.count >= 2 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:app/subscribe_lifecycle expects [name, callbackRoute]"
            )
        }
        return FaberAppleApp.subscribeLifecycle(name: args[0], callbackRoute: args[1])
    }

    open func apple_app_unsubscribe_lifecycle(_ name: String) throws -> Bool {
        FaberAppleApp.unsubscribeLifecycle(name: name)
    }

    // MARK: - apple:notify/*

    open func apple_notify_request_auth(_ callbackRoute: String) throws {
        FaberAppleNotify.requestAuthorization(callbackRoute: callbackRoute)
    }

    @discardableResult
    open func apple_notify_get_status(_ callbackRoute: String) throws -> Bool {
        FaberAppleNotify.getStatus(callbackRoute: callbackRoute)
    }

    /// Legacy synchronous notification permission snapshot (`apple:notify/is_allowed`).
    ///
    /// Deprecated: returns a nonblocking cached snapshot (`false` on cold start) and never
    /// queries `UNUserNotificationCenter` or prompts. Prefer `apple:notify/get_status`
    /// (`apple_notify_get_status(_:)`) to refresh authorization state asynchronously.
    /// Preserved for source compatibility.
    open func apple_notify_is_allowed() throws -> Bool {
        FaberAppleNotify.isAllowedSnapshot()
    }

    open func apple_notify_post(_ args: [String]) throws -> Bool {
        guard args.count >= 3 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:notify/post expects [id, title, body, payload?, actionRoute?]"
            )
        }
        let payload = args.count > 3 ? args[3] : ""
        let actionRoute = args.count > 4 ? args[4] : ""
        return FaberAppleNotify.post(
            id: args[0],
            title: args[1],
            body: args[2],
            payload: payload,
            actionRoute: actionRoute
        )
    }

    open func apple_notify_remove(_ id: String) throws {
        FaberAppleNotify.remove(id: id)
    }

    // MARK: - apple:macos/menubar/*

    open func apple_macos_menubar_set_button(_ args: [String]) throws {
        let symbol = args.count > 0 ? args[0] : ""
        let title = args.count > 1 ? args[1] : ""
        let tooltip = args.count > 2 ? args[2] : ""
        FaberAppleMenubar.setButton(symbol: symbol, title: title, tooltip: tooltip)
    }

    open func apple_macos_menubar_set_menu(_ args: [String]) throws -> Bool {
        guard args.count >= 2 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:macos/menubar/set_menu expects [itemsJson, actionRoute, openRoute?]"
            )
        }
        let openRoute = args.count > 2 ? args[2] : ""
        return FaberAppleMenubar.setMenu(
            itemsJSON: args[0],
            actionRoute: args[1],
            openRoute: openRoute
        )
    }

    open func apple_macos_menubar_remove() throws {
        FaberAppleMenubar.remove()
    }

    // MARK: - apple:macos/window/*

    open func apple_macos_window_open(_ args: [String]) throws -> Bool {
        guard args.count >= 7,
              let width = Double(args[2]),
              let height = Double(args[3])
        else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:macos/window/open expects [id, title, width, height, style, mode, content, closeRoute?, actionRoute?]"
            )
        }
        let closeRoute = args.count > 7 ? args[7] : ""
        let actionRoute = args.count > 8 ? args[8] : ""
        return FaberAppleWindow.open(
            id: args[0],
            title: args[1],
            width: width,
            height: height,
            style: args[4],
            mode: args[5],
            content: args[6],
            closeRoute: closeRoute,
            actionRoute: actionRoute
        )
    }

    open func apple_macos_window_set_content(_ args: [String]) throws -> Bool {
        guard args.count >= 3 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:macos/window/set_content expects [id, mode, content]"
            )
        }
        return FaberAppleWindow.setContent(id: args[0], mode: args[1], content: args[2])
    }

    open func apple_macos_window_set_title(_ args: [String]) throws -> Bool {
        guard args.count >= 2 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:macos/window/set_title expects [id, title]"
            )
        }
        return FaberAppleWindow.setTitle(id: args[0], title: args[1])
    }

    open func apple_macos_window_set_frame(_ args: [String]) throws -> Bool {
        guard args.count >= 5,
              let x = Double(args[1]),
              let y = Double(args[2]),
              let width = Double(args[3]),
              let height = Double(args[4])
        else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:macos/window/set_frame expects [id, x, y, width, height]"
            )
        }
        return FaberAppleWindow.setFrame(id: args[0], x: x, y: y, width: width, height: height)
    }

    open func apple_macos_window_show(_ id: String) throws -> Bool {
        FaberAppleWindow.show(id: id)
    }

    open func apple_macos_window_hide(_ id: String) throws -> Bool {
        FaberAppleWindow.hide(id: id)
    }

    open func apple_macos_window_close(_ id: String) throws -> Bool {
        FaberAppleWindow.close(id: id)
    }

    open func apple_macos_window_is_visible(_ id: String) throws -> Bool {
        FaberAppleWindow.isVisible(id: id)
    }

    // MARK: - apple:macos/hotkey/*

    open func apple_macos_hotkey_register(_ args: [String]) throws -> Bool {
        guard args.count >= 3 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:macos/hotkey/register expects [id, shortcut, callbackRoute]"
            )
        }
        return FaberAppleHotkey.register(id: args[0], shortcut: args[1], callbackRoute: args[2])
    }

    open func apple_macos_hotkey_unregister(_ id: String) throws -> Bool {
        FaberAppleHotkey.unregister(id: id)
    }

    open func apple_macos_hotkey_unregister_all() throws {
        FaberAppleHotkey.unregisterAll()
    }

    open func apple_macos_hotkey_list() throws -> String {
        FaberAppleHotkey.listJSON()
    }

    open func apple_macos_hotkey_modifier_flags() throws -> Int {
        FaberAppleHotkey.modifierFlags()
    }

    // MARK: - apple:macos/accessibility/* & apple:macos/windows/*

    open func apple_macos_accessibility_is_trusted() throws -> Bool {
        FaberAppleWindows.isAccessibilityTrusted()
    }

    open func apple_macos_accessibility_request_trust() throws -> Bool {
        FaberAppleWindows.requestAccessibilityTrust()
    }

    open func apple_macos_windows_screens() throws -> String {
        FaberAppleWindows.screensJSON()
    }

    open func apple_macos_windows_focused() throws -> String {
        FaberAppleWindows.focusedWindowJSON()
    }

    open func apple_macos_windows_list() throws -> String {
        FaberAppleWindows.listWindowsJSON()
    }

    open func apple_macos_windows_set_frame(_ args: [String]) throws -> Bool {
        guard args.count >= 6,
              let pid = Int(args[0]),
              let windowIndex = Int(args[1]),
              let x = Double(args[2]),
              let y = Double(args[3]),
              let width = Double(args[4]),
              let height = Double(args[5])
        else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:macos/windows/set_frame expects [pid, windowIndex, x, y, width, height]"
            )
        }
        return FaberAppleWindows.setWindowFrame(
            pid: pid,
            windowIndex: windowIndex,
            x: x,
            y: y,
            width: width,
            height: height
        )
    }

    open func apple_macos_windows_set_focused_frame(_ args: [String]) throws -> Bool {
        guard args.count >= 4,
              let x = Double(args[0]),
              let y = Double(args[1]),
              let width = Double(args[2]),
              let height = Double(args[3])
        else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:macos/windows/set_focused_frame expects [x, y, width, height]"
            )
        }
        return FaberAppleWindows.setFocusedWindowFrame(x: x, y: y, width: width, height: height)
    }

    open func apple_macos_windows_focus(_ args: [String]) throws -> Bool {
        guard args.count >= 2,
              let pid = Int(args[0]),
              let windowIndex = Int(args[1])
        else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:macos/windows/focus expects [pid, windowIndex]"
            )
        }
        return FaberAppleWindows.focusWindow(pid: pid, windowIndex: windowIndex)
    }

    // MARK: - apple:macos/process/*

    open func apple_macos_process_spawn(_ args: [String]) throws -> Bool {
        guard args.count >= 8 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:macos/process/spawn expects [id, executable, argsJson, cwd, envJson, stdoutRoute, stderrRoute, exitRoute]"
            )
        }
        return FaberAppleProcess.spawn(
            id: args[0],
            executable: args[1],
            argsJSON: args[2],
            cwd: args[3],
            envJSON: args[4],
            stdoutRoute: args[5],
            stderrRoute: args[6],
            exitRoute: args[7]
        )
    }

    open func apple_macos_process_write_stdin(_ args: [String]) throws -> Bool {
        guard args.count >= 2 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:macos/process/write_stdin expects [id, text]"
            )
        }
        return FaberAppleProcess.writeStdin(id: args[0], text: args[1])
    }

    open func apple_macos_process_close_stdin(_ id: String) throws -> Bool {
        FaberAppleProcess.closeStdin(id: id)
    }

    open func apple_macos_process_signal(_ args: [String]) throws -> Bool {
        guard args.count >= 2 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:macos/process/signal expects [id, signalName]"
            )
        }
        return FaberAppleProcess.signal(id: args[0], signalName: args[1])
    }

    open func apple_macos_process_is_running(_ id: String) throws -> Bool {
        FaberAppleProcess.isRunning(id: id)
    }

    open func apple_macos_process_list() throws -> String {
        FaberAppleProcess.listJSON()
    }

    // MARK: - apple:ios/*

    open func apple_ios_share(_ args: [String]) throws -> String {
        guard args.count == 5 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:ios/share expects [id, sceneId, text, url, callbackRoute]"
            )
        }
        return FaberAppleShare.present(
            id: args[0],
            sceneID: args[1],
            text: args[2],
            url: args[3],
            callbackRoute: args[4]
        )
    }

    open func apple_ios_haptics_selection() throws -> String {
        FaberAppleHaptics.selection()
    }

    open func apple_ios_haptics_impact(_ style: String) throws -> String {
        FaberAppleHaptics.impact(style)
    }

    open func apple_ios_haptics_notification(_ kind: String) throws -> String {
        FaberAppleHaptics.notification(kind)
    }

    // MARK: - apple:ios/biometrics/*

    open func apple_ios_biometrics_availability() throws -> String {
        FaberAppleBiometrics.availabilityJSON(contextFactory: biometricsContextFactory)
    }

    open func apple_ios_biometrics_authenticate(_ args: [String]) throws -> String {
        guard args.count == 3 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:ios/biometrics/authenticate expects [id, reason, callbackRoute]"
            )
        }
        return biometricsCoordinator.authenticate(
            id: args[0],
            reason: args[1],
            callbackRoute: args[2]
        ).wireValue
    }

    open func apple_ios_biometrics_cancel(_ id: String) throws -> Bool {
        biometricsCoordinator.cancel(id: id)
    }

    /// Invalidate and release all active biometric contexts and suppress queued late callbacks for this host.
    public func resetPendingBiometricAuthentications() {
        biometricsCoordinator.reset()
    }

    open func apple_ios_web_auth_start(_ args: [String]) throws -> String {
        guard args.count == 6 else {
            throw FaberSermoFault(
                kind: "invalid_argument",
                message: "apple:ios/web_auth/start expects [id, sceneId, url, callbackDestination, prefersEphemeral, callbackRoute]"
            )
        }
        return FaberAppleWebAuth.start(
            id: args[0],
            sceneID: args[1],
            url: args[2],
            callbackDestination: args[3],
            prefersEphemeral: args[4],
            callbackRoute: args[5]
        )
    }

    open func apple_ios_web_auth_cancel(_ id: String) throws -> String {
        FaberAppleWebAuth.cancel(id: id)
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
        case "apple:os/now_ms":
            return try apple_os_now_ms()
        case "apple:macos/power/source":
            return try apple_macos_power_source()
        case "apple:macos/power/mode":
            return try apple_macos_power_mode()
        case "apple:os/thermal_state":
            return try apple_os_thermal_state()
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
        case "apple:fs/read_text_checked":
            let path: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_fs_read_text_checked(path)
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
        case "apple:fs/app_support_dir":
            return try apple_fs_app_support_dir()
        case "apple:fs/list_dir":
            let path: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_fs_list_dir(path)
        case "apple:fs/is_dir":
            let path: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_fs_is_dir(path)
        case "apple:fs/mkdir_all":
            let path: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_fs_mkdir_all(path)
        case "apple:fs/remove":
            let path: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_fs_remove(path)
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
        case "apple:keychain/get":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_keychain_get(args)
        case "apple:keychain/get_checked":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_keychain_get_checked(args)
        case "apple:keychain/set":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_keychain_set(args)
        case "apple:keychain/delete":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_keychain_delete(args)
        case "apple:keychain/exists":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_keychain_exists(args)
        case "apple:keychain/exists_checked":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_keychain_exists_checked(args)
        case "apple:clipboard/get_text":
            return try apple_clipboard_get_text()
        case "apple:clipboard/set_text":
            let text: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            try apple_clipboard_set_text(text)
            return nil
        case "apple:url/open":
            let raw: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_url_open(raw)
        case "apple:url/subscribe_inbound":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_url_subscribe_inbound(args)
        case "apple:url/unsubscribe_inbound":
            let name: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_url_unsubscribe_inbound(name)
        case "apple:json/has":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_json_has(args)
        case "apple:json/get":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_json_get(args)
        case "apple:json/len":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_json_len(args)
        case "apple:json/raw":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_json_raw(args)
        case "apple:json/quote":
            let text: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_json_quote(text)
        case "apple:json/batch":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_json_batch(args)
        case "apple:http/request":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_http_request(args)
        case "apple:http/cancel":
            let id: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_http_cancel(id)
        case "apple:ws/connect":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_ws_connect(args)
        case "apple:ws/send":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_ws_send(args)
        case "apple:ws/ping":
            let id: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_ws_ping(id)
        case "apple:ws/close":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_ws_close(args)
        case "apple:ws/state":
            let id: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_ws_state(id)
        case "apple:net/subscribe":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_net_subscribe(args)
        case "apple:net/unsubscribe":
            let name: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_net_unsubscribe(name)
        case "apple:net/current":
            return try apple_net_current()
        case "apple:app/run":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            try apple_app_run(args)
            return nil
        case "apple:app/set_policy":
            let policy: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            try apple_app_set_policy(policy)
            return nil
        case "apple:app/activate":
            try apple_app_activate()
            return nil
        case "apple:app/quit":
            try apple_app_quit()
            return nil
        case "apple:app/start_timer":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            try apple_app_start_timer(args)
            return nil
        case "apple:app/stop_timer":
            let name: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            try apple_app_stop_timer(name)
            return nil
        case "apple:app/launch_at_login_status":
            return try apple_app_launch_at_login_status()
        case "apple:app/set_launch_at_login":
            let enabled: Bool = try FaberSermo.decodeOpener(opener, as: Bool.self, route: route)
            return try apple_app_set_launch_at_login(enabled)
        case "apple:app/notify_ui":
            let topic: String = try FaberSermo.decodeOptionalOpener(opener, as: String.self, route: route) ?? ""
            try apple_app_notify_ui(topic)
            return nil
        case "apple:app/subscribe_lifecycle":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_app_subscribe_lifecycle(args)
        case "apple:app/unsubscribe_lifecycle":
            let name: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_app_unsubscribe_lifecycle(name)
        case "apple:notify/request_auth":
            let cb: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            try apple_notify_request_auth(cb)
            return nil
        case "apple:notify/get_status":
            let cb: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_notify_get_status(cb)
        case "apple:notify/is_allowed":
            return try apple_notify_is_allowed()
        case "apple:notify/post":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_notify_post(args)
        case "apple:notify/remove":
            let id: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            try apple_notify_remove(id)
            return nil
        case "apple:macos/menubar/set_button":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            try apple_macos_menubar_set_button(args)
            return nil
        case "apple:macos/menubar/set_menu":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_macos_menubar_set_menu(args)
        case "apple:macos/menubar/remove":
            try apple_macos_menubar_remove()
            return nil
        case "apple:macos/window/open":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_macos_window_open(args)
        case "apple:macos/window/set_content":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_macos_window_set_content(args)
        case "apple:macos/window/set_title":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_macos_window_set_title(args)
        case "apple:macos/window/set_frame":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_macos_window_set_frame(args)
        case "apple:macos/window/show":
            let id: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_macos_window_show(id)
        case "apple:macos/window/hide":
            let id: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_macos_window_hide(id)
        case "apple:macos/window/close":
            let id: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_macos_window_close(id)
        case "apple:macos/window/is_visible":
            let id: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_macos_window_is_visible(id)
        case "apple:macos/hotkey/register":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_macos_hotkey_register(args)
        case "apple:macos/hotkey/unregister":
            let id: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_macos_hotkey_unregister(id)
        case "apple:macos/hotkey/unregister_all":
            try apple_macos_hotkey_unregister_all()
            return nil
        case "apple:macos/hotkey/list":
            return try apple_macos_hotkey_list()
        case "apple:macos/hotkey/modifier_flags":
            return try apple_macos_hotkey_modifier_flags()
        case "apple:macos/accessibility/is_trusted":
            return try apple_macos_accessibility_is_trusted()
        case "apple:macos/accessibility/request_trust":
            return try apple_macos_accessibility_request_trust()
        case "apple:macos/windows/screens":
            return try apple_macos_windows_screens()
        case "apple:macos/windows/focused":
            return try apple_macos_windows_focused()
        case "apple:macos/windows/list":
            return try apple_macos_windows_list()
        case "apple:macos/windows/set_frame":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_macos_windows_set_frame(args)
        case "apple:macos/windows/set_focused_frame":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_macos_windows_set_focused_frame(args)
        case "apple:macos/windows/focus":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_macos_windows_focus(args)
        case "apple:macos/process/spawn":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_macos_process_spawn(args)
        case "apple:macos/process/write_stdin":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_macos_process_write_stdin(args)
        case "apple:macos/process/close_stdin":
            let id: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_macos_process_close_stdin(id)
        case "apple:macos/process/signal":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_macos_process_signal(args)
        case "apple:macos/process/is_running":
            let id: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_macos_process_is_running(id)
        case "apple:macos/process/list":
            return try apple_macos_process_list()
        case "apple:ios/share":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_ios_share(args)
        case "apple:ios/haptics/selection":
            return try apple_ios_haptics_selection()
        case "apple:ios/haptics/impact":
            let style: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_ios_haptics_impact(style)
        case "apple:ios/haptics/notification":
            let kind: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_ios_haptics_notification(kind)
        case "apple:ios/biometrics/availability":
            let _: _FaberNoOpener? = try FaberSermo.decodeOptionalOpener(
                opener,
                as: _FaberNoOpener.self,
                route: route
            )
            return try apple_ios_biometrics_availability()
        case "apple:ios/biometrics/authenticate":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_ios_biometrics_authenticate(args)
        case "apple:ios/biometrics/cancel":
            let id: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_ios_biometrics_cancel(id)
        case "apple:ios/web_auth/start":
            let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: route)
            return try apple_ios_web_auth_start(args)
        case "apple:ios/web_auth/cancel":
            let id: String = try FaberSermo.decodeOpener(opener, as: String.self, route: route)
            return try apple_ios_web_auth_cancel(id)
        default:
            throw FaberSermoFault(kind: "unavailable", message: "unsupported ad route: \(route)")
        }
    }
}
