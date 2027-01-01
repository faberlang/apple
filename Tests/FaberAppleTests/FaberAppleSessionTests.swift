import XCTest
@testable import FaberApple

@MainActor
final class FaberAppleSessionTests: XCTestCase {
    func testPrepareIsIdempotentAndTeardownCleansUp() throws {
        var installs = 0
        var subscriptions = 0
        var unsubscriptions = 0
        let bootstrap = FaberAppleBootstrap { installs += 1 }
        let session = FaberAppleSession(
            bootstrap: bootstrap,
            subscriptionName: "shared",
            subscribe: { subscriptions += 1; return true },
            unsubscribe: { unsubscriptions += 1 }
        )
        let callback: FaberAppleSession.InvalidationHandler = { _ in }

        try session.prepare(onInvalidation: callback)
        try session.prepare(onInvalidation: callback)
        XCTAssertEqual(installs, 1)
        XCTAssertEqual(bootstrap.installCount, 1)
        XCTAssertEqual(subscriptions, 1)
        XCTAssertTrue(session.isObserving)
        XCTAssertTrue(session.isLifecycleSubscribed)

        session.teardown()
        XCTAssertFalse(session.isObserving)
        XCTAssertFalse(session.isLifecycleSubscribed)
        XCTAssertEqual(unsubscriptions, 1)
    }

    func testUnsuccessfulSubscriptionCanRetry() throws {
        var attempts = 0
        let session = FaberAppleSession(
            bootstrap: FaberAppleBootstrap {},
            subscriptionName: "shared",
            subscribe: { attempts += 1; return attempts > 1 },
            unsubscribe: {}
        )
        let callback: FaberAppleSession.InvalidationHandler = { _ in }
        try session.prepare(onInvalidation: callback)
        XCTAssertFalse(session.isLifecycleSubscribed)
        try session.prepare(onInvalidation: callback)
        try session.prepare(onInvalidation: callback)
        XCTAssertTrue(session.isLifecycleSubscribed)
        XCTAssertEqual(attempts, 2)
        session.teardown()
    }

    func testThrownSubscriptionFailurePropagatesAndCanRetry() throws {
        enum Expected: Error { case failed }
        var attempts = 0
        let session = FaberAppleSession(
            bootstrap: FaberAppleBootstrap {},
            subscriptionName: "shared",
            subscribe: {
                attempts += 1
                if attempts == 1 { throw Expected.failed }
                return true
            },
            unsubscribe: {}
        )
        let callback: FaberAppleSession.InvalidationHandler = { _ in }
        XCTAssertThrowsError(try session.prepare(onInvalidation: callback))
        XCTAssertTrue(session.isObserving)
        try session.prepare(onInvalidation: callback)
        XCTAssertTrue(session.isLifecycleSubscribed)
        XCTAssertEqual(attempts, 2)
        session.teardown()
    }

    func testStaleSessionTeardownCannotUnsubscribeNewOwner() throws {
        var unsubscribes = 0
        let bootstrap = FaberAppleBootstrap {}
        func makeSession(_ name: String) -> FaberAppleSession {
            FaberAppleSession(bootstrap: bootstrap, subscriptionName: name, subscribe: { true }, unsubscribe: { unsubscribes += 1 })
        }
        let old = makeSession(" shared\n")
        let current = makeSession("shared")
        let callback: FaberAppleSession.InvalidationHandler = { _ in }
        try old.prepare(onInvalidation: callback)
        try current.prepare(onInvalidation: callback)
        old.teardown()
        XCTAssertEqual(unsubscribes, 0)
        XCTAssertFalse(old.isLifecycleSubscribed)
        XCTAssertTrue(current.isLifecycleSubscribed)
        current.teardown()
        XCTAssertEqual(unsubscribes, 1)
    }

    func testInitialDeliveryMayReenterAndTearDown() throws {
        var subscriptions = 0
        var removals = 0
        let session = FaberAppleSession(
            bootstrap: FaberAppleBootstrap {},
            subscriptionName: "inline",
            subscribe: {
                subscriptions += 1
                if subscriptions == 1 { FaberAppleEvents.notifyUI(topic: "phase") }
                return true
            },
            unsubscribe: { removals += 1 }
        )
        try session.prepare { [weak session] _ in
            try? session?.prepare { _ in }
            session?.teardown()
        }
        XCTAssertEqual(subscriptions, 1)
        XCTAssertEqual(removals, 1)
        XCTAssertFalse(session.isLifecycleSubscribed)
        XCTAssertFalse(session.isObserving)
    }

    func testDistinctSubscriptionsAndObserversHaveIndependentLifetimes() throws {
        var events: [String] = []
        let bootstrap = FaberAppleBootstrap {}
        func make(_ name: String) -> FaberAppleSession {
            FaberAppleSession(bootstrap: bootstrap, subscriptionName: name,
                              subscribe: { true }, unsubscribe: { events.append("removed " + name) })
        }
        let first = make("first")
        let second = make("second")
        try first.prepare { _ in events.append("first") }
        try second.prepare { _ in events.append("second") }
        XCTAssertTrue(first.isLifecycleSubscribed)
        first.teardown()
        FaberAppleEvents.notifyUI(topic: "changed")
        second.teardown()
        XCTAssertEqual(events, ["removed first", "second", "removed second"])
        XCTAssertEqual(bootstrap.installCount, 1)
    }

    func testDeinitUnsubscribes() async throws {
        let didUnsubscribe = expectation(description: "deinit unsubscribes")
        weak var weakSession: FaberAppleSession?
        do {
            let session = FaberAppleSession(
                bootstrap: FaberAppleBootstrap {},
                subscriptionName: "shared",
                subscribe: { true },
                unsubscribe: { didUnsubscribe.fulfill() }
            )
            weakSession = session
            try session.prepare(onInvalidation: { _ in })
        }
        XCTAssertNil(weakSession)
        await fulfillment(of: [didUnsubscribe], timeout: 1)
    }
}
