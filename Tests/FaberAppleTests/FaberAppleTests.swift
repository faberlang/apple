import Foundation
import XCTest
@testable import FaberApple
import FaberRuntime
#if os(iOS)
import LocalAuthentication
#endif

private final class StubHTTPURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    private nonisolated(unsafe) static var handler: Handler?
    private nonisolated(unsafe) static var delayMs: Int = 0

    static func configure(delayMs: Int = 0, handler: Handler?) {
        lock.lock()
        self.delayMs = delayMs
        self.handler = handler
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private let cancelledLock = NSLock()
    private var isStopped = false

    override func startLoading() {
        Self.lock.lock()
        let currentHandler = Self.handler
        let currentDelay = Self.delayMs
        Self.lock.unlock()

        let work = { [self] in
            self.cancelledLock.lock()
            let stopped = self.isStopped
            self.cancelledLock.unlock()
            if stopped { return }

            guard let currentHandler else {
                self.client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            do {
                let (response, data) = try currentHandler(self.request)
                self.cancelledLock.lock()
                let stoppedAfter = self.isStopped
                self.cancelledLock.unlock()
                if stoppedAfter { return }
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: data)
                self.client?.urlProtocolDidFinishLoading(self)
            } catch {
                self.client?.urlProtocol(self, didFailWithError: error)
            }
        }

        if currentDelay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(currentDelay), execute: work)
        } else {
            DispatchQueue.global().async(execute: work)
        }
    }

    override func stopLoading() {
        cancelledLock.lock()
        isStopped = true
        cancelledLock.unlock()
    }
}

final class FaberAppleTests: XCTestCase {
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        FaberSermo.reset()
        FaberAppleURL.resetInbound()
        FaberAppleApp.resetLifecycle()
        FaberAppleEvents.removeAllUIInvalidationObservers()
        suiteName = "org.faberlang.apple.tests.\(UUID().uuidString)"
    }

    override func tearDown() {
        FaberAppleProcess.terminateAll()
        FaberAppleWebSocket.closeAll()
        FaberAppleHTTP.cancelAll()
        FaberAppleHTTP.setSession(nil)
        StubHTTPURLProtocol.configure(delayMs: 0, handler: nil)
        FaberAppleApp.resetLifecycle()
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

    func testHTTPHeaderParsingAndResponseEncoding() throws {
        XCTAssertEqual(FaberAppleHTTP.parseHeadersJSON(""), [:])
        XCTAssertEqual(
            FaberAppleHTTP.parseHeadersJSON(#"{"Authorization":"Bearer tok","X-Retry":2,"X-Flag":true}"#),
            ["Authorization": "Bearer tok", "X-Retry": "2", "X-Flag": "true"]
        )
        XCTAssertNil(FaberAppleHTTP.parseHeadersJSON("not-json"))
        XCTAssertNil(FaberAppleHTTP.parseHeadersJSON("[1,2]"))

        let encoded = FaberAppleHTTP.encodeResponse(
            FaberAppleHTTPResponse(
                id: "req_1",
                ok: true,
                status: 201,
                headers: ["content-type": "application/json"],
                body: "{\"created\":true}",
                error: ""
            )
        )
        let decoded = try JSONDecoder().decode(FaberAppleHTTPResponse.self, from: Data(encoded.utf8))
        XCTAssertEqual(decoded.id, "req_1")
        XCTAssertTrue(decoded.ok)
        XCTAssertEqual(decoded.status, 201)
        XCTAssertEqual(decoded.headers["content-type"], "application/json")
        XCTAssertEqual(decoded.body, "{\"created\":true}")
    }

    func testHTTPRequestSuccessErrorAndCancellationViaSermo() throws {
        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubHTTPURLProtocol.self]
        let stubSession = URLSession(configuration: config)
        FaberAppleHTTP.setSession(stubSession)

        // Invalid inputs fail fast synchronously.
        XCTAssertFalse(try FaberSermo.open(
            "@faberlang/apple:http/request",
            opener: ["", "GET", "https://example.test/ok", "", "", "5000", "@test/http:done"]
        ).readBool())
        XCTAssertFalse(try FaberSermo.open(
            "@faberlang/apple:http/request",
            opener: ["bad_url", "GET", "ftp://example.test/ok", "", "", "5000", "@test/http:done"]
        ).readBool())
        XCTAssertFalse(try FaberSermo.open(
            "@faberlang/apple:http/request",
            opener: ["bad_hdr", "GET", "https://example.test/ok", "{invalid", "", "5000", "@test/http:done"]
        ).readBool())

        // 1. Successful POST request with headers and body.
        final class CaptureBox: @unchecked Sendable {
            var method: String?
            var authHeader: String?
            var payloads: [String] = []
        }
        let box = CaptureBox()
        let okExp = expectation(description: "HTTP 200 callback dispatched on MainActor")

        StubHTTPURLProtocol.configure { request in
            box.method = request.httpMethod
            box.authHeader = request.value(forHTTPHeaderField: "Authorization")
            let resp = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json", "X-Trace": "abc"]
            )!
            return (resp, Data("{\"status\":\"ok\"}".utf8))
        }

        FaberSermo.registerRoute("@test/http:ok") { opener in
            XCTAssertTrue(Thread.isMainThread)
            box.payloads.append((opener as? String) ?? "")
            okExp.fulfill()
            return nil
        }

        let started = try FaberSermo.open(
            "@faberlang/apple:http/request",
            opener: [
                "req_ok",
                "POST",
                "https://example.test/v1/ping",
                #"{"Authorization":"Bearer secret"}"#,
                #"{"hello":"world"}"#,
                "5000",
                "@test/http:ok",
            ]
        ).readBool()
        XCTAssertTrue(started)
        wait(for: [okExp], timeout: 2.0)

        XCTAssertEqual(box.method, "POST")
        XCTAssertEqual(box.authHeader, "Bearer secret")
        let decodedOk = try JSONDecoder().decode(
            FaberAppleHTTPResponse.self,
            from: Data(box.payloads[0].utf8)
        )
        XCTAssertEqual(decodedOk.id, "req_ok")
        XCTAssertTrue(decodedOk.ok)
        XCTAssertEqual(decodedOk.status, 200)
        XCTAssertEqual(decodedOk.headers["x-trace"], "abc")
        XCTAssertEqual(decodedOk.body, "{\"status\":\"ok\"}")
        XCTAssertEqual(decodedOk.error, "")

        // 2. Transport error produces ok=false with error text.
        let errExp = expectation(description: "HTTP error callback")
        var errPayload = ""
        StubHTTPURLProtocol.configure { _ in
            throw URLError(.cannotConnectToHost)
        }
        FaberSermo.registerRoute("@test/http:err") { opener in
            errPayload = (opener as? String) ?? ""
            errExp.fulfill()
            return nil
        }
        XCTAssertTrue(try FaberSermo.open(
            "@faberlang/apple:http/request",
            opener: ["req_err", "GET", "https://example.test/fail", "", "", "5000", "@test/http:err"]
        ).readBool())
        wait(for: [errExp], timeout: 2.0)
        let decodedErr = try JSONDecoder().decode(FaberAppleHTTPResponse.self, from: Data(errPayload.utf8))
        XCTAssertEqual(decodedErr.id, "req_err")
        XCTAssertFalse(decodedErr.ok)
        XCTAssertEqual(decodedErr.status, 0)
        XCTAssertFalse(decodedErr.error.isEmpty)

        // 3. Cancellation of an in-flight request.
        let cancelExp = expectation(description: "HTTP cancel callback")
        var cancelPayload = ""
        StubHTTPURLProtocol.configure(delayMs: 1_500) { request in
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data())
        }
        FaberSermo.registerRoute("@test/http:cancel") { opener in
            cancelPayload = (opener as? String) ?? ""
            cancelExp.fulfill()
            return nil
        }
        XCTAssertTrue(try FaberSermo.open(
            "@faberlang/apple:http/request",
            opener: ["req_slow", "GET", "https://example.test/slow", "", "", "5000", "@test/http:cancel"]
        ).readBool())
        XCTAssertTrue(try FaberSermo.open("@faberlang/apple:http/cancel", opener: "req_slow").readBool())
        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:http/cancel", opener: "req_slow").readBool())
        wait(for: [cancelExp], timeout: 2.0)
        let decodedCancel = try JSONDecoder().decode(FaberAppleHTTPResponse.self, from: Data(cancelPayload.utf8))
        XCTAssertEqual(decodedCancel.id, "req_slow")
        XCTAssertFalse(decodedCancel.ok)
        XCTAssertEqual(decodedCancel.error, "cancelled")
    }

    func testWebSocketPayloadFormattingAndLifecycleViaSermo() throws {
        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()

        // JSON payload formatting.
        let msgJSON = FaberAppleWebSocket.encodeMessage(FaberAppleWSMessage(id: "stream", text: "ping"))
        let decodedMsg = try JSONDecoder().decode(FaberAppleWSMessage.self, from: Data(msgJSON.utf8))
        XCTAssertEqual(decodedMsg, FaberAppleWSMessage(id: "stream", text: "ping"))

        let stateJSON = FaberAppleWebSocket.encodeStateEvent(
            FaberAppleWSStateEvent(id: "stream", state: "closed", code: 1000, detail: "bye")
        )
        let decodedState = try JSONDecoder().decode(FaberAppleWSStateEvent.self, from: Data(stateJSON.utf8))
        XCTAssertEqual(
            decodedState,
            FaberAppleWSStateEvent(id: "stream", state: "closed", code: 1000, detail: "bye")
        )

        // Unknown socket queries fail cleanly.
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:ws/state", opener: "missing").readText(), "none")
        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:ws/send", opener: ["missing", "hi"]).readBool())
        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:ws/ping", opener: "missing").readBool())
        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:ws/close", opener: ["missing"]).readBool())

        // Invalid URLs and malformed headers are rejected synchronously.
        XCTAssertFalse(try FaberSermo.open(
            "@faberlang/apple:ws/connect",
            opener: ["", "wss://127.0.0.1:9/ws", "", "@test/ws:msg", "@test/ws:state"]
        ).readBool())
        XCTAssertFalse(try FaberSermo.open(
            "@faberlang/apple:ws/connect",
            opener: ["bad_scheme", "https://127.0.0.1:9/ws", "", "@test/ws:msg", "@test/ws:state"]
        ).readBool())
        XCTAssertFalse(try FaberSermo.open(
            "@faberlang/apple:ws/connect",
            opener: ["bad_hdr", "ws://127.0.0.1:9/ws", "{invalid", "@test/ws:msg", "@test/ws:state"]
        ).readBool())

        // Connect -> state == "connecting" -> explicit close dispatches closed state on MainActor.
        let closedExp = expectation(description: "ws close dispatches state callback")
        var closedPayload = ""
        FaberSermo.registerRoute("@test/ws:state") { opener in
            XCTAssertTrue(Thread.isMainThread)
            closedPayload = (opener as? String) ?? ""
            closedExp.fulfill()
            return nil
        }

        XCTAssertTrue(try FaberSermo.open(
            "@faberlang/apple:ws/connect",
            opener: ["radio", "ws://127.0.0.1:1/ws", #"{"Authorization":"Bearer t"}"#, "@test/ws:msg", "@test/ws:state"]
        ).readBool())
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:ws/state", opener: "radio").readText(), "connecting")

        XCTAssertTrue(try FaberSermo.open(
            "@faberlang/apple:ws/close",
            opener: ["radio", "1000", "client shutdown"]
        ).readBool())
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:ws/state", opener: "radio").readText(), "closed")
        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:ws/close", opener: ["radio"]).readBool())

        wait(for: [closedExp], timeout: 2.0)
        let closedEvent = try JSONDecoder().decode(FaberAppleWSStateEvent.self, from: Data(closedPayload.utf8))
        XCTAssertEqual(closedEvent.id, "radio")
        XCTAssertEqual(closedEvent.state, "closed")
        XCTAssertEqual(closedEvent.code, 1000)
        XCTAssertEqual(closedEvent.detail, "client shutdown")
    }

    func testProcessSpawnStreamingStdinAndGroupTermination() throws {
        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()

        XCTAssertEqual(FaberAppleProcess.parseArgsJSON(""), [])
        XCTAssertEqual(FaberAppleProcess.parseArgsJSON(#"["-c","echo hi"]"#), ["-c", "echo hi"])
        XCTAssertNil(FaberAppleProcess.parseArgsJSON("not-json"))
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:macos/process/list").readText(), "[]")
        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:macos/process/is_running", opener: "nope").readBool())

        #if os(macOS)
        // 1. Short-lived /bin/echo streaming stdout + exit code 0.
        final class EchoBox: @unchecked Sendable {
            var lines: [String] = []
            var exitPayload = ""
        }
        let echoBox = EchoBox()
        let echoExit = expectation(description: "echo exits")

        FaberSermo.registerRoute("@test/proc:echo_out") { opener in
            XCTAssertTrue(Thread.isMainThread)
            echoBox.lines.append((opener as? String) ?? "")
            return nil
        }
        FaberSermo.registerRoute("@test/proc:echo_exit") { opener in
            XCTAssertTrue(Thread.isMainThread)
            echoBox.exitPayload = (opener as? String) ?? ""
            echoExit.fulfill()
            return nil
        }

        XCTAssertTrue(try FaberSermo.open(
            "@faberlang/apple:macos/process/spawn",
            opener: [
                "echo1",
                "/bin/echo",
                #"["salve process"]"#,
                "",
                "",
                "@test/proc:echo_out",
                "",
                "@test/proc:echo_exit",
            ]
        ).readBool())

        wait(for: [echoExit], timeout: 3.0)
        XCTAssertEqual(echoBox.lines.count, 1)
        let lineEvent = try JSONDecoder().decode(
            FaberAppleProcessLineEvent.self,
            from: Data(echoBox.lines[0].utf8)
        )
        XCTAssertEqual(lineEvent, FaberAppleProcessLineEvent(id: "echo1", line: "salve process"))
        let exitEvent = try JSONDecoder().decode(
            FaberAppleProcessExitEvent.self,
            from: Data(echoBox.exitPayload.utf8)
        )
        XCTAssertEqual(exitEvent, FaberAppleProcessExitEvent(id: "echo1", code: 0, reason: "exit"))

        // 2. /bin/cat with write_stdin + close_stdin.
        let catBox = EchoBox()
        let catExit = expectation(description: "cat exits after close_stdin")
        FaberSermo.registerRoute("@test/proc:cat_out") { opener in
            catBox.lines.append((opener as? String) ?? "")
            return nil
        }
        FaberSermo.registerRoute("@test/proc:cat_exit") { opener in
            catBox.exitPayload = (opener as? String) ?? ""
            catExit.fulfill()
            return nil
        }

        XCTAssertTrue(try FaberSermo.open(
            "@faberlang/apple:macos/process/spawn",
            opener: ["cat1", "/bin/cat", "[]", "", "", "@test/proc:cat_out", "", "@test/proc:cat_exit"]
        ).readBool())
        XCTAssertTrue(try FaberSermo.open("@faberlang/apple:macos/process/is_running", opener: "cat1").readBool())
        XCTAssertTrue(try FaberSermo.open(
            "@faberlang/apple:macos/process/write_stdin",
            opener: ["cat1", "line one\nline two\n"]
        ).readBool())
        XCTAssertTrue(try FaberSermo.open("@faberlang/apple:macos/process/close_stdin", opener: "cat1").readBool())

        wait(for: [catExit], timeout: 3.0)
        let catLines = try catBox.lines.map {
            try JSONDecoder().decode(FaberAppleProcessLineEvent.self, from: Data($0.utf8)).line
        }
        XCTAssertEqual(catLines, ["line one", "line two"])
        let catExitEvent = try JSONDecoder().decode(
            FaberAppleProcessExitEvent.self,
            from: Data(catBox.exitPayload.utf8)
        )
        XCTAssertEqual(catExitEvent, FaberAppleProcessExitEvent(id: "cat1", code: 0, reason: "exit"))

        // 3. Stderr streaming + non-zero exit code.
        let errBox = EchoBox()
        let errExit = expectation(description: "stderr process exits")
        FaberSermo.registerRoute("@test/proc:err_stream") { opener in
            errBox.lines.append((opener as? String) ?? "")
            return nil
        }
        FaberSermo.registerRoute("@test/proc:err_exit") { opener in
            errBox.exitPayload = (opener as? String) ?? ""
            errExit.fulfill()
            return nil
        }
        XCTAssertTrue(try FaberSermo.open(
            "@faberlang/apple:macos/process/spawn",
            opener: [
                "err1",
                "/bin/sh",
                #"["-c","echo boom >&2; exit 7"]"#,
                "",
                "",
                "",
                "@test/proc:err_stream",
                "@test/proc:err_exit",
            ]
        ).readBool())
        wait(for: [errExit], timeout: 3.0)
        XCTAssertEqual(errBox.lines.count, 1)
        let errLine = try JSONDecoder().decode(FaberAppleProcessLineEvent.self, from: Data(errBox.lines[0].utf8))
        XCTAssertEqual(errLine.line, "boom")
        let errExitEvent = try JSONDecoder().decode(FaberAppleProcessExitEvent.self, from: Data(errBox.exitPayload.utf8))
        XCTAssertEqual(errExitEvent, FaberAppleProcessExitEvent(id: "err1", code: 7, reason: "exit"))

        // 4. Process-group termination kills both the child and its spawned sub-child.
        final class ChildPidBox: @unchecked Sendable {
            var childPid: Int32 = 0
            var exitPayload = ""
        }
        let pidBox = ChildPidBox()
        let pidReady = expectation(description: "sub-child pid reported")
        let grpExit = expectation(description: "process group exits on SIGTERM")

        FaberSermo.registerRoute("@test/proc:grp_out") { opener in
            guard let raw = opener as? String,
                  let ev = try? JSONDecoder().decode(FaberAppleProcessLineEvent.self, from: Data(raw.utf8)),
                  let parsed = Int32(ev.line.trimmingCharacters(in: .whitespacesAndNewlines)),
                  pidBox.childPid == 0
            else { return nil }
            pidBox.childPid = parsed
            pidReady.fulfill()
            return nil
        }
        FaberSermo.registerRoute("@test/proc:grp_exit") { opener in
            pidBox.exitPayload = (opener as? String) ?? ""
            grpExit.fulfill()
            return nil
        }

        XCTAssertTrue(try FaberSermo.open(
            "@faberlang/apple:macos/process/spawn",
            opener: [
                "grp1",
                "/bin/sh",
                #"["-c","/bin/sleep 30 & echo $!; wait"]"#,
                "",
                "",
                "@test/proc:grp_out",
                "",
                "@test/proc:grp_exit",
            ]
        ).readBool())

        wait(for: [pidReady], timeout: 3.0)
        XCTAssertGreaterThan(pidBox.childPid, 0)

        let listed = try FaberSermo.open("@faberlang/apple:macos/process/list").readText()
        let decodedList = try JSONDecoder().decode([FaberAppleProcessInfo].self, from: Data(listed.utf8))
        XCTAssertTrue(decodedList.contains(where: { $0.id == "grp1" && $0.pid > 0 }))

        XCTAssertTrue(try FaberSermo.open(
            "@faberlang/apple:macos/process/signal",
            opener: ["grp1", "TERM"]
        ).readBool())

        wait(for: [grpExit], timeout: 3.0)
        let grpExitEvent = try JSONDecoder().decode(
            FaberAppleProcessExitEvent.self,
            from: Data(pidBox.exitPayload.utf8)
        )
        XCTAssertEqual(grpExitEvent.id, "grp1")
        XCTAssertEqual(grpExitEvent.reason, "signal")

        // Verify the sub-child was also terminated by the process-group signal (no orphan).
        let deadline = Date().addingTimeInterval(1.0)
        while Date() < deadline && Darwin.kill(pidBox.childPid, 0) == 0 {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertNotEqual(Darwin.kill(pidBox.childPid, 0), 0)
        #endif
    }

    func testDirectoryStorageNowMsAndPowerSourceRoutes() throws {
        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()

        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-apple-fs-ext-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let nested = base.appendingPathComponent("a/b/c").path
        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:fs/is_dir", opener: nested).readBool())
        XCTAssertTrue(try FaberSermo.open("@faberlang/apple:fs/mkdir_all", opener: nested).readBool())
        XCTAssertTrue(try FaberSermo.open("@faberlang/apple:fs/is_dir", opener: nested).readBool())

        let fileA = base.appendingPathComponent("a/b/c/z.txt").path
        let fileB = base.appendingPathComponent("a/b/c/a.txt").path
        XCTAssertTrue(FaberAppleFS.writeText(path: fileA, content: "z"))
        XCTAssertTrue(FaberAppleFS.writeText(path: fileB, content: "a"))
        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:fs/is_dir", opener: fileA).readBool())

        let listedJSON = try FaberSermo.open("@faberlang/apple:fs/list_dir", opener: nested).readText()
        let listed = try JSONDecoder().decode([String].self, from: Data(listedJSON.utf8))
        XCTAssertEqual(listed, ["a.txt", "z.txt"])

        let missingList = try FaberSermo.open(
            "@faberlang/apple:fs/list_dir",
            opener: base.appendingPathComponent("does-not-exist").path
        ).readText()
        XCTAssertEqual(missingList, "[]")

        XCTAssertTrue(try FaberSermo.open("@faberlang/apple:fs/remove", opener: fileA).readBool())
        XCTAssertFalse(FaberAppleFS.exists(fileA))
        XCTAssertTrue(try FaberSermo.open("@faberlang/apple:fs/remove", opener: base.path).readBool())
        XCTAssertFalse(FaberAppleFS.exists(base.path))

        let supportDir = try FaberSermo.open("@faberlang/apple:fs/app_support_dir").readText()
        XCTAssertFalse(supportDir.isEmpty)

        let secs = try FaberSermo.open("@faberlang/apple:os/now_secs").readInt()
        let ms = try FaberSermo.open("@faberlang/apple:os/now_ms").readInt()
        XCTAssertGreaterThan(ms, 1_700_000_000_000)
        XCTAssertLessThan(abs(ms / 1000 - secs), 5)

        let power = try FaberSermo.open("@faberlang/apple:macos/power/source").readText()
        let validPower: Set<String> = ["ac", "battery", "unknown"]
        XCTAssertTrue(validPower.contains(power), "unexpected power source: \(power)")
    }

    func testPowerModeAndThermalStateRoutes() throws {
        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()
        let modes: Set<String> = ["low", "automatic", "high", "unknown"]
        let states: Set<String> = ["nominal", "fair", "serious", "critical", "unknown"]
        for prefix in ["apple:", "@faberlang/apple:"] {
            let mode = try FaberSermo.open(prefix + "macos/power/mode").readText()
            let state = try FaberSermo.open(prefix + "os/thermal_state").readText()
            XCTAssertTrue(modes.contains(mode), "unexpected power mode: \(mode)")
            XCTAssertTrue(states.contains(state), "unexpected thermal state: \(state)")
        }
    }

    func testKeychainQueryValidationAndRoundTrip() throws {
        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()

        // Query validation rejects empty service/account.
        XCTAssertNil(FaberAppleKeychain.baseQuery(service: "", account: "acct"))
        XCTAssertNil(FaberAppleKeychain.baseQuery(service: "svc", account: "   "))
        let query = FaberAppleKeychain.baseQuery(service: "org.faberlang.test", account: "token")
        XCTAssertNotNil(query)

        // Validation and missing-key behavior through Sermo routes.
        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:keychain/set", opener: ["", "acct", "val"]).readBool())
        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:keychain/exists", opener: ["", "acct"]).readBool())
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:keychain/get", opener: ["", "acct"]).readText(), "")
        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:keychain/delete", opener: ["", "acct"]).readBool())

        let service = "org.faberlang.apple.tests.\(UUID().uuidString)"
        let account = "api-token"
        defer { _ = FaberAppleKeychain.delete(service: service, account: account) }

        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:keychain/exists", opener: [service, account]).readBool())
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:keychain/get", opener: [service, account]).readText(), "")

        // Attempt live Keychain round-trip; skip gracefully in unsigned/headless CI without Keychain access.
        let stored = try FaberSermo.open(
            "@faberlang/apple:keychain/set",
            opener: [service, account, "initial-secret"]
        ).readBool()
        guard stored else {
            throw XCTSkip("Keychain write unavailable in this unsigned/headless test environment")
        }

        XCTAssertTrue(try FaberSermo.open("@faberlang/apple:keychain/exists", opener: [service, account]).readBool())
        XCTAssertEqual(
            try FaberSermo.open("@faberlang/apple:keychain/get", opener: [service, account]).readText(),
            "initial-secret"
        )

        // Upsert overwrites the existing entry.
        XCTAssertTrue(try FaberSermo.open(
            "@faberlang/apple:keychain/set",
            opener: [service, account, "rotated-secret"]
        ).readBool())
        XCTAssertEqual(
            try FaberSermo.open("@faberlang/apple:keychain/get", opener: [service, account]).readText(),
            "rotated-secret"
        )

        XCTAssertTrue(try FaberSermo.open("@faberlang/apple:keychain/delete", opener: [service, account]).readBool())
        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:keychain/exists", opener: [service, account]).readBool())
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:keychain/get", opener: [service, account]).readText(), "")
    }

    func testReadTextCheckedMatrixAndLegacyBehavior() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-apple-checked-read-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Empty file -> ok\n (bytes preserved).
        let emptyURL = dir.appendingPathComponent("empty.txt")
        let emptyBytes = Data()
        try emptyBytes.write(to: emptyURL)
        let emptyRaw = FaberAppleFS.readTextChecked(emptyURL.path)
        XCTAssertEqual(emptyRaw, "ok\n")
        XCTAssertEqual(FaberAppleFSReadResult.parse(emptyRaw), .ok(""))
        XCTAssertEqual(try Data(contentsOf: emptyURL), emptyBytes)

        // 2. Nonempty text with line breaks, delimiters, Unicode, and embedded NUL (bytes preserved).
        let richText = "line 1\nline 2\r\n\ttab\\slash\n«quotes» § Café 日本語 🚀"
        let richURL = dir.appendingPathComponent("rich.txt")
        let richBytes = Data(richText.utf8)
        try richBytes.write(to: richURL)
        let richRaw = FaberAppleFS.readTextChecked(richURL.path)
        XCTAssertEqual(richRaw, "ok\n" + richText)
        XCTAssertEqual(FaberAppleFSReadResult.parse(richRaw), .ok(richText))
        XCTAssertEqual(try Data(contentsOf: richURL), richBytes)
        XCTAssertEqual(FaberAppleFS.readText(richURL.path), richText)

        // 3. Literal sentinel contents ("missing", "error\nboom") remain unambiguous ok payloads.
        for literal in ["missing", "error\nboom", "\n", "ok\n"] {
            let sentinelURL = dir.appendingPathComponent("sentinel-\(UUID().uuidString).txt")
            let bytes = Data(literal.utf8)
            try bytes.write(to: sentinelURL)
            let raw = FaberAppleFS.readTextChecked(sentinelURL.path)
            XCTAssertEqual(raw, "ok\n" + literal)
            XCTAssertEqual(FaberAppleFSReadResult.parse(raw), .ok(literal))
            XCTAssertEqual(try Data(contentsOf: sentinelURL), bytes)
        }

        // 4. Confirmed missing file -> missing (legacy readText returns "").
        let missingURL = dir.appendingPathComponent("does-not-exist.txt")
        XCTAssertEqual(FaberAppleFS.readTextChecked(missingURL.path), "missing")
        XCTAssertEqual(FaberAppleFSReadResult.parse("missing"), .missing)
        XCTAssertEqual(FaberAppleFS.readText(missingURL.path), "")

        // 5. Invalid UTF-8 (0xff 0xfe 0xfd) -> error\ninvalid utf-8, bytes unchanged, legacy returns "".
        let badUTF8URL = dir.appendingPathComponent("invalid.bin")
        let badBytes = Data([0xff, 0xfe, 0xfd])
        try badBytes.write(to: badUTF8URL)
        let badRaw = FaberAppleFS.readTextChecked(badUTF8URL.path)
        XCTAssertEqual(badRaw, "error\ninvalid utf-8")
        XCTAssertEqual(FaberAppleFSReadResult.parse(badRaw), .error("invalid utf-8"))
        XCTAssertEqual(try Data(contentsOf: badUTF8URL), badBytes)
        XCTAssertEqual(FaberAppleFS.readText(badUTF8URL.path), "")

        // 6. Directory, ENOTDIR child path, and trailing slash on regular file -> error (never missing).
        for (label, path) in [
            ("directory", dir.path),
            ("directory-slash", dir.path + "/"),
            ("enotdir-child", richURL.appendingPathComponent("child.txt").path),
            ("regular-trailing-slash", richURL.path + "/"),
        ] {
            let raw = FaberAppleFS.readTextChecked(path)
            guard case .error(let reason) = FaberAppleFSReadResult.parse(raw) else {
                XCTFail("\(label): expected .error, got \(String(reflecting: raw))")
                continue
            }
            XCTAssertFalse(reason.isEmpty, "\(label): error reason should be non-empty")
            if label != "regular-trailing-slash" {
                XCTAssertEqual(FaberAppleFS.readText(path), "")
            }
        }

        // 7. Invalid paths fail closed before calling reader (never missing or ok).
        for badPath in ["", "/tmp/invalid\0path"] {
            var calls = 0
            let raw = FaberAppleFS.readTextChecked(badPath) { _ in
                calls += 1
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))
            }
            XCTAssertEqual(calls, 0)
            XCTAssertEqual(raw, "error\ninvalid path")
        }

        // 8. Injected access denial and non-ENOENT underlying errors produce error with single read attempt.
        let injectedErrors: [(String, Error)] = [
            ("posix-eacces", NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))),
            ("cocoa-no-permission", CocoaError(.fileReadNoPermission)),
            (
                "cocoa-no-such-wrapping-enotdir",
                NSError(
                    domain: NSCocoaErrorDomain,
                    code: CocoaError.fileReadNoSuchFile.rawValue,
                    userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOTDIR))]
                )
            ),
        ]
        for (label, injected) in injectedErrors {
            var calls = 0
            let raw = FaberAppleFS.readTextChecked(richURL.path) { _ in
                calls += 1
                throw injected
            }
            XCTAssertEqual(calls, 1, "\(label): must perform exactly one read attempt")
            guard case .error(let reason) = FaberAppleFSReadResult.parse(raw) else {
                XCTFail("\(label): expected .error, got \(String(reflecting: raw))")
                continue
            }
            XCTAssertFalse(reason.isEmpty)
        }

        // Bare CocoaError.fileReadNoSuchFile still classifies as missing.
        var missingCalls = 0
        let missingInjected = FaberAppleFS.readTextChecked(richURL.path) { _ in
            missingCalls += 1
            throw CocoaError(.fileReadNoSuchFile)
        }
        XCTAssertEqual(missingCalls, 1)
        XCTAssertEqual(missingInjected, "missing")

        // Real permission denial when running as non-root.
        if geteuid() != 0 {
            let deniedURL = dir.appendingPathComponent("denied.txt")
            let deniedBytes = Data("private".utf8)
            try deniedBytes.write(to: deniedURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: deniedURL.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: deniedURL.path) }
            let deniedRaw = FaberAppleFS.readTextChecked(deniedURL.path)
            guard case .error = FaberAppleFSReadResult.parse(deniedRaw) else {
                return XCTFail("expected .error for chmod 000 file, got \(String(reflecting: deniedRaw))")
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: deniedURL.path)
            XCTAssertEqual(try Data(contentsOf: deniedURL), deniedBytes)
        }

        // 9. Malformed wire payloads are rejected by parse(_:).
        for malformed in ["", "ok", "OK\nhello", "missing\n", "missing ", "error", "unknown\n"] {
            XCTAssertNil(FaberAppleFSReadResult.parse(malformed), "expected nil for \(String(reflecting: malformed))")
        }

        // 10. Existing atomic writeText round-trips cleanly.
        let writeURL = dir.appendingPathComponent("nested/write-check.txt")
        XCTAssertTrue(FaberAppleFS.writeText(path: writeURL.path, content: richText))
        XCTAssertEqual(FaberAppleFS.readTextChecked(writeURL.path), "ok\n" + richText)
        XCTAssertEqual(try Data(contentsOf: writeURL), richBytes)
    }

    func testReadTextCheckedDynamicDispatchAndAccessDenialHost() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-apple-checked-dispatch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("note.txt")
        let content = "dispatch\nhello\t§«»"
        try Data(content.utf8).write(to: fileURL)

        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()

        for route in ["apple:fs/read_text_checked", "@faberlang/apple:fs/read_text_checked"] {
            XCTAssertEqual(
                try FaberSermo.open(route, opener: fileURL.path).readText(),
                "ok\n" + content
            )
            XCTAssertEqual(
                try FaberSermo.open(route, opener: dir.appendingPathComponent("absent.txt").path).readText(),
                "missing"
            )
            XCTAssertEqual(
                try FaberSermo.open(route, opener: "").readText(),
                "error\ninvalid path"
            )
            XCTAssertThrowsError(try FaberSermo.open(route, opener: 42).readText()) { error in
                XCTAssertEqual((error as? FaberSermoFault)?.kind, "wrong_type")
            }
            XCTAssertThrowsError(try FaberSermo.open(route, opener: nil).readText()) { error in
                XCTAssertEqual((error as? FaberSermoFault)?.kind, "wrong_type")
            }
        }

        final class AccessDeniedHost: FaberAppleHost, @unchecked Sendable {
            override func apple_fs_read_text_checked(_ path: String) throws -> String {
                FaberAppleFS.readTextChecked(path) { _ in
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
                }
            }
        }

        FaberSermo.reset()
        let deniedHost = AccessDeniedHost(defaultsSuiteName: suiteName)
        deniedHost.install()

        for route in ["apple:fs/read_text_checked", "@faberlang/apple:fs/read_text_checked"] {
            let raw = try FaberSermo.open(route, opener: fileURL.path).readText()
            guard case .error(let reason) = FaberAppleFSReadResult.parse(raw) else {
                XCTFail("expected .error from AccessDeniedHost on \(route), got \(String(reflecting: raw))")
                continue
            }
            XCTAssertFalse(reason.isEmpty)
        }
        XCTAssertEqual(try Data(contentsOf: fileURL), Data(content.utf8))
    }

    func testLifecycleRegistryDeterministicFakeSchedulerAndLateEvents() {
        final class FakeDeliveryQueue: @unchecked Sendable {
            private let lock = NSLock()
            private var queued: [(delivery: FaberAppleLifecycleDelivery, shouldDeliver: @Sendable () -> Bool)] = []
            var delivered: [(route: String, phase: String)] = []

            func enqueue(_ delivery: FaberAppleLifecycleDelivery, shouldDeliver: @escaping @Sendable () -> Bool) {
                lock.lock()
                queued.append((delivery, shouldDeliver))
                lock.unlock()
            }

            var pendingCount: Int {
                lock.lock()
                defer { lock.unlock() }
                return queued.count
            }

            func drainNext() {
                lock.lock()
                guard !queued.isEmpty else {
                    lock.unlock()
                    return
                }
                let item = queued.removeFirst()
                lock.unlock()
                if item.shouldDeliver() {
                    delivered.append((route: item.delivery.route, phase: item.delivery.phase.rawValue))
                }
            }

            func drainLast() {
                lock.lock()
                guard !queued.isEmpty else {
                    lock.unlock()
                    return
                }
                let item = queued.removeLast()
                lock.unlock()
                if item.shouldDeliver() {
                    delivered.append((route: item.delivery.route, phase: item.delivery.phase.rawValue))
                }
            }
        }

        let queue = FakeDeliveryQueue()
        let registry = FaberAppleLifecycleRegistry { delivery, shouldDeliver in
            queue.enqueue(delivery, shouldDeliver: shouldDeliver)
        }

        // Validation rejects empty/whitespace name or route.
        XCTAssertFalse(registry.subscribe(name: "", route: "@test/lc:a"))
        XCTAssertFalse(registry.subscribe(name: "  ", route: "@test/lc:a"))
        XCTAssertFalse(registry.subscribe(name: "main", route: ""))
        XCTAssertFalse(registry.subscribe(name: "main", route: "\t\n"))
        XCTAssertFalse(registry.unsubscribe(name: "  "))
        XCTAssertFalse(registry.unsubscribe(name: "missing"))
        XCTAssertNil(registry.currentPhase())

        // Subscribe before any shell report: no synthetic active emitted.
        XCTAssertTrue(registry.subscribe(name: "main", route: "@test/lc:v1"))
        XCTAssertEqual(queue.pendingCount, 0)

        // Initial inactive & duplicate suppression.
        XCTAssertTrue(registry.report(.inactive))
        XCTAssertFalse(registry.report(.inactive))
        XCTAssertEqual(queue.pendingCount, 1)
        queue.drainNext()
        XCTAssertEqual(queue.delivered.count, 1)
        XCTAssertEqual(queue.delivered[0].route, "@test/lc:v1")
        XCTAssertEqual(queue.delivered[0].phase, "inactive")

        // Out-of-order late event: queue active (seq 2) then background (seq 3), drain seq 3 first.
        XCTAssertTrue(registry.report(.active))
        XCTAssertTrue(registry.report(.background))
        XCTAssertEqual(queue.pendingCount, 2)
        queue.drainLast() // background (seq 3) delivered
        queue.drainNext() // late active (seq 2) must be dropped
        XCTAssertEqual(queue.delivered.map(\.phase), ["inactive", "background"])

        // Subscription replacement drops queued late event for old token and delivers initial current phase to new route.
        XCTAssertTrue(registry.report(.active)) // queued for v1
        XCTAssertTrue(registry.subscribe(name: "main", route: "@test/lc:v2")) // replaces v1, queues initial active for v2
        XCTAssertEqual(queue.pendingCount, 2)
        queue.drainNext() // late v1 event dropped
        queue.drainNext() // v2 initial active delivered
        XCTAssertEqual(queue.delivered.count, 3)
        XCTAssertEqual(queue.delivered[2].route, "@test/lc:v2")
        XCTAssertEqual(queue.delivered[2].phase, "active")

        // Unsubscribe drops queued late event for removed subscription.
        XCTAssertTrue(registry.report(.inactive))
        XCTAssertEqual(queue.pendingCount, 1)
        XCTAssertTrue(registry.unsubscribe(name: "main"))
        XCTAssertFalse(registry.unsubscribe(name: "main"))
        queue.drainNext()
        XCTAssertEqual(queue.delivered.count, 3)

        // Teardown/reset drops pending events even for active subscriptions.
        XCTAssertTrue(registry.subscribe(name: "late", route: "@test/lc:late"))
        XCTAssertEqual(queue.pendingCount, 1)
        registry.reset()
        XCTAssertNil(registry.currentPhase())
        queue.drainNext()
        XCTAssertEqual(queue.delivered.count, 3)
    }

    func testLifecycleRoutesDynamicDispatchMainActorAndReentrancy() throws {
        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()

        // Invalid argument counts & wrong opener types fail with structured faults.
        for route in ["apple:app/subscribe_lifecycle", "@faberlang/apple:app/subscribe_lifecycle"] {
            XCTAssertThrowsError(try FaberSermo.open(route, opener: []).readBool()) { error in
                XCTAssertEqual((error as? FaberSermoFault)?.kind, "invalid_argument")
            }
            XCTAssertThrowsError(try FaberSermo.open(route, opener: ["only-name"]).readBool()) { error in
                XCTAssertEqual((error as? FaberSermoFault)?.kind, "invalid_argument")
            }
            XCTAssertThrowsError(try FaberSermo.open(route, opener: 42).readBool()) { error in
                XCTAssertEqual((error as? FaberSermoFault)?.kind, "wrong_type")
            }
            XCTAssertFalse(try FaberSermo.open(route, opener: ["", "@test/lc:cb"]).readBool())
            XCTAssertFalse(try FaberSermo.open(route, opener: ["sub", "  "]).readBool())
        }
        for route in ["apple:app/unsubscribe_lifecycle", "@faberlang/apple:app/unsubscribe_lifecycle"] {
            XCTAssertThrowsError(try FaberSermo.open(route, opener: 42).readBool()) { error in
                XCTAssertEqual((error as? FaberSermoFault)?.kind, "wrong_type")
            }
            XCTAssertFalse(try FaberSermo.open(route, opener: "missing").readBool())
        }

        // Background-thread phase report serializes callback delivery onto @MainActor.
        final class Capture: @unchecked Sendable {
            var events: [String] = []
            var allOnMain = true
        }
        let capture = Capture()
        let bgDelivered = expectation(description: "lifecycle background report delivered on main thread")
        let reentrantDelivered = expectation(description: "re-entrant unsubscribe succeeds without deadlock")

        FaberSermo.registerRoute("@test/lc:bg") { opener in
            capture.allOnMain = capture.allOnMain && Thread.isMainThread
            let phase = (opener as? String) ?? ""
            capture.events.append(phase)
            if phase == "background" {
                bgDelivered.fulfill()
            } else if phase == "active" {
                // Re-entrant unsubscribe inside callback must not deadlock.
                XCTAssertTrue(FaberAppleApp.unsubscribeLifecycle(name: "bg-sub"))
                reentrantDelivered.fulfill()
            }
            return nil
        }

        XCTAssertTrue(try FaberSermo.open("apple:app/subscribe_lifecycle", opener: ["bg-sub", "@test/lc:bg"]).readBool())
        XCTAssertFalse(FaberAppleApp.reportLifecyclePhase("bogus"))

        DispatchQueue.global(qos: .userInitiated).async {
            XCTAssertTrue(FaberAppleApp.reportLifecyclePhase(.background))
            XCTAssertFalse(FaberAppleApp.reportLifecyclePhase(.background))
        }
        wait(for: [bgDelivered], timeout: 2.0)

        DispatchQueue.global(qos: .userInitiated).async {
            XCTAssertTrue(FaberAppleApp.reportLifecyclePhase(.active))
        }
        wait(for: [reentrantDelivered], timeout: 2.0)

        XCTAssertTrue(capture.allOnMain)
        XCTAssertEqual(capture.events, ["background", "active"])
        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:app/unsubscribe_lifecycle", opener: "bg-sub").readBool())
    }

    func testLifecycleWebSocketStateReconciliationOnResume() throws {
        final class FakeWSAppleHost: FaberAppleHost, @unchecked Sendable {
            var states: [String: String] = ["stream": "open"]
            var reconnectIDs: [String] = []

            override func apple_ws_state(_ id: String) throws -> String {
                states[id] ?? "none"
            }

            override func apple_ws_connect(_ args: [String]) throws -> Bool {
                guard let id = args.first else { return false }
                reconnectIDs.append(id)
                states[id] = "open"
                return true
            }
        }

        let host = FakeWSAppleHost(defaultsSuiteName: suiteName)
        host.install()

        var observedPhases: [String] = []
        FaberSermo.registerRoute("@test/ws:reconcile_lifecycle") { opener in
            let phase = (opener as? String) ?? ""
            observedPhases.append(phase)
            if phase == "active" {
                let current = try FaberSermo.open("apple:ws/state", opener: "stream").readText()
                if current == "closed" || current == "none" {
                    _ = try FaberSermo.open(
                        "apple:ws/connect",
                        opener: ["stream", "wss://example.invalid/ws", "", "@test/ws:msg", "@test/ws:state"]
                    ).readBool()
                }
            }
            return nil
        }

        XCTAssertTrue(try FaberSermo.open(
            "@faberlang/apple:app/subscribe_lifecycle",
            opener: ["ws-reconcile", "@test/ws:reconcile_lifecycle"]
        ).readBool())

        // Initial active sees open socket -> zero reconnects.
        XCTAssertTrue(FaberAppleApp.reportLifecyclePhase(.active))
        XCTAssertEqual(host.reconnectIDs, [])

        // Simulate OS dropping the socket while suspended in background.
        XCTAssertTrue(FaberAppleApp.reportLifecyclePhase(.background))
        host.states["stream"] = "closed"

        // Resuming checks apple:ws/state, detects closed, and reconnects once.
        XCTAssertTrue(FaberAppleApp.reportLifecyclePhase(.active))
        XCTAssertEqual(host.reconnectIDs, ["stream"])

        // Duplicate active is ignored; resuming while already open does not reconnect.
        XCTAssertFalse(FaberAppleApp.reportLifecyclePhase(.active))
        XCTAssertTrue(FaberAppleApp.reportLifecyclePhase(.background))
        XCTAssertTrue(FaberAppleApp.reportLifecyclePhase(.active))
        XCTAssertEqual(host.reconnectIDs, ["stream"])
        XCTAssertEqual(observedPhases, ["active", "background", "active", "background", "active"])

        XCTAssertTrue(try FaberSermo.open("apple:app/unsubscribe_lifecycle", opener: "ws-reconcile").readBool())
    }

    #if os(macOS)
    @MainActor
    func testMacOSAppDelegatePreservesLaunchTerminateAndForwardsLifecycle() {
        var trace: [String] = []
        FaberSermo.registerRoute("@test/mac:launch") { _ in
            trace.append("launch")
            return nil
        }
        FaberSermo.registerRoute("@test/mac:terminate") { _ in
            trace.append("terminate")
            return nil
        }
        FaberSermo.registerRoute("@test/mac:lifecycle") { opener in
            trace.append("lc:\((opener as? String) ?? "")")
            return nil
        }

        XCTAssertTrue(FaberAppleApp.subscribeLifecycle(name: "mac-test", callbackRoute: "@test/mac:lifecycle"))
        let delegate = FaberAppleAppDelegate(
            launchRoute: "@test/mac:launch",
            terminateRoute: "@test/mac:terminate"
        )
        let dummy = Notification(name: Notification.Name("org.faberlang.test"))

        delegate.applicationDidFinishLaunching(dummy)
        delegate.applicationDidBecomeActive(dummy)
        delegate.applicationDidBecomeActive(dummy) // duplicate ignored
        delegate.applicationDidResignActive(dummy)
        delegate.applicationDidHide(dummy)
        delegate.applicationDidBecomeActive(dummy)
        delegate.applicationWillTerminate(dummy)

        XCTAssertEqual(trace, [
            "launch",
            "lc:active",
            "lc:inactive",
            "lc:background",
            "lc:active",
            "terminate",
        ])
    }
    #endif

    func testBiometricsAvailabilityMatrixNeverEvaluatesOrGrantsAccess() throws {
        final class FakeBiometricsContext: FaberAppleBiometricsContext, @unchecked Sendable {
            private let lock = NSLock()
            private let configuredType: FaberAppleBiometryType
            private let configuredCanEvaluate: Bool
            private let configuredError: NSError?
            private var _canEvaluateCalls = 0
            private var _evaluateCalls = 0
            private var _invalidateCalls = 0
            private var _readBiometryBeforeCanEvaluate = false
            private var _policies: [FaberAppleBiometricsPolicy] = []

            var canEvaluateCalls: Int {
                lock.lock(); defer { lock.unlock() }; return _canEvaluateCalls
            }
            var evaluateCalls: Int {
                lock.lock(); defer { lock.unlock() }; return _evaluateCalls
            }
            var invalidateCalls: Int {
                lock.lock(); defer { lock.unlock() }; return _invalidateCalls
            }
            var readBiometryBeforeCanEvaluate: Bool {
                lock.lock(); defer { lock.unlock() }; return _readBiometryBeforeCanEvaluate
            }
            var policies: [FaberAppleBiometricsPolicy] {
                lock.lock(); defer { lock.unlock() }; return _policies
            }

            init(biometryType: FaberAppleBiometryType, canEvaluate: Bool, error: NSError? = nil) {
                self.configuredType = biometryType
                self.configuredCanEvaluate = canEvaluate
                self.configuredError = error
            }

            var biometryType: FaberAppleBiometryType {
                lock.lock()
                if _canEvaluateCalls == 0 {
                    _readBiometryBeforeCanEvaluate = true
                }
                lock.unlock()
                return configuredType
            }

            func canEvaluatePolicy(_ policy: FaberAppleBiometricsPolicy, error: inout NSError?) -> Bool {
                lock.lock()
                _canEvaluateCalls += 1
                _policies.append(policy)
                lock.unlock()
                error = configuredError
                return configuredCanEvaluate
            }

            func evaluatePolicy(
                _ policy: FaberAppleBiometricsPolicy,
                localizedReason: String,
                reply: @escaping @Sendable (Bool, Error?) -> Void
            ) {
                lock.lock()
                _evaluateCalls += 1
                lock.unlock()
                reply(true, nil)
            }

            func invalidate() {
                lock.lock()
                _invalidateCalls += 1
                lock.unlock()
            }
        }

        let cases: [(
            label: String,
            type: FaberAppleBiometryType,
            canEval: Bool,
            error: NSError?,
            expectedAvailable: Bool,
            expectedStatus: FaberAppleBiometricsStatus,
            expectedCode: Int?
        )] = [
            ("available-face-id", .faceID, true, nil, true, .available, nil),
            ("available-touch-id", .touchID, true, nil, true, .available, nil),
            ("available-optic-id", .opticID, true, nil, true, .available, nil),
            ("available-unknown-modality", .unknown, true, nil, true, .available, nil),
            ("can-evaluate-but-none-modality", .none, true, nil, false, .notAvailable, nil),
            (
                "not-available-no-hardware",
                .none,
                false,
                FaberAppleBiometricsContextError(status: .notAvailable, code: -6, message: "No biometric hardware") as NSError,
                false,
                .notAvailable,
                -6
            ),
            (
                "not-enrolled-face-id",
                .faceID,
                false,
                FaberAppleBiometricsContextError(status: .notEnrolled, code: -7, message: "Face ID is not enrolled") as NSError,
                false,
                .notEnrolled,
                -7
            ),
            (
                "passcode-not-set-touch-id",
                .touchID,
                false,
                FaberAppleBiometricsContextError(status: .passcodeNotSet, code: -5, message: "Passcode is not set") as NSError,
                false,
                .passcodeNotSet,
                -5
            ),
            (
                "lockout-face-id",
                .faceID,
                false,
                FaberAppleBiometricsContextError(status: .lockout, code: -8, message: "Biometry is locked out") as NSError,
                false,
                .lockout,
                -8
            ),
            (
                "other-structured-unavailable",
                .faceID,
                false,
                FaberAppleBiometricsContextError(status: .unavailable, code: -9, message: "Invalid context") as NSError,
                false,
                .unavailable,
                -9
            ),
            (
                "defensive-available-error-downgraded",
                .touchID,
                false,
                FaberAppleBiometricsContextError(status: .available, code: -99, message: "  ") as NSError,
                false,
                .unavailable,
                -99
            ),
            (
                "generic-nserror",
                .touchID,
                false,
                NSError(domain: "org.faberlang.test", code: 42, userInfo: [NSLocalizedDescriptionKey: "policy denied"]),
                false,
                .unavailable,
                42
            ),
            ("nil-error-no-hardware", .none, false, nil, false, .notAvailable, nil),
            ("nil-error-with-hardware", .faceID, false, nil, false, .unavailable, nil),
        ]

        for entry in cases {
            let fake = FakeBiometricsContext(
                biometryType: entry.type,
                canEvaluate: entry.canEval,
                error: entry.error
            )
            let result = FaberAppleBiometrics.availability(contextFactory: { fake })
            XCTAssertEqual(result.available, entry.expectedAvailable, entry.label)
            XCTAssertEqual(result.status, entry.expectedStatus, entry.label)
            XCTAssertEqual(result.biometryType, entry.type, entry.label)
            XCTAssertFalse(result.authenticated, "\(entry.label): capability check must never authenticate")
            XCTAssertEqual(result.errorCode, entry.expectedCode, entry.label)
            if entry.expectedAvailable {
                XCTAssertEqual(result.reason, "", entry.label)
            } else {
                XCTAssertFalse(result.reason.isEmpty, "\(entry.label): unavailable reason should be non-empty")
            }

            let parsed = FaberAppleBiometricsAvailability.parse(result.json)
            XCTAssertEqual(parsed, result, "\(entry.label): JSON round-trip mismatch")

            XCTAssertEqual(fake.canEvaluateCalls, 1, entry.label)
            XCTAssertEqual(fake.policies, [.deviceOwnerAuthenticationWithBiometrics], entry.label)
            XCTAssertFalse(fake.readBiometryBeforeCanEvaluate, "\(entry.label): biometryType read before canEvaluatePolicy")
            XCTAssertEqual(fake.evaluateCalls, 0, "\(entry.label): capability check must never call evaluatePolicy")
            XCTAssertEqual(fake.invalidateCalls, 0, entry.label)
        }

        // Malformed or contradictory payloads are rejected by parse(_:).
        let malformedPayloads = [
            "",
            "{bad",
            #"{"authenticated":true,"available":true,"biometry_type":"face_id","reason":"","status":"available"}"#,
            #"{"authenticated":false,"available":true,"biometry_type":"face_id","reason":"","status":"not_enrolled"}"#,
            #"{"authenticated":false,"available":false,"biometry_type":"face_id","reason":"x","status":"available"}"#,
            #"{"authenticated":false,"available":true,"biometry_type":"none","reason":"","status":"available"}"#,
        ]
        for payload in malformedPayloads {
            XCTAssertNil(FaberAppleBiometricsAvailability.parse(payload), "expected nil for \(String(reflecting: payload))")
        }

        // Consecutive queries create a fresh context each time so enrollment changes
        // take effect immediately without stale caching.
        final class EnrollmentToggleBox: @unchecked Sendable {
            private let lock = NSLock()
            var enrolled = false
            var factoryCalls = 0
            func next() -> FakeBiometricsContext {
                lock.lock()
                defer { lock.unlock() }
                factoryCalls += 1
                if enrolled {
                    return FakeBiometricsContext(biometryType: .faceID, canEvaluate: true)
                }
                return FakeBiometricsContext(
                    biometryType: .faceID,
                    canEvaluate: false,
                    error: FaberAppleBiometricsContextError(status: .notEnrolled, code: -7, message: "not enrolled") as NSError
                )
            }
        }
        let toggle = EnrollmentToggleBox()
        let beforeEnroll = FaberAppleBiometrics.availability(contextFactory: { toggle.next() })
        XCTAssertEqual(beforeEnroll.status, .notEnrolled)
        XCTAssertFalse(beforeEnroll.available)
        XCTAssertFalse(beforeEnroll.authenticated)

        toggle.enrolled = true
        let afterEnroll = FaberAppleBiometrics.availability(contextFactory: { toggle.next() })
        XCTAssertEqual(afterEnroll.status, .available)
        XCTAssertTrue(afterEnroll.available)
        XCTAssertEqual(afterEnroll.biometryType, .faceID)
        XCTAssertFalse(afterEnroll.authenticated)

        toggle.enrolled = false
        let afterUnenroll = FaberAppleBiometrics.availability(contextFactory: { toggle.next() })
        XCTAssertEqual(afterUnenroll.status, .notEnrolled)
        XCTAssertFalse(afterUnenroll.available)
        XCTAssertFalse(afterUnenroll.authenticated)
        XCTAssertEqual(toggle.factoryCalls, 3)
    }

    func testBiometricsDispatchAndPlatformDefaultBehavior() throws {
        final class StubContext: FaberAppleBiometricsContext, @unchecked Sendable {
            let biometryType: FaberAppleBiometryType = .faceID
            var evaluateCalls = 0
            func canEvaluatePolicy(_ policy: FaberAppleBiometricsPolicy, error: inout NSError?) -> Bool {
                true
            }
            func evaluatePolicy(
                _ policy: FaberAppleBiometricsPolicy,
                localizedReason: String,
                reply: @escaping @Sendable (Bool, Error?) -> Void
            ) {
                evaluateCalls += 1
                reply(true, nil)
            }
            func invalidate() {}
        }

        // 1. Default host behavior is platform-specific.
        let defaultHost = FaberAppleHost(defaultsSuiteName: suiteName)
        defaultHost.install()
        for route in ["apple:ios/biometrics/availability", "@faberlang/apple:ios/biometrics/availability"] {
            let raw = try FaberSermo.open(route).readText()
            guard let parsed = FaberAppleBiometricsAvailability.parse(raw) else {
                XCTFail("failed to parse default payload from \(route): \(String(reflecting: raw))")
                continue
            }
            XCTAssertFalse(parsed.authenticated)
            #if !os(iOS)
            XCTAssertFalse(parsed.available)
            XCTAssertEqual(parsed.status, .unsupported)
            XCTAssertEqual(parsed.biometryType, .none)
            #else
            // Live LAContext on iOS / iOS Simulator: hardware may be enrolled or not enrolled.
            if parsed.available {
                XCTAssertEqual(parsed.status, .available)
                XCTAssertNotEqual(parsed.biometryType, .none)
            } else {
                XCTAssertNotEqual(parsed.status, .available)
                XCTAssertNotEqual(parsed.status, .unsupported)
            }
            #endif

            // Malformed non-nil openers fail closed with wrong_type.
            for badOpener in [42 as Any, "extra" as Any, ["unexpected"] as Any] {
                XCTAssertThrowsError(try FaberSermo.open(route, opener: badOpener).readText()) { error in
                    XCTAssertEqual((error as? FaberSermoFault)?.kind, "wrong_type")
                }
            }
            // Boxed nil opener is accepted as no argument.
            let nilString: String? = nil
            XCTAssertNotNil(FaberAppleBiometricsAvailability.parse(try FaberSermo.open(route, opener: nilString as Any).readText()))
        }

        // 2. Injected host factory flows through both short and canonical dispatch without prompting.
        FaberSermo.reset()
        let stub = StubContext()
        let injectedHost = FaberAppleHost(defaultsSuiteName: suiteName, biometricsContextFactory: { stub })
        injectedHost.install()
        for route in ["apple:ios/biometrics/availability", "@faberlang/apple:ios/biometrics/availability"] {
            let raw = try FaberSermo.open(route).readText()
            let parsed = FaberAppleBiometricsAvailability.parse(raw)
            XCTAssertEqual(parsed?.available, true)
            XCTAssertEqual(parsed?.status, .available)
            XCTAssertEqual(parsed?.biometryType, .faceID)
            XCTAssertEqual(parsed?.authenticated, false)
        }
        XCTAssertEqual(stub.evaluateCalls, 0)
    }

    #if os(iOS)
    func testBiometricsLocalAuthenticationErrorAndModalityMapping() {
        XCTAssertEqual(FaberAppleBiometrics.mapBiometryType(.none), .none)
        XCTAssertEqual(FaberAppleBiometrics.mapBiometryType(.touchID), .touchID)
        XCTAssertEqual(FaberAppleBiometrics.mapBiometryType(.faceID), .faceID)
        XCTAssertEqual(FaberAppleBiometrics.mapBiometryType(.opticID), .opticID)

        let expectedStatuses: [(LAError.Code, FaberAppleBiometricsStatus)] = [
            (.biometryNotAvailable, .notAvailable),
            (.biometryNotEnrolled, .notEnrolled),
            (.passcodeNotSet, .passcodeNotSet),
            (.biometryLockout, .lockout),
            (.authenticationFailed, .unavailable),
            (.userCancel, .unavailable),
            (.systemCancel, .unavailable),
            (.appCancel, .unavailable),
            (.invalidContext, .unavailable),
        ]

        final class LAErrorContext: FaberAppleBiometricsContext, @unchecked Sendable {
            let biometryType: FaberAppleBiometryType
            let error: NSError
            var evaluateCalls = 0
            init(biometryType: FaberAppleBiometryType, error: NSError) {
                self.biometryType = biometryType
                self.error = error
            }
            func canEvaluatePolicy(_ policy: FaberAppleBiometricsPolicy, error: inout NSError?) -> Bool {
                error = self.error
                return false
            }
            func evaluatePolicy(
                _ policy: FaberAppleBiometricsPolicy,
                localizedReason: String,
                reply: @escaping @Sendable (Bool, Error?) -> Void
            ) {
                evaluateCalls += 1
                reply(false, error)
            }
            func invalidate() {}
        }

        for (code, expectedStatus) in expectedStatuses {
            let err = NSError(domain: LAErrorDomain, code: code.rawValue)
            let fake = LAErrorContext(biometryType: .faceID, error: err)
            let result = FaberAppleBiometrics.availability(contextFactory: { fake })
            XCTAssertFalse(result.available)
            XCTAssertFalse(result.authenticated)
            XCTAssertEqual(result.status, expectedStatus)
            XCTAssertEqual(result.errorCode, code.rawValue)
            XCTAssertEqual(result.biometryType, .faceID)
            XCTAssertFalse(result.reason.isEmpty)
            XCTAssertEqual(fake.evaluateCalls, 0)
        }
    }
    #endif

    // MARK: - apple:json/batch parity & contract tests (#31)

    func testJSONBatchByteExactParityAndUnicode() throws {
        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()

        func legacyBytes(json: String, query: FaberAppleJSON.Query) -> Data {
            let text: String
            switch query.op {
            case .has:
                text = FaberAppleJSON.has(json: json, path: query.path) ? "true" : "false"
            case .get:
                text = FaberAppleJSON.get(json: json, path: query.path)
            case .len:
                text = String(FaberAppleJSON.len(json: json, path: query.path))
            case .raw:
                text = FaberAppleJSON.raw(json: json, path: query.path)
            }
            return Data(text.utf8)
        }

        func encodeOpener(json: String, queries: [FaberAppleJSON.Query]) -> [String] {
            var args: [String] = []
            args.reserveCapacity(1 + queries.count * 2)
            args.append(json)
            for query in queries {
                args.append(query.op.rawValue)
                args.append(query.path)
            }
            return args
        }

        func assertBatchParity(
            _ label: String,
            json: String,
            queries: [FaberAppleJSON.Query],
            file: StaticString = #filePath,
            line: UInt = #line
        ) throws {
            let expectedBytes = queries.map { legacyBytes(json: json, query: $0) }
            let directOut = FaberAppleJSON.batch(json: json, queries: queries)
            let shortOut = try FaberSermo.open(
                "apple:json/batch",
                opener: encodeOpener(json: json, queries: queries)
            ).readValue([String].self)
            let canonOut = try FaberSermo.open(
                "@faberlang/apple:json/batch",
                opener: encodeOpener(json: json, queries: queries)
            ).readValue([String].self)

            XCTAssertEqual(directOut.count, expectedBytes.count, "\(label): direct count mismatch", file: file, line: line)
            XCTAssertEqual(shortOut.count, expectedBytes.count, "\(label): short alias count mismatch", file: file, line: line)
            XCTAssertEqual(canonOut.count, expectedBytes.count, "\(label): canonical alias count mismatch", file: file, line: line)

            for idx in 0..<expectedBytes.count {
                let want = expectedBytes[idx]
                let desc = "\(label)[\(idx)] \(queries[idx].op.rawValue)(\(String(reflecting: queries[idx].path)))"
                XCTAssertEqual(Data(directOut[idx].utf8), want, "\(desc): direct bytes mismatch", file: file, line: line)
                XCTAssertEqual(Data(shortOut[idx].utf8), want, "\(desc): short alias bytes mismatch", file: file, line: line)
                XCTAssertEqual(Data(canonOut[idx].utf8), want, "\(desc): canonical alias bytes mismatch", file: file, line: line)
            }
        }

        // Complex document covering booleans, numbers, null vs missing, arrays/invalid indices,
        // escaped text, slashes, emoji, and unsorted nested object keys.
        let complexDoc = """
        {
          "ok": true,
          "off": false,
          "zero": 0,
          "one": 1,
          "neg": -42,
          "ratio": 3.5,
          "exp": 1.25e2,
          "empty": null,
          "escaped": "hi \\"faber\\" \\\\\\b\\f\\n\\r\\t\\u0007https://a/b — 🚀",
          "nested": { "z": 1, "a": { "d": true, "b": false }, "title": "Salve" },
          "items": [
            { "id": "r1", "tags": ["a", "b"] },
            { "id": "r2", "tags": [] }
          ]
        }
        """
        let complexQueries: [FaberAppleJSON.Query] = [
            .init(op: .has, path: ""),
            .init(op: .has, path: "ok"),
            .init(op: .has, path: "off"),
            .init(op: .has, path: "empty"),
            .init(op: .has, path: "missing"),
            .init(op: .has, path: "empty.child"),
            .init(op: .has, path: "nested..a"),
            .init(op: .has, path: ".ok"),
            .init(op: .has, path: "ok."),
            .init(op: .has, path: "items.0.id"),
            .init(op: .has, path: "items.1.id"),
            .init(op: .has, path: "items.9.id"),
            .init(op: .has, path: "items.-1.id"),
            .init(op: .has, path: "items.nope"),
            .init(op: .has, path: "items.٢.id"),
            .init(op: .has, path: "items.0.id.deeper"),
            .init(op: .get, path: "ok"),
            .init(op: .get, path: "off"),
            .init(op: .get, path: "zero"),
            .init(op: .get, path: "one"),
            .init(op: .get, path: "neg"),
            .init(op: .get, path: "ratio"),
            .init(op: .get, path: "exp"),
            .init(op: .get, path: "empty"),
            .init(op: .get, path: "missing"),
            .init(op: .get, path: "escaped"),
            .init(op: .get, path: "nested"),
            .init(op: .get, path: "items.0.tags.1"),
            .init(op: .get, path: "items.0.tags.2"),
            .init(op: .get, path: "items.-1"),
            .init(op: .len, path: ""),
            .init(op: .len, path: "items"),
            .init(op: .len, path: "items.0.tags"),
            .init(op: .len, path: "items.1.tags"),
            .init(op: .len, path: "nested"),
            .init(op: .len, path: "nested.title"),
            .init(op: .len, path: "empty"),
            .init(op: .len, path: "missing"),
            .init(op: .raw, path: ""),
            .init(op: .raw, path: "nested"),
            .init(op: .raw, path: "nested.a"),
            .init(op: .raw, path: "escaped"),
            .init(op: .raw, path: "empty"),
            .init(op: .raw, path: "missing"),
            .init(op: .raw, path: "items.0.tags"),
            .init(op: .raw, path: "ok"),
            .init(op: .raw, path: "off"),
            .init(op: .raw, path: "zero"),
        ]
        try assertBatchParity("complex", json: complexDoc, queries: complexQueries)

        // Invalid JSON and empty documents.
        let rootQueries: [FaberAppleJSON.Query] = [
            .init(op: .has, path: ""),
            .init(op: .has, path: "ok"),
            .init(op: .get, path: ""),
            .init(op: .get, path: "ok"),
            .init(op: .len, path: ""),
            .init(op: .raw, path: ""),
        ]
        for (label, badDoc) in [
            ("invalid_brace", "{not valid"),
            ("invalid_empty", ""),
            ("invalid_truncated_array", "[1,2"),
            ("invalid_trailing_comma", "{\"a\":1,}"),
        ] {
            try assertBatchParity(label, json: badDoc, queries: rootQueries)
        }

        // JSON fragments.
        for (label, fragment) in [
            ("frag_null", "null"),
            ("frag_true", "true"),
            ("frag_false", "false"),
            ("frag_zero", "0"),
            ("frag_int", "42"),
            ("frag_float", "-3.5"),
            ("frag_string", "\"hello \\\"world\\\"\""),
            ("frag_empty_array", "[]"),
            ("frag_empty_object", "{}"),
        ] {
            try assertBatchParity(label, json: fragment, queries: rootQueries)
        }

        // Alternating NFC / NFD Unicode-equivalent documents with distinct UTF-8 bytes.
        let nfcWord = "caf\u{00E9}"      // 63 61 66 C3 A9
        let nfdWord = "cafe\u{0301}"     // 63 61 66 65 CC 81
        let nfcDoc = "{\"label\":\"\(nfcWord)\",\"nested\":{\"name\":\"na\u{00EF}ve\",\"ok\":true}}"
        let nfdDoc = "{\"label\":\"\(nfdWord)\",\"nested\":{\"name\":\"nai\u{0308}ve\",\"ok\":true}}"

        // Sanity: Swift String considers them equal, while UTF-8 bytes differ.
        XCTAssertEqual(nfcDoc, nfdDoc)
        XCTAssertNotEqual(Data(nfcDoc.utf8), Data(nfdDoc.utf8))

        let unicodeQueries: [FaberAppleJSON.Query] = [
            .init(op: .has, path: "label"),
            .init(op: .get, path: "label"),
            .init(op: .get, path: "nested.name"),
            .init(op: .raw, path: "label"),
            .init(op: .raw, path: "nested"),
            .init(op: .raw, path: ""),
        ]
        var seenNFCGet: Data?
        var seenNFDGet: Data?
        for round in 0..<4 {
            let isNFC = round % 2 == 0
            let doc = isNFC ? nfcDoc : nfdDoc
            try assertBatchParity("unicode_round_\(round)_\(isNFC ? "nfc" : "nfd")", json: doc, queries: unicodeQueries)
            let getBytes = Data(FaberAppleJSON.batch(json: doc, queries: [.init(op: .get, path: "label")])[0].utf8)
            if isNFC {
                seenNFCGet = getBytes
            } else {
                seenNFDGet = getBytes
            }
        }
        XCTAssertEqual(seenNFCGet, Data(nfcWord.utf8))
        XCTAssertEqual(seenNFDGet, Data(nfdWord.utf8))
        XCTAssertNotEqual(seenNFCGet, seenNFDGet)
    }

    func testJSONBatchOrderDuplicatesMissesEmptyAndMalformedOpeners() throws {
        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()

        let doc = #"{"a":"first","b":null,"arr":[10,20],"obj":{"y":2,"x":1}}"#

        // Order, duplicates, and per-item misses in one batch.
        let queries: [FaberAppleJSON.Query] = [
            .init(op: .get, path: "arr.1"),
            .init(op: .get, path: "missing"),
            .init(op: .get, path: "a"),
            .init(op: .has, path: "b"),
            .init(op: .raw, path: "b"),
            .init(op: .get, path: "a"),       // duplicate
            .init(op: .len, path: "arr"),
            .init(op: .len, path: "missing"),
            .init(op: .raw, path: "obj"),
            .init(op: .get, path: "arr.1"),   // duplicate
            .init(op: .has, path: "arr.99"),
            .init(op: .len, path: "arr"),     // duplicate
        ]
        let expected = [
            "20",
            "",
            "first",
            "false",
            "null",
            "first",
            "2",
            "0",
            #"{"x":1,"y":2}"#,
            "20",
            "false",
            "2",
        ]
        let actual = FaberAppleJSON.batch(json: doc, queries: queries)
        XCTAssertEqual(actual.map { Data($0.utf8) }, expected.map { Data($0.utf8) })

        // Empty query list returns [] for valid and invalid JSON without failing.
        XCTAssertEqual(FaberAppleJSON.batch(json: doc, queries: []), [])
        XCTAssertEqual(FaberAppleJSON.batch(json: "{bad", queries: []), [])
        XCTAssertEqual(try FaberSermo.open("apple:json/batch", opener: [doc]).readValue([String].self), [])
        XCTAssertEqual(try FaberSermo.open("@faberlang/apple:json/batch", opener: ["{bad"]).readValue([String].self), [])

        // Malformed openers fail closed on both dynamic aliases.
        for route in ["apple:json/batch", "@faberlang/apple:json/batch"] {
            for badArgs in [
                [],
                [doc, "has"],
                [doc, "get", "a", "len"],
                [doc, "bogus", "a"],
                [doc, "HAS", "a"],
                [doc, "", "a"],
            ] {
                XCTAssertThrowsError(
                    try FaberSermo.open(route, opener: badArgs).readValue([String].self),
                    "\(route) must reject malformed args \(badArgs)"
                ) { error in
                    guard let fault = error as? FaberSermoFault else {
                        return XCTFail("expected FaberSermoFault, got \(error)")
                    }
                    XCTAssertEqual(fault.kind, "invalid_argument")
                }
            }
            for wrongType in [nil as Any?, 42 as Any?, doc as Any?] {
                XCTAssertThrowsError(
                    try FaberSermo.open(route, opener: wrongType).readValue([String].self),
                    "\(route) must reject wrong opener type"
                ) { error in
                    guard let fault = error as? FaberSermoFault else {
                        return XCTFail("expected FaberSermoFault, got \(error)")
                    }
                    XCTAssertEqual(fault.kind, "wrong_type")
                }
            }
        }
    }
}
