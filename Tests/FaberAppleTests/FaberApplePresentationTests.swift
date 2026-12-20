#if os(iOS)
import UIKit
import XCTest
@testable import FaberApple

private final class StubViewController: UIViewController {
    var stubPresentedViewController: UIViewController?
    var stubIsBeingPresented = false
    var stubIsBeingDismissed = false

    override var presentedViewController: UIViewController? {
        stubPresentedViewController
    }

    override var isBeingPresented: Bool {
        stubIsBeingPresented
    }

    override var isBeingDismissed: Bool {
        stubIsBeingDismissed
    }
}

private final class FakeSceneToken: Sendable {}

@MainActor
final class FaberApplePresentationTests: XCTestCase {
    private var sceneStates: [ObjectIdentifier: FaberAppleSceneState] = [:]
    private var notificationCenter: NotificationCenter!
    private var registry: FaberApplePresentationRegistry!

    override func setUp() {
        super.setUp()
        FaberApplePresentationRegistry.shared.unregisterAll()
        sceneStates = [:]
        notificationCenter = NotificationCenter()
        registry = FaberApplePresentationRegistry(
            notificationCenter: notificationCenter
        ) { [weak self] window, _ in
            guard let self else {
                return FaberAppleSceneState(activationState: .unattached, isConnected: false)
            }
            return self.sceneStates[ObjectIdentifier(window)]
                ?? FaberAppleSceneState(activationState: .foregroundActive, isConnected: true)
        }
    }

    override func tearDown() {
        registry.unregisterAll()
        FaberApplePresentationRegistry.shared.unregisterAll()
        registry = nil
        notificationCenter = nil
        sceneStates = [:]
        super.tearDown()
    }

    private func makeActiveWindow(
        rootViewController: UIViewController? = nil,
        omitRoot: Bool = false
    ) -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = omitRoot ? nil : (rootViewController ?? StubViewController())
        window.isHidden = false
        sceneStates[ObjectIdentifier(window)] = FaberAppleSceneState(
            activationState: .foregroundActive,
            isConnected: true
        )
        return window
    }

    private func assertUnavailable(
        _ resolution: FaberApplePresentationResolution,
        equals expected: FaberApplePresentationUnavailableReason,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        switch resolution {
        case .unavailable(let reason):
            XCTAssertEqual(reason, expected, file: file, line: line)
        case .ready(let anchor):
            XCTFail("Expected .unavailable(\(expected)), got .ready(sceneID: \(anchor.sceneID))", file: file, line: line)
        case .busy(let reason):
            XCTFail("Expected .unavailable(\(expected)), got .busy(\(reason))", file: file, line: line)
        }
    }

    private func assertBusy(
        _ resolution: FaberApplePresentationResolution,
        equals expected: FaberApplePresentationBusyReason,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        switch resolution {
        case .busy(let reason):
            XCTAssertEqual(reason, expected, file: file, line: line)
        case .ready(let anchor):
            XCTFail("Expected .busy(\(expected)), got .ready(sceneID: \(anchor.sceneID))", file: file, line: line)
        case .unavailable(let reason):
            XCTFail("Expected .busy(\(expected)), got .unavailable(\(reason))", file: file, line: line)
        }
    }

    func testPublicRegistrationHookAndUnattachedDefaultSafety() {
        let window = makeActiveWindow()

        XCTAssertNil(FaberApplePresentation.register(sceneID: "", window: window))
        XCTAssertNil(FaberApplePresentation.register(sceneID: "   \n\t ", window: window))

        let token = FaberApplePresentation.register(sceneID: "main-scene", window: window)
        XCTAssertNotNil(token)
        XCTAssertEqual(token?.sceneID, "main-scene")

        // Default resolver never invents a scene when `scene` is nil.
        XCTAssertEqual(
            FaberApplePresentationRegistry.defaultSceneStateProvider(window: window, scene: nil),
            FaberAppleSceneState(activationState: .unattached, isConnected: false)
        )

        // Default resolver reflects the registered window's actual UIWindowScene
        // (and never falls back to another scene when a different ID is requested).
        let resolved = FaberApplePresentationRegistry.shared.resolve(sceneID: "main-scene")
        if let attachedScene = window.windowScene {
            switch attachedScene.activationState {
            case .foregroundActive:
                if case .ready(let anchor) = resolved {
                    XCTAssertTrue(anchor.window === window)
                    XCTAssertTrue(anchor.windowScene === attachedScene)
                } else {
                    XCTFail("Expected .ready for foregroundActive UIWindowScene")
                }
            case .background:
                assertUnavailable(resolved, equals: .sceneInBackground)
            case .unattached:
                assertUnavailable(resolved, equals: .sceneDisconnected)
            default:
                assertUnavailable(resolved, equals: .sceneInactive)
            }
        } else {
            assertUnavailable(resolved, equals: .sceneDisconnected)
        }
        assertUnavailable(
            FaberApplePresentationRegistry.shared.resolve(sceneID: "other-unregistered-scene"),
            equals: .missingAnchor
        )

        XCTAssertTrue(FaberApplePresentation.unregister(token: token!))
        XCTAssertFalse(FaberApplePresentation.unregister(token: token!))
        assertUnavailable(
            FaberApplePresentationRegistry.shared.resolve(sceneID: "main-scene"),
            equals: .missingAnchor
        )

        let secondToken = FaberApplePresentation.register(sceneID: "main-scene", window: window)
        XCTAssertNotNil(secondToken)
        XCTAssertTrue(FaberApplePresentation.unregister(sceneID: "main-scene"))
        XCTAssertFalse(FaberApplePresentation.unregister(sceneID: "main-scene"))
    }

    func testInvalidAndMissingSceneIDs() {
        assertUnavailable(registry.resolve(sceneID: ""), equals: .invalidSceneID)
        assertUnavailable(registry.resolve(sceneID: "  \t "), equals: .invalidSceneID)
        assertUnavailable(registry.resolve(sceneID: "unknown-scene"), equals: .missingAnchor)
    }

    func testRegistrationUpdateAndStaleTokenRemoval() {
        let root1 = StubViewController()
        let window1 = makeActiveWindow(rootViewController: root1)
        let root2 = StubViewController()
        let window2 = makeActiveWindow(rootViewController: root2)

        guard let token1 = registry.register(sceneID: "scene-a", window: window1) else {
            return XCTFail("Expected initial registration token")
        }

        if case .ready(let anchor) = registry.resolve(sceneID: "scene-a") {
            XCTAssertEqual(anchor.sceneID, "scene-a")
            XCTAssertTrue(anchor.window === window1)
            XCTAssertTrue(anchor.presenter === root1)
        } else {
            XCTFail("Expected .ready for initial anchor")
        }

        // Replacing the anchor invalidates the old token.
        guard let token2 = registry.register(sceneID: "scene-a", window: window2) else {
            return XCTFail("Expected replacement registration token")
        }
        XCTAssertNotEqual(token1, token2)

        // Late teardown of the previous view must not remove the replacement.
        XCTAssertFalse(registry.unregister(token: token1))
        if case .ready(let anchor) = registry.resolve(sceneID: "scene-a") {
            XCTAssertTrue(anchor.window === window2)
            XCTAssertTrue(anchor.presenter === root2)
        } else {
            XCTFail("Expected replacement anchor to remain active")
        }

        XCTAssertTrue(registry.unregister(token: token2))
        assertUnavailable(registry.resolve(sceneID: "scene-a"), equals: .missingAnchor)
    }

    func testWeakWindowOwnershipAndStalePruning() {
        weak var weakWindow: UIWindow?

        autoreleasepool {
            let transientWindow = makeActiveWindow()
            weakWindow = transientWindow
            let token = registry.register(sceneID: "ephemeral-window", window: transientWindow)
            XCTAssertNotNil(token)
            if case .ready(let anchor) = registry.resolve(sceneID: "ephemeral-window") {
                XCTAssertTrue(anchor.window === transientWindow)
            } else {
                XCTFail("Expected .ready while window is alive")
            }
        }

        XCTAssertNil(weakWindow, "Registry must not strongly retain UIWindow")
        assertUnavailable(registry.resolve(sceneID: "ephemeral-window"), equals: .staleAnchor)
        assertUnavailable(registry.resolve(sceneID: "ephemeral-window"), equals: .missingAnchor)
        XCTAssertEqual(registry.registeredSceneIDs, [])
    }

    func testWeakExplicitPresenterOwnershipNeverFallsBackToRoot() {
        let root = StubViewController()
        let window = makeActiveWindow(rootViewController: root)
        weak var weakPresenter: UIViewController?

        autoreleasepool {
            let transientPresenter = StubViewController()
            weakPresenter = transientPresenter
            let token = registry.register(
                sceneID: "explicit-presenter",
                window: window,
                presenter: transientPresenter
            )
            XCTAssertNotNil(token)
            if case .ready(let anchor) = registry.resolve(sceneID: "explicit-presenter") {
                XCTAssertTrue(anchor.presenter === transientPresenter)
            } else {
                XCTFail("Expected .ready while explicit presenter is alive")
            }
        }

        XCTAssertNil(weakPresenter, "Registry must not strongly retain explicit presenter")
        assertUnavailable(registry.resolve(sceneID: "explicit-presenter"), equals: .staleAnchor)
        assertUnavailable(registry.resolve(sceneID: "explicit-presenter"), equals: .missingAnchor)
    }

    func testTwoScenesRemainStrictlyIsolated() {
        let rootA = StubViewController()
        let windowA = makeActiveWindow(rootViewController: rootA)
        let rootB = StubViewController()
        let windowB = makeActiveWindow(rootViewController: rootB)

        let tokenA = registry.register(sceneID: "scene-a", window: windowA)
        let tokenB = registry.register(sceneID: "scene-b", window: windowB)
        XCTAssertNotNil(tokenA)
        XCTAssertNotNil(tokenB)
        XCTAssertEqual(registry.registeredSceneIDs, ["scene-a", "scene-b"])

        // Both active resolve strictly to their own windows and presenters.
        if case .ready(let anchorA) = registry.resolve(sceneID: "scene-a") {
            XCTAssertTrue(anchorA.window === windowA)
            XCTAssertTrue(anchorA.presenter === rootA)
        } else {
            XCTFail("Expected scene-a to be ready")
        }
        if case .ready(let anchorB) = registry.resolve(sceneID: "scene-b") {
            XCTAssertTrue(anchorB.window === windowB)
            XCTAssertTrue(anchorB.presenter === rootB)
        } else {
            XCTFail("Expected scene-b to be ready")
        }

        // Making scene-a inactive, background, disconnected, hidden, or busy
        // never redirects resolution to active scene-b.
        sceneStates[ObjectIdentifier(windowA)] = FaberAppleSceneState(
            activationState: .foregroundInactive,
            isConnected: true
        )
        assertUnavailable(registry.resolve(sceneID: "scene-a"), equals: .sceneInactive)

        sceneStates[ObjectIdentifier(windowA)] = FaberAppleSceneState(
            activationState: .background,
            isConnected: true
        )
        assertUnavailable(registry.resolve(sceneID: "scene-a"), equals: .sceneInBackground)

        sceneStates[ObjectIdentifier(windowA)] = FaberAppleSceneState(
            activationState: .foregroundActive,
            isConnected: false
        )
        assertUnavailable(registry.resolve(sceneID: "scene-a"), equals: .sceneDisconnected)

        sceneStates[ObjectIdentifier(windowA)] = FaberAppleSceneState(
            activationState: .unattached,
            isConnected: true
        )
        assertUnavailable(registry.resolve(sceneID: "scene-a"), equals: .sceneDisconnected)

        sceneStates[ObjectIdentifier(windowA)] = FaberAppleSceneState(
            activationState: .unknown,
            isConnected: true
        )
        assertUnavailable(registry.resolve(sceneID: "scene-a"), equals: .sceneInactive)

        // Scene-b stays ready throughout.
        if case .ready(let anchorB) = registry.resolve(sceneID: "scene-b") {
            XCTAssertTrue(anchorB.window === windowB)
        } else {
            XCTFail("Expected scene-b to stay ready while scene-a is unavailable")
        }

        // Removing scene-a leaves scene-b unaffected.
        XCTAssertTrue(registry.unregister(sceneID: "scene-a"))
        assertUnavailable(registry.resolve(sceneID: "scene-a"), equals: .missingAnchor)
        if case .ready(let anchorB) = registry.resolve(sceneID: "scene-b") {
            XCTAssertTrue(anchorB.window === windowB)
        } else {
            XCTFail("Expected scene-b to remain ready after scene-a removal")
        }
    }

    func testDisconnectNotificationRemovesMatchingSceneAndPrunesStaleEntries() {
        let sceneTokenA = FakeSceneToken()
        let sceneTokenB = FakeSceneToken()
        let unrelatedToken = FakeSceneToken()

        let windowA = makeActiveWindow()
        let windowB = makeActiveWindow()

        registry.register(sceneID: "scene-a", window: windowA, sceneIdentityOverride: sceneTokenA)
        registry.register(sceneID: "scene-b", window: windowB, sceneIdentityOverride: sceneTokenB)

        weak var weakStaleWindow: UIWindow?
        autoreleasepool {
            let staleWindow = makeActiveWindow()
            weakStaleWindow = staleWindow
            registry.register(sceneID: "stale-scene", window: staleWindow)
        }
        XCTAssertNil(weakStaleWindow)

        // Unrelated disconnect does not remove active scenes, but prunes stale entries.
        notificationCenter.post(name: UIScene.didDisconnectNotification, object: unrelatedToken)
        XCTAssertEqual(registry.registeredSceneIDs, ["scene-a", "scene-b"])

        // Disconnecting scene-a removes only scene-a.
        notificationCenter.post(name: UIScene.didDisconnectNotification, object: sceneTokenA)
        assertUnavailable(registry.resolve(sceneID: "scene-a"), equals: .missingAnchor)
        XCTAssertEqual(registry.registeredSceneIDs, ["scene-b"])

        if case .ready(let anchorB) = registry.resolve(sceneID: "scene-b") {
            XCTAssertTrue(anchorB.window === windowB)
        } else {
            XCTFail("Expected scene-b to remain ready after scene-a disconnects")
        }

        // Background-thread disconnect delivery also removes scene-b on MainActor.
        let disconnected = expectation(description: "background disconnect handled on MainActor")
        DispatchQueue.global(qos: .userInitiated).async { [notificationCenter] in
            notificationCenter?.post(name: UIScene.didDisconnectNotification, object: sceneTokenB)
            DispatchQueue.main.async {
                disconnected.fulfill()
            }
        }
        wait(for: [disconnected], timeout: 2.0)
        XCTAssertEqual(registry.registeredSceneIDs, [])
        assertUnavailable(registry.resolve(sceneID: "scene-b"), equals: .missingAnchor)
    }

    func testWindowVisibilityAndPresenterAttachmentChecks() {
        let hiddenWindow = makeActiveWindow()
        hiddenWindow.isHidden = true
        registry.register(sceneID: "hidden", window: hiddenWindow)
        assertUnavailable(registry.resolve(sceneID: "hidden"), equals: .windowHidden)

        let rootlessWindow = makeActiveWindow(omitRoot: true)
        registry.register(sceneID: "rootless", window: rootlessWindow)
        assertUnavailable(registry.resolve(sceneID: "rootless"), equals: .missingPresenter)

        let hostWindow = makeActiveWindow()
        let detachedPresenter = StubViewController()
        _ = detachedPresenter.view // view is loaded, window is nil (detached)
        registry.register(sceneID: "detached", window: hostWindow, presenter: detachedPresenter)
        assertUnavailable(registry.resolve(sceneID: "detached"), equals: .presenterDetached)

        let otherWindow = makeActiveWindow()
        let foreignPresenter = StubViewController()
        otherWindow.rootViewController = foreignPresenter
        otherWindow.addSubview(foreignPresenter.view)
        registry.register(sceneID: "foreign", window: hostWindow, presenter: foreignPresenter)
        assertUnavailable(registry.resolve(sceneID: "foreign"), equals: .presenterDetached)
    }

    func testExistingPresentationAndTransitionReportBusy() {
        let root = StubViewController()
        let modal = UIViewController()
        let window = makeActiveWindow(rootViewController: root)
        let activeWindowB = makeActiveWindow()

        registry.register(sceneID: "scene-a", window: window)
        registry.register(sceneID: "scene-b", window: activeWindowB)

        root.stubPresentedViewController = modal
        assertBusy(registry.resolve(sceneID: "scene-a"), equals: .existingPresentation)

        // Scene-b stays ready while scene-a is busy.
        if case .ready(let anchorB) = registry.resolve(sceneID: "scene-b") {
            XCTAssertTrue(anchorB.window === activeWindowB)
        } else {
            XCTFail("Expected scene-b to stay ready while scene-a is busy")
        }

        // Clearing presentation restores readiness.
        root.stubPresentedViewController = nil
        if case .ready(let anchorA) = registry.resolve(sceneID: "scene-a") {
            XCTAssertTrue(anchorA.window === window)
            XCTAssertTrue(anchorA.presenter === root)
        } else {
            XCTFail("Expected scene-a to recover after modal dismissal")
        }

        root.stubIsBeingPresented = true
        assertBusy(registry.resolve(sceneID: "scene-a"), equals: .transitionInProgress)
        root.stubIsBeingPresented = false

        root.stubIsBeingDismissed = true
        assertBusy(registry.resolve(sceneID: "scene-a"), equals: .transitionInProgress)
        root.stubIsBeingDismissed = false

        // Existing presentation on parent container of an explicit child presenter reports busy.
        let parent = StubViewController()
        let child = StubViewController()
        parent.addChild(child)
        parent.didMove(toParent: nil)
        child.didMove(toParent: parent)
        parent.stubPresentedViewController = modal
        window.rootViewController = parent
        registry.register(sceneID: "scene-a", window: window, presenter: child)
        assertBusy(registry.resolve(sceneID: "scene-a"), equals: .existingPresentation)

        parent.stubPresentedViewController = nil
        parent.stubIsBeingDismissed = true
        assertBusy(registry.resolve(sceneID: "scene-a"), equals: .transitionInProgress)
        parent.stubIsBeingDismissed = false

        if case .ready(let anchorA) = registry.resolve(sceneID: "scene-a") {
            XCTAssertTrue(anchorA.presenter === child)
        } else {
            XCTFail("Expected child presenter to resolve once parent is idle")
        }
    }

    func testTeardownAndReregistration() {
        let window1 = makeActiveWindow()
        let token1 = registry.register(sceneID: "workspace", window: window1)
        XCTAssertNotNil(token1)
        XCTAssertTrue(registry.unregister(sceneID: "workspace"))
        assertUnavailable(registry.resolve(sceneID: "workspace"), equals: .missingAnchor)

        let window2 = makeActiveWindow()
        let token2 = registry.register(sceneID: "workspace", window: window2)
        XCTAssertNotNil(token2)
        XCTAssertNotEqual(token1, token2)
        if case .ready(let anchor) = registry.resolve(sceneID: "workspace") {
            XCTAssertTrue(anchor.window === window2)
        } else {
            XCTFail("Expected re-registered scene to be ready")
        }
    }
}
#endif
