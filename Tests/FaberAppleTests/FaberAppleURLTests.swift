import Foundation
import XCTest
@testable import FaberApple
import FaberRuntime
#if os(macOS)
import AppKit
#endif

private final class FakeURLDeliveryQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var queued: [(delivery: FaberAppleInboundURLDelivery, shouldDeliver: @Sendable () -> Bool)] = []
    var delivered: [(route: String, event: FaberAppleInboundURLEvent)] = []

    func enqueue(_ delivery: FaberAppleInboundURLDelivery, shouldDeliver: @escaping @Sendable () -> Bool) {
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
            delivered.append((route: item.delivery.route, event: item.delivery.event))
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
            delivered.append((route: item.delivery.route, event: item.delivery.event))
        }
    }

    func drainAll() {
        while pendingCount > 0 {
            drainNext()
        }
    }
}

private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: TimeInterval

    init(_ start: TimeInterval = 100.0) {
        self.current = start
    }

    func now() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(by delta: TimeInterval) {
        lock.lock()
        current += delta
        lock.unlock()
    }
}

final class FaberAppleURLTests: XCTestCase {
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        FaberSermo.reset()
        FaberAppleURL.resetInbound()
        FaberAppleApp.resetLifecycle()
        suiteName = "org.faberlang.apple.url.tests.\(UUID().uuidString)"
    }

    override func tearDown() {
        FaberAppleURL.resetInbound()
        FaberAppleApp.resetLifecycle()
        if let suiteName {
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }
        FaberSermo.reset()
        super.tearDown()
    }

    func testColdStartBufferingStartupOrderingAndNoReplay() {
        let clock = FakeClock()
        let queue = FakeURLDeliveryQueue()
        let registry = FaberAppleInboundURLRegistry(
            dedupWindow: 0.75,
            maxPendingEvents: 3,
            clock: { clock.now() },
            deliver: { delivery, shouldDeliver in
                queue.enqueue(delivery, shouldDeliver: shouldDeliver)
            }
        )

        // Buffer up to capacity (3); oldest drops when a 4th distinct URL arrives.
        XCTAssertTrue(registry.report(rawURL: "faberprobe://dropped", source: .openURL))
        XCTAssertTrue(registry.report(rawURL: "faberprobe://first?a=1%202#f1", source: .openURL))
        // Cross-hook duplicate during cold start is suppressed before buffering.
        XCTAssertFalse(registry.report(rawURL: "faberprobe://first?a=1%202#f1", source: .appDelegate))
        XCTAssertTrue(registry.report(rawURL: "https://example.test/second?x=y%3Dz#f2", source: .universalLink))
        XCTAssertTrue(registry.report(rawURL: "faberprobe://third", source: .openURL))
        XCTAssertEqual(registry.pendingCount(), 3)
        XCTAssertEqual(queue.pendingCount, 0)

        // Invalid subscribe does not drain or flip cold-start state.
        XCTAssertFalse(registry.subscribe(name: "  ", route: "@test/url:v1"))
        XCTAssertFalse(registry.subscribe(name: "main", route: ""))
        XCTAssertEqual(registry.pendingCount(), 3)

        // First valid subscription drains and clears the buffer once in arrival order.
        XCTAssertTrue(registry.subscribe(name: "main", route: "@test/url:v1"))
        XCTAssertEqual(registry.pendingCount(), 0)
        XCTAssertEqual(queue.pendingCount, 3)
        queue.drainAll()

        XCTAssertEqual(queue.delivered.count, 3)
        XCTAssertEqual(queue.delivered.map(\.route), ["@test/url:v1", "@test/url:v1", "@test/url:v1"])
        XCTAssertEqual(
            queue.delivered.map(\.event),
            [
                FaberAppleInboundURLEvent(url: "faberprobe://first?a=1%202#f1", source: .openURL, coldStart: true),
                FaberAppleInboundURLEvent(url: "https://example.test/second?x=y%3Dz#f2", source: .universalLink, coldStart: true),
                FaberAppleInboundURLEvent(url: "faberprobe://third", source: .openURL, coldStart: true),
            ]
        )

        // Second subscription and replacement never replay stale cold-start events.
        XCTAssertTrue(registry.subscribe(name: "secondary", route: "@test/url:v2"))
        XCTAssertTrue(registry.subscribe(name: "main", route: "@test/url:v1-replaced"))
        XCTAssertEqual(queue.pendingCount, 0)
    }

    func testCrossHookDeduplicationVsIntentionalRepeatedOpens() {
        let clock = FakeClock()
        let queue = FakeURLDeliveryQueue()
        let registry = FaberAppleInboundURLRegistry(
            dedupWindow: 0.75,
            clock: { clock.now() },
            deliver: { delivery, shouldDeliver in
                queue.enqueue(delivery, shouldDeliver: shouldDeliver)
            }
        )

        XCTAssertTrue(registry.subscribe(name: "main", route: "@test/url:main"))
        let url = "https://example.test/item/a%20b?token=x%3Dy&k=1#frag%202"

        // 1. Same event arriving across three different hooks within window delivers once.
        XCTAssertTrue(registry.report(rawURL: url, source: .appDelegate))
        clock.advance(by: 0.05)
        XCTAssertFalse(registry.report(rawURL: url, source: .universalLink))
        clock.advance(by: 0.05)
        XCTAssertFalse(registry.report(rawURL: url, source: .openURL))
        queue.drainAll()
        XCTAssertEqual(queue.delivered.count, 1)
        XCTAssertEqual(queue.delivered[0].event.source, "app_delegate")
        XCTAssertFalse(queue.delivered[0].event.coldStart)

        // 2. Intentional repeat from the same hook delivers again and opens a fresh dedup pair.
        clock.advance(by: 0.05)
        XCTAssertTrue(registry.report(rawURL: url, source: .openURL))
        clock.advance(by: 0.05)
        XCTAssertFalse(registry.report(rawURL: url, source: .universalLink))
        queue.drainAll()
        XCTAssertEqual(queue.delivered.count, 2)
        XCTAssertEqual(queue.delivered[1].event.source, "open_url")

        // 3. After dedup window expires, any hook delivers again.
        clock.advance(by: 0.80)
        XCTAssertTrue(registry.report(rawURL: url, source: .universalLink))
        queue.drainAll()
        XCTAssertEqual(queue.delivered.count, 3)
        XCTAssertEqual(queue.delivered[2].event.source, "universal_link")

        // 4. Explicit eventID dedups same-source duplicates inside window and allows distinct IDs across hooks.
        clock.advance(by: 0.01)
        XCTAssertTrue(registry.report(rawURL: url, source: .openURL, eventID: "ev-1"))
        clock.advance(by: 0.01)
        XCTAssertFalse(registry.report(rawURL: url, source: .openURL, eventID: "ev-1"))
        XCTAssertFalse(registry.report(rawURL: url, source: .universalLink, eventID: "ev-1"))
        XCTAssertTrue(registry.report(rawURL: url, source: .universalLink, eventID: "ev-2"))
        queue.drainAll()
        XCTAssertEqual(queue.delivered.count, 5)
    }

    func testReplacementRemovalAndLateEventSuppression() {
        let clock = FakeClock()
        let queue = FakeURLDeliveryQueue()
        let registry = FaberAppleInboundURLRegistry(
            dedupWindow: 0.75,
            clock: { clock.now() },
            deliver: { delivery, shouldDeliver in
                queue.enqueue(delivery, shouldDeliver: shouldDeliver)
            }
        )

        XCTAssertTrue(registry.subscribe(name: "main", route: "@test/url:v1"))
        XCTAssertTrue(registry.report(rawURL: "faberprobe://before-replace", source: .openURL))
        XCTAssertEqual(queue.pendingCount, 1)

        // Replace before queued event executes: late event for v1 must be dropped.
        XCTAssertTrue(registry.subscribe(name: "main", route: "@test/url:v2"))
        queue.drainAll()
        XCTAssertEqual(queue.delivered.count, 0)

        // New event goes only to v2.
        XCTAssertTrue(registry.report(rawURL: "faberprobe://after-replace", source: .openURL))
        queue.drainAll()
        XCTAssertEqual(queue.delivered.count, 1)
        XCTAssertEqual(queue.delivered[0].route, "@test/url:v2")
        XCTAssertEqual(queue.delivered[0].event.url, "faberprobe://after-replace")

        // Out-of-order late event: drain seq 2 before seq 1 -> seq 1 dropped.
        XCTAssertTrue(registry.report(rawURL: "faberprobe://older", source: .openURL))
        XCTAssertTrue(registry.report(rawURL: "faberprobe://newer", source: .openURL))
        XCTAssertEqual(queue.pendingCount, 2)
        queue.drainLast()
        queue.drainNext()
        XCTAssertEqual(queue.delivered.map(\.event.url), ["faberprobe://after-replace", "faberprobe://newer"])

        // Unsubscribe drops pending late event, returns true once, and future events are dropped (not buffered).
        XCTAssertTrue(registry.report(rawURL: "faberprobe://during-removal", source: .openURL))
        XCTAssertTrue(registry.unsubscribe(name: "main"))
        XCTAssertFalse(registry.unsubscribe(name: "main"))
        XCTAssertFalse(registry.unsubscribe(name: "   "))
        queue.drainAll()
        XCTAssertEqual(queue.delivered.count, 2)

        XCTAssertFalse(registry.report(rawURL: "faberprobe://while-unsubscribed", source: .openURL))
        XCTAssertEqual(registry.pendingCount(), 0)
        XCTAssertTrue(registry.subscribe(name: "main", route: "@test/url:v3"))
        XCTAssertEqual(queue.pendingCount, 0)

        // Reset drops pending events even for an active subscription and restores cold-start buffering.
        XCTAssertTrue(registry.report(rawURL: "faberprobe://before-reset", source: .openURL))
        XCTAssertEqual(queue.pendingCount, 1)
        registry.reset()
        queue.drainAll()
        XCTAssertEqual(queue.delivered.count, 2)

        XCTAssertTrue(registry.report(rawURL: "faberprobe://fresh-cold-start", source: .openURL))
        XCTAssertEqual(registry.pendingCount(), 1)
        XCTAssertTrue(registry.subscribe(name: "main", route: "@test/url:v4"))
        queue.drainAll()
        XCTAssertEqual(queue.delivered.count, 3)
        XCTAssertEqual(queue.delivered[2].route, "@test/url:v4")
        XCTAssertEqual(
            queue.delivered[2].event,
            FaberAppleInboundURLEvent(url: "faberprobe://fresh-cold-start", source: .openURL, coldStart: true)
        )
    }

    func testPercentEncodingQueryFragmentAndMalformedInput() {
        let richURLs = [
            "faberprobe://item/a%20b?token=x%3Dy&empty=&list=1%2C2#section%203",
            "https://example.test/caf%C3%A9/path?next=https%3A%2F%2Fother.test%2Fx%3Fa%3D1&plus=a+b#top%20anchor",
            "faberprobe:opaque?key=value%2Fslash#frag",
        ]
        for raw in richURLs {
            let encoded = FaberAppleURL.encodeInboundEvent(
                FaberAppleInboundURLEvent(url: raw, source: .openURL, coldStart: false)
            )
            XCTAssertFalse(encoded.contains("\\/"), "slashes must not be escaped: \(encoded)")
            let decoded = FaberAppleURL.decodeInboundEvent(encoded)
            XCTAssertEqual(decoded?.url, raw)
            XCTAssertEqual(decoded?.source, "open_url")
            XCTAssertEqual(decoded?.coldStart, false)
            XCTAssertEqual(FaberAppleInboundURLRegistry.validateRawURL(raw, source: .openURL), raw)
        }

        let malformedInputs = [
            "",
            "   ",
            "not a url",
            "://missing-scheme",
            "/relative/path?a=1",
            " faberprobe://leading-space",
            "faberprobe://trailing-space ",
            "faberprobe://bad\nnewline",
            "faberprobe://bad\rcr",
            "faberprobe://bad\ttab",
            "faberprobe://bad\0nul",
            "faberprobe://bad\u{7F}del",
        ]
        for bad in malformedInputs {
            XCTAssertNil(
                FaberAppleInboundURLRegistry.validateRawURL(bad, source: .openURL),
                "expected nil for \(String(reflecting: bad))"
            )
            XCTAssertFalse(FaberAppleURL.reportInboundURL(bad, source: .openURL))
        }

        // Universal Link validation requires http/https and a non-empty host.
        XCTAssertNotNil(FaberAppleInboundURLRegistry.validateRawURL("https://example.test/link?a=1#h", source: .universalLink))
        XCTAssertNotNil(FaberAppleInboundURLRegistry.validateRawURL("http://example.test/link", source: .universalLink))
        XCTAssertNil(FaberAppleInboundURLRegistry.validateRawURL("faberprobe://custom", source: .universalLink))
        XCTAssertNil(FaberAppleInboundURLRegistry.validateRawURL("file:///etc/passwd", source: .universalLink))
        XCTAssertNil(FaberAppleInboundURLRegistry.validateRawURL("https://", source: .universalLink))
        XCTAssertNil(FaberAppleInboundURLRegistry.validateRawURL("ftp://example.test/file", source: .universalLink))

        // Outbound open remains unchanged and rejects malformed URLs.
        XCTAssertFalse(FaberAppleURL.open("not a valid url without scheme"))
        XCTAssertFalse(FaberAppleURL.open(""))
    }

    func testSyntheticUniversalLinkUserActivityAndBackgroundMainActorDispatch() throws {
        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()

        // Non-browsing activity and invalid webpageURL are rejected before buffering.
        let nonWeb = NSUserActivity(activityType: "org.faberlang.test.custom")
        nonWeb.webpageURL = URL(string: "https://example.test/ignored")
        XCTAssertFalse(FaberAppleURL.reportUserActivity(nonWeb))

        let emptyWeb = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        XCTAssertFalse(FaberAppleURL.reportUserActivity(emptyWeb))

        // Non-http(s) and hostless Universal Links are rejected by validation even when forwarded directly.
        XCTAssertFalse(FaberAppleURL.reportInboundURL("faberprobe://not-a-universal-link", source: .universalLink))
        XCTAssertFalse(FaberAppleURL.reportInboundURL("https://", source: .universalLink))

        let expectedUL = "https://example.test/u/a%20b?token=secret%3D1&ref=docs#part%202"
        let validUL = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        validUL.webpageURL = URL(string: expectedUL)

        final class Capture: @unchecked Sendable {
            var events: [FaberAppleInboundURLEvent] = []
            var allOnMain = true
        }
        let capture = Capture()
        let firstDelivered = expectation(description: "cold-start Universal Link delivered on main actor")
        let secondDelivered = expectation(description: "background openURL delivered on main actor")

        FaberSermo.registerRoute("@test/url:ul_cb") { opener in
            capture.allOnMain = capture.allOnMain && Thread.isMainThread
            guard let raw = opener as? String,
                  let decoded = FaberAppleURL.decodeInboundEvent(raw)
            else {
                XCTFail("invalid inbound URL payload")
                return nil
            }
            capture.events.append(decoded)
            if capture.events.count == 1 {
                firstDelivered.fulfill()
            } else if capture.events.count == 2 {
                // Re-entrant unsubscribe inside callback must not deadlock.
                XCTAssertTrue(FaberAppleURL.unsubscribeInbound(name: "ul-sub"))
                secondDelivered.fulfill()
            }
            return nil
        }

        // Cold-start Universal Link buffered before subscription, duplicate via openURL suppressed.
        XCTAssertTrue(FaberAppleURL.reportUserActivity(validUL))
        XCTAssertFalse(FaberAppleURL.reportInboundURL(expectedUL, source: .openURL))

        // Subscribe via short route name.
        XCTAssertTrue(try FaberSermo.open(
            "apple:url/subscribe_inbound",
            opener: ["ul-sub", "@test/url:ul_cb"]
        ).readBool())
        wait(for: [firstDelivered], timeout: 2.0)

        let runningURL = "faberprobe://running/ok?p=%2Fhome#end"
        DispatchQueue.global(qos: .userInitiated).async {
            XCTAssertTrue(FaberAppleURL.reportInboundURL(runningURL, source: .openURL))
        }
        wait(for: [secondDelivered], timeout: 2.0)

        XCTAssertTrue(capture.allOnMain)
        XCTAssertEqual(
            capture.events,
            [
                FaberAppleInboundURLEvent(url: expectedUL, source: .universalLink, coldStart: true),
                FaberAppleInboundURLEvent(url: runningURL, source: .openURL, coldStart: false),
            ]
        )
        XCTAssertFalse(try FaberSermo.open("@faberlang/apple:url/unsubscribe_inbound", opener: "ul-sub").readBool())
    }

    func testDynamicDispatchValidationAndThrowingCallbackDoesNotCrash() throws {
        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        host.install()

        for route in ["apple:url/subscribe_inbound", "@faberlang/apple:url/subscribe_inbound"] {
            XCTAssertThrowsError(try FaberSermo.open(route, opener: []).readBool()) { error in
                XCTAssertEqual((error as? FaberSermoFault)?.kind, "invalid_argument")
            }
            XCTAssertThrowsError(try FaberSermo.open(route, opener: ["only-name"]).readBool()) { error in
                XCTAssertEqual((error as? FaberSermoFault)?.kind, "invalid_argument")
            }
            XCTAssertThrowsError(try FaberSermo.open(route, opener: 42).readBool()) { error in
                XCTAssertEqual((error as? FaberSermoFault)?.kind, "wrong_type")
            }
            XCTAssertFalse(try FaberSermo.open(route, opener: ["", "@test/url:cb"]).readBool())
            XCTAssertFalse(try FaberSermo.open(route, opener: ["sub", "  "]).readBool())
        }
        for route in ["apple:url/unsubscribe_inbound", "@faberlang/apple:url/unsubscribe_inbound"] {
            XCTAssertThrowsError(try FaberSermo.open(route, opener: 42).readBool()) { error in
                XCTAssertEqual((error as? FaberSermoFault)?.kind, "wrong_type")
            }
            XCTAssertFalse(try FaberSermo.open(route, opener: "missing").readBool())
        }

        // Throwing callback containing a sensitive URL must be caught cleanly with redacted error logging.
        let threw = expectation(description: "throwing callback executed")
        FaberSermo.registerRoute("@test/url:throws") { opener in
            threw.fulfill()
            throw FaberSermoFault(kind: "app_error", message: "boom \((opener as? String) ?? "")")
        }
        XCTAssertTrue(try FaberSermo.open("@faberlang/apple:url/subscribe_inbound", opener: ["thrower", "@test/url:throws"]).readBool())
        XCTAssertTrue(FaberAppleURL.reportInboundURL("faberprobe://secret?token=do_not_log", source: .openURL))
        wait(for: [threw], timeout: 2.0)
        XCTAssertTrue(try FaberSermo.open("apple:url/unsubscribe_inbound", opener: "thrower").readBool())
    }

    #if os(macOS)
    @MainActor
    func testMacOSAppDelegateForwardsInboundURLsAndUserActivity() {
        var events: [FaberAppleInboundURLEvent] = []
        FaberSermo.registerRoute("@test/mac:url") { opener in
            if let raw = opener as? String, let ev = FaberAppleURL.decodeInboundEvent(raw) {
                events.append(ev)
            }
            return nil
        }

        XCTAssertTrue(FaberAppleURL.subscribeInbound(name: "mac-url", callbackRoute: "@test/mac:url"))
        let delegate = FaberAppleAppDelegate(
            launchRoute: "@test/mac:launch",
            terminateRoute: "@test/mac:terminate"
        )

        let customURL = URL(string: "faberprobe://mac/doc%201?token=mac%3Dtok#sec")!
        delegate.application(NSApplication.shared, open: [customURL])
        // Same URL arriving via SwiftUI onOpenURL inside dedup window is suppressed.
        XCTAssertFalse(FaberAppleURL.reportInboundURL(customURL, source: .openURL))

        let badActivity = NSUserActivity(activityType: "org.faberlang.test.other")
        XCTAssertFalse(delegate.application(NSApplication.shared, continue: badActivity) { _ in })

        let ulURL = URL(string: "https://example.test/mac/link?k=v%201#anchor")!
        let ulActivity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        ulActivity.webpageURL = ulURL
        XCTAssertTrue(delegate.application(NSApplication.shared, continue: ulActivity) { _ in })
        // Duplicate via openURL suppressed.
        XCTAssertFalse(FaberAppleURL.reportInboundURL(ulURL, source: .openURL))

        XCTAssertEqual(
            events,
            [
                FaberAppleInboundURLEvent(url: customURL.absoluteString, source: .appDelegate, coldStart: false),
                FaberAppleInboundURLEvent(url: ulURL.absoluteString, source: .universalLink, coldStart: false),
            ]
        )
    }
    #endif
}
