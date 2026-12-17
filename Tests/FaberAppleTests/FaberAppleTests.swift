import Foundation
import XCTest
import FaberApple
import FaberRuntime

final class FaberAppleTests: XCTestCase {
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        FaberSermo.reset()
        FaberAppleEvents.removeAllUIInvalidationObservers()
        suiteName = "org.faberlang.apple.tests.\(UUID().uuidString)"
    }

    override func tearDown() {
        FaberAppleEvents.removeAllUIInvalidationObservers()
        if let suiteName {
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }
        FaberSermo.reset()
        super.tearDown()
    }

    func testOSHelpers() {
        XCTAssertFalse(FaberAppleOS.homeDir().isEmpty)
        XCTAssertGreaterThan(FaberAppleOS.nowSecs(), 1_700_000_000)
        XCTAssertFalse(FaberAppleOS.deviceModel().isEmpty)
        #if os(macOS)
        XCTAssertEqual(FaberAppleOS.platform(), "macOS")
        #elseif os(iOS)
        XCTAssertEqual(FaberAppleOS.platform(), "iOS")
        #endif
        XCTAssertEqual(FaberAppleOS.env("FABER_APPLE_NONEXISTENT_TEST_VAR_999"), "")
    }

    func testFilesystemRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-apple-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let filePath = dir.appendingPathComponent("nested/hello.txt").path
        XCTAssertFalse(FaberAppleFS.exists(filePath))
        XCTAssertTrue(FaberAppleFS.writeText(path: filePath, content: "salve apple"))
        XCTAssertTrue(FaberAppleFS.exists(filePath))
        XCTAssertEqual(FaberAppleFS.readText(filePath), "salve apple")
        XCTAssertFalse(FaberAppleFS.documentsDir().isEmpty)
        XCTAssertFalse(FaberAppleFS.cachesDir().isEmpty)
    }

    func testDefaultsRoundTrip() {
        let defaults = FaberAppleDefaults(suiteName: suiteName)
        XCTAssertEqual(defaults.getString("greeting"), "")
        XCTAssertFalse(defaults.getBool("enabled"))
        XCTAssertEqual(defaults.getInt("count"), 0)

        defaults.setString("greeting", "ave")
        defaults.setBool("enabled", true)
        defaults.setInt("count", 42)

        XCTAssertEqual(defaults.getString("greeting"), "ave")
        XCTAssertTrue(defaults.getBool("enabled"))
        XCTAssertEqual(defaults.getInt("count"), 42)

        defaults.remove("greeting")
        XCTAssertEqual(defaults.getString("greeting"), "")
    }

    func testHostDynamicSermoDispatch() throws {
        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()

        let platform = try FaberSermo.open("@faberlang/apple:os/platform").readText()
        XCTAssertEqual(platform, FaberAppleOS.platform())

        let shorthandPlatform = try FaberSermo.open("apple:os/platform").readText()
        XCTAssertEqual(shorthandPlatform, FaberAppleOS.platform())

        let now = try FaberSermo.open("@faberlang/apple:os/now_secs").readInt()
        XCTAssertGreaterThan(now, 1_700_000_000)

        try FaberSermo.open("@faberlang/apple:defaults/set_string", opener: ["theme", "dark"]).readVoid()
        let theme = try FaberSermo.open("@faberlang/apple:defaults/get_string", opener: "theme").readText()
        XCTAssertEqual(theme, "dark")

        try FaberSermo.open("@faberlang/apple:defaults/set_int", opener: ["clicks", "7"]).readVoid()
        let clicks = try FaberSermo.open("@faberlang/apple:defaults/get_int", opener: "clicks").readInt()
        XCTAssertEqual(clicks, 7)

        try FaberSermo.open("@faberlang/apple:defaults/set_bool", opener: ["pro", "true"]).readVoid()
        let pro = try FaberSermo.open("@faberlang/apple:defaults/get_bool", opener: "pro").readBool()
        XCTAssertTrue(pro)
    }

    func testURLValidationRejectsInvalidURL() {
        XCTAssertFalse(FaberAppleURL.open("not a valid url without scheme"))
        XCTAssertFalse(FaberAppleURL.open(""))
    }

    func testTimerFiresBidirectionalCallbackRoute() throws {
        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()

        let fired = expectation(description: "timer invokes Faber answer route")
        final class PayloadBox: @unchecked Sendable {
            var value: String = ""
        }
        let box = PayloadBox()

        FaberSermo.registerRoute("@test/app:timer_tick") { opener in
            box.value = (opener as? String) ?? ""
            fired.fulfill()
            return nil
        }

        try FaberSermo.open(
            "@faberlang/apple:app/start_timer",
            opener: ["heartbeat", "20", "false", "@test/app:timer_tick"]
        ).readVoid()

        wait(for: [fired], timeout: 2.0)
        FaberAppleApp.stopAllTimers()
        XCTAssertEqual(box.value, "heartbeat")
    }

    func testLaunchAtLoginStatusRoute() throws {
        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()
        let status = try FaberSermo.open("@faberlang/apple:app/launch_at_login_status").readText()
        let valid: Set<String> = ["enabled", "not_registered", "requires_approval", "not_found", "unsupported", "unknown"]
        XCTAssertTrue(valid.contains(status), "unexpected status: \(status)")
    }

    func testNotifyUnbundledSafeFallbackAndAuthCallback() throws {
        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()

        let allowed = try FaberSermo.open("@faberlang/apple:notify/is_allowed").readBool()
        XCTAssertFalse(allowed)

        final class AuthBox: @unchecked Sendable {
            var result: String = ""
        }
        let box = AuthBox()
        FaberSermo.registerRoute("@test/app:notify_auth") { opener in
            box.result = (opener as? String) ?? ""
            return nil
        }
        try FaberSermo.open("@faberlang/apple:notify/request_auth", opener: "@test/app:notify_auth").readVoid()
        XCTAssertEqual(box.result, "false")
    }

    func testMenubarJSONParser() {
        let json = """
        [
          {"kind":"header","title":"Tiling"},
          {"kind":"item","id":"left","title":"Left Half","key":"cmd+ctrl+left","checked":true},
          {"kind":"separator"},
          {"kind":"submenu","title":"More","children":[{"kind":"item","id":"prefs","title":"Settings"}]}
        ]
        """
        let items = FaberAppleMenubar.parseMenuItems(json)
        XCTAssertEqual(items?.count, 4)
        XCTAssertEqual(items?[0].kind, "header")
        XCTAssertEqual(items?[1].id, "left")
        XCTAssertEqual(items?[1].checked, true)
        XCTAssertEqual(items?[2].kind, "separator")
        XCTAssertEqual(items?[3].children.count, 1)
        XCTAssertEqual(items?[3].children[0].id, "prefs")
        XCTAssertNil(FaberAppleMenubar.parseMenuItems("not json"))
    }

    func testHotkeyShortcutParserAndSermoRoutes() throws {
        let left = FaberAppleHotkey.parseShortcut("cmd+ctrl+left")
        XCTAssertEqual(
            left,
            FaberAppleShortcut(
                keyCode: 123,
                carbonModifiers: FaberAppleHotkey.cmdMask | FaberAppleHotkey.controlMask
            )
        )

        let num = FaberAppleHotkey.parseShortcut("Option + Shift + 1")
        XCTAssertEqual(
            num,
            FaberAppleShortcut(
                keyCode: 18,
                carbonModifiers: FaberAppleHotkey.optionMask | FaberAppleHotkey.shiftMask
            )
        )

        let raw = FaberAppleHotkey.parseShortcut("cmd+key:36")
        XCTAssertEqual(
            raw,
            FaberAppleShortcut(keyCode: 36, carbonModifiers: FaberAppleHotkey.cmdMask)
        )

        XCTAssertNil(FaberAppleHotkey.parseShortcut(""))
        XCTAssertNil(FaberAppleHotkey.parseShortcut("cmd+shift"))
        XCTAssertNil(FaberAppleHotkey.parseShortcut("cmd+unknownkey"))
        XCTAssertNil(FaberAppleHotkey.parseShortcut("a+b"))

        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()
        let listed = try FaberSermo.open("@faberlang/apple:macos/hotkey/list").readText()
        XCTAssertEqual(listed, "[]")
        _ = try FaberSermo.open("@faberlang/apple:macos/hotkey/modifier_flags").readInt()
    }

    func testWindowsCoordinateConversionAndScreensRoute() throws {
        // Primary 1440x900 display with 25px menu bar and 50px dock at bottom:
        // AppKit visibleFrame = (0, 50, 1440, 825) -> top-left AX = (0, 25, 1440, 825)
        let visible = FaberAppleWindows.cocoaRectToTopLeft(
            x: 0,
            y: 50,
            width: 1440,
            height: 825,
            primaryHeight: 900
        )
        XCTAssertEqual(visible, FaberAppleRect(x: 0, y: 25, width: 1440, height: 825))

        // Secondary 1920x1080 display positioned directly above primary:
        // AppKit frame = (0, 900, 1920, 1080) -> top-left AX = (0, -1080, 1920, 1080)
        let above = FaberAppleWindows.cocoaRectToTopLeft(
            x: 0,
            y: 900,
            width: 1920,
            height: 1080,
            primaryHeight: 900
        )
        XCTAssertEqual(above, FaberAppleRect(x: 0, y: -1080, width: 1920, height: 1080))

        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()
        let screensJSON = try FaberSermo.open("@faberlang/apple:macos/windows/screens").readText()
        let decoded = try JSONDecoder().decode([FaberAppleScreenInfo].self, from: Data(screensJSON.utf8))
        XCTAssertNotNil(decoded)
        _ = try FaberSermo.open("@faberlang/apple:macos/accessibility/is_trusted").readBool()
    }

    func testWindowUnknownIdQueriesReturnFalse() throws {
        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()
        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:macos/window/is_visible", opener: "missing").readBool())
        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:macos/window/hide", opener: "missing").readBool())
        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:macos/window/close", opener: "missing").readBool())
    }

    func testBackgroundDispatchSerializesOnMainActorAndNotifiesUI() throws {
        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()

        let callbackDone = expectation(description: "background dispatch runs on main thread")
        let primaryNotified = expectation(description: "onUIInvalidated fires on main thread")
        let tokenNotified = expectation(description: "token observer fires on main thread")

        final class StateBox: @unchecked Sendable {
            var callbackOnMain = false
            var receivedPayload = ""
            var primaryOnMain = false
            var primaryTopic = ""
            var tokenTopics: [String] = []
            var tokenOnMain = false
            var inlineCount = 0
        }
        let box = StateBox()

        FaberAppleEvents.onUIInvalidated = { topic in
            box.primaryOnMain = Thread.isMainThread
            box.primaryTopic = topic
            primaryNotified.fulfill()
        }
        let token = FaberAppleEvents.addUIInvalidationObserver { topic in
            box.tokenOnMain = Thread.isMainThread
            box.tokenTopics.append(topic)
            if box.tokenTopics.count == 1 {
                tokenNotified.fulfill()
            }
        }

        FaberSermo.registerRoute("@test/app:bg_update") { opener in
            box.callbackOnMain = Thread.isMainThread
            box.receivedPayload = (opener as? String) ?? ""
            try FaberSermo.open("@faberlang/apple:app/notify_ui", opener: "jobs").readVoid()
            callbackDone.fulfill()
            return nil
        }

        DispatchQueue.global(qos: .userInitiated).async {
            FaberAppleEvents.dispatch(route: "@test/app:bg_update", payload: "synced")
        }

        wait(for: [callbackDone, primaryNotified, tokenNotified], timeout: 2.0)
        XCTAssertTrue(box.callbackOnMain)
        XCTAssertEqual(box.receivedPayload, "synced")
        XCTAssertTrue(box.primaryOnMain)
        XCTAssertEqual(box.primaryTopic, "jobs")
        XCTAssertTrue(box.tokenOnMain)
        XCTAssertEqual(box.tokenTopics, ["jobs"])

        // Removing the token observer stops further callbacks, and main-thread dispatch runs inline.
        FaberAppleEvents.removeUIInvalidationObserver(token)
        FaberSermo.registerRoute("@test/app:inline_tick") { _ in
            box.inlineCount += 1
            return nil
        }
        FaberAppleEvents.dispatch(route: "@test/app:inline_tick", payload: "")
        XCTAssertEqual(box.inlineCount, 1)

        FaberAppleEvents.onUIInvalidated = nil
        try FaberSermo.open("@faberlang/apple:app/notify_ui", opener: "ignored").readVoid()
        XCTAssertEqual(box.tokenTopics, ["jobs"])
    }

    func testJSONQueryEncodingAndSermoRoutes() throws {
        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()

        let doc = """
        {
          "ok": true,
          "zero": 0,
          "one": 1,
          "ratio": 3.5,
          "empty": null,
          "nested": { "title": "Salve", "flag": false },
          "items": [
            { "id": "run_1", "tags": ["a", "b"] },
            { "id": "run_2", "tags": [] }
          ]
        }
        """

        // has: nested keys, array indexing, booleans/numbers vs null/missing
        XCTAssertTrue(try FaberSermo.open("@faberlang/apple:json/has", opener: [doc, "ok"]).readBool())
        XCTAssertTrue(try FaberSermo.open("@faberlang/apple:json/has", opener: [doc, "nested.flag"]).readBool())
        XCTAssertTrue(try FaberSermo.open("@faberlang/apple:json/has", opener: [doc, "items.0.id"]).readBool())
        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:json/has", opener: [doc, "empty"]).readBool())
        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:json/has", opener: [doc, "items.9.id"]).readBool())
        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:json/has", opener: [doc, "items.nope"]).readBool())
        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:json/has", opener: ["{bad", "ok"]).readBool())

        // get: distinguishes booleans from 0/1 ints, extracts scalars & nested subtrees, empty on null/missing
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/get", opener: [doc, "ok"]).readText(), "true")
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/get", opener: [doc, "nested.flag"]).readText(), "false")
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/get", opener: [doc, "zero"]).readText(), "0")
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/get", opener: [doc, "one"]).readText(), "1")
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/get", opener: [doc, "ratio"]).readText(), "3.5")
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/get", opener: [doc, "nested.title"]).readText(), "Salve")
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/get", opener: [doc, "items.0.id"]).readText(), "run_1")
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/get", opener: [doc, "items.0.tags.1"]).readText(), "b")
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/get", opener: [doc, "empty"]).readText(), "")
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/get", opener: [doc, "missing.path"]).readText(), "")

        // len: root object, nested arrays/objects, scalar/missing -> 0
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/len", opener: [doc, ""]).readInt(), 7)
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/len", opener: [doc, "items"]).readInt(), 2)
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/len", opener: [doc, "items.0.tags"]).readInt(), 2)
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/len", opener: [doc, "nested"]).readInt(), 2)
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/len", opener: [doc, "nested.title"]).readInt(), 0)
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/len", opener: [doc, "missing"]).readInt(), 0)
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/len", opener: ["[1,2,3]", ""]).readInt(), 3)
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/len", opener: ["not json", ""]).readInt(), 0)

        // raw: subtree and root re-serialization including null and scalars
        XCTAssertEqual(
            try FaberSermo.open("@faberlang/apple:json/raw", opener: [doc, "items.0.tags"]).readText(),
            "[\"a\",\"b\"]"
        )
        XCTAssertEqual(
            try FaberSermo.open("@faberlang/apple:json/raw", opener: [doc, "nested"]).readText(),
            "{\"flag\":false,\"title\":\"Salve\"}"
        )
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/raw", opener: [doc, "empty"]).readText(), "null")
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/raw", opener: [doc, "missing"]).readText(), "")
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/raw", opener: ["[1, true]", ""]).readText(), "[1,true]")

        // quote: escapes quotes, backslashes, control chars, preserves Unicode and slashes
        let quoted = try FaberSermo.open(
            "@faberlang/apple:json/quote",
            opener: "hi \"faber\" \\\n\t\u{0007}https://a/b — 🚀"
        ).readText()
        XCTAssertEqual(quoted, "\"hi \\\"faber\\\" \\\\\\n\\t\\u0007https://a/b — 🚀\"")
        let decoded = try JSONDecoder().decode(String.self, from: Data(quoted.utf8))
        XCTAssertEqual(decoded, "hi \"faber\" \\\n\t\u{0007}https://a/b — 🚀")
    }
}
