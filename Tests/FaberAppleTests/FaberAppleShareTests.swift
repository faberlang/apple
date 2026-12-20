import Foundation
import XCTest
@testable import FaberApple
import FaberRuntime

#if os(iOS)
import UIKit

private final class ShareStubViewController: UIViewController {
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

private final class FakeShareSceneToken: Sendable {}

@MainActor
private final class FakeSharePresenter: FaberAppleSharePresenting {
    struct RecordedPresentation {
        let request: FaberAppleSharePresentationRequest
        let onComplete: @Sendable (FaberAppleShareCompletion) -> Void
    }

    var startResult: FaberAppleSharePresentationStartResult = .accepted
    var startResultProvider: ((FaberAppleSharePresentationRequest) -> FaberAppleSharePresentationStartResult)?
    private(set) var presentations: [RecordedPresentation] = []

    func clearRecordedPresentations() {
        presentations.removeAll()
    }

    func present(
        request: FaberAppleSharePresentationRequest,
        onComplete: @escaping @Sendable (FaberAppleShareCompletion) -> Void
    ) -> FaberAppleSharePresentationStartResult {
        presentations.append(RecordedPresentation(request: request, onComplete: onComplete))
        if let provider = startResultProvider {
            return provider(request)
        }
        return startResult
    }
}
#endif

final class FaberAppleShareCrossPlatformTests: XCTestCase {
    override func setUp() {
        super.setUp()
        FaberSermo.reset()
        FaberAppleShare.cancelAll()
    }

    override func tearDown() {
        FaberAppleShare.cancelAll()
        FaberSermo.reset()
        super.tearDown()
    }

    func testShareResultParseAndWireFormat() {
        XCTAssertEqual(FaberAppleShareResult.parse("accepted"), .accepted)
        XCTAssertEqual(FaberAppleShareResult.accepted.wireValue, "accepted")
        XCTAssertEqual(
            FaberAppleShareResult.parse("rejected\nunsupported"),
            .rejected("unsupported")
        )
        XCTAssertEqual(
            FaberAppleShareResult.rejected("invalid_url").wireValue,
            "rejected\ninvalid_url"
        )
        XCTAssertNil(FaberAppleShareResult.parse(""))
        XCTAssertNil(FaberAppleShareResult.parse("rejected"))
        XCTAssertNil(FaberAppleShareResult.parse("rejected\n"))
        XCTAssertNil(FaberAppleShareResult.parse("accepted\nextra"))
        XCTAssertNil(FaberAppleShareResult.parse("unknown"))
    }

    func testShareEventEncodingRoundTrip() throws {
        let event = FaberAppleShareEvent(
            id: "share-42",
            sceneID: "scene-main",
            outcome: "completed",
            completed: true,
            activityType: "com.apple.UIKit.activity.CopyToPasteboard",
            error: ""
        )
        let json = FaberAppleShare.encodeEvent(event)
        XCTAssertEqual(
            json,
            #"{"activity_type":"com.apple.UIKit.activity.CopyToPasteboard","completed":true,"error":"","id":"share-42","outcome":"completed","scene_id":"scene-main"}"#
        )
        let decoded = try JSONDecoder().decode(FaberAppleShareEvent.self, from: Data(json.utf8))
        XCTAssertEqual(decoded, event)
    }

    func testValidationMatrixAcrossPlatforms() {
        let cb = "@test/share:done"
        let cases: [(id: String, scene: String, text: String, url: String, route: String, expected: String)] = [
            ("", "s", "hi", "", cb, "invalid_id"),
            ("   \n", "s", "hi", "", cb, "invalid_id"),
            ("1", "", "hi", "", cb, "invalid_scene_id"),
            ("1", "  \t", "hi", "", cb, "invalid_scene_id"),
            ("1", "s", "hi", "", "", "invalid_callback_route"),
            ("1", "s", "hi", "", "   ", "invalid_callback_route"),
            ("1", "s", "", "", cb, "empty_content"),
            ("1", "s", "  \n", " \t ", cb, "empty_content"),
            ("1", "s", "", "file:///etc/passwd", cb, "invalid_url"),
            ("1", "s", "valid text", "file:///tmp/a.txt", cb, "invalid_url"),
            ("1", "s", "", "/relative/path", cb, "invalid_url"),
            ("1", "s", "", "not a url", cb, "invalid_url"),
            ("1", "s", "", "ftp://example.com/file", cb, "invalid_url"),
            ("1", "s", "", "https://", cb, "invalid_url"),
            ("1", "s", "", "http://", cb, "invalid_url"),
            ("1", "s", "", "mailto:user@example.com", cb, "invalid_url"),
        ]

        var callbackCount = 0
        FaberSermo.registerRoute(cb) { _ in
            callbackCount += 1
            return nil
        }

        for entry in cases {
            let raw = FaberAppleShare.present(
                id: entry.id,
                sceneID: entry.scene,
                text: entry.text,
                url: entry.url,
                callbackRoute: entry.route
            )
            XCTAssertEqual(
                FaberAppleShareResult.parse(raw),
                .rejected(entry.expected),
                "Expected \(entry.expected) for \(entry)"
            )
        }
        XCTAssertEqual(callbackCount, 0)
    }

    func testHostDispatchArgCountAndWrongType() {
        let host = FaberAppleHost()
        host.install()

        for route in ["apple:ios/share", "@faberlang/apple:ios/share"] {
            for badArgs in [[], ["a"], ["a", "b", "c", "d"], ["a", "b", "c", "d", "e", "f"]] {
                XCTAssertThrowsError(try FaberSermo.open(route, opener: badArgs).readText()) { error in
                    guard let fault = error as? FaberSermoFault else {
                        return XCTFail("Expected FaberSermoFault, got \(error)")
                    }
                    XCTAssertEqual(fault.kind, "invalid_argument")
                }
            }
            XCTAssertThrowsError(try FaberSermo.open(route, opener: 42).readText()) { error in
                guard let fault = error as? FaberSermoFault else {
                    return XCTFail("Expected FaberSermoFault, got \(error)")
                }
                XCTAssertEqual(fault.kind, "wrong_type")
            }
        }
    }

    #if !os(iOS)
    func testUnsupportedPathOnNonIOS() throws {
        let host = FaberAppleHost()
        host.install()

        var callbackCount = 0
        let cb = "@test/share:unsupported"
        FaberSermo.registerRoute(cb) { _ in
            callbackCount += 1
            return nil
        }

        let validArgs = ["req-mac-1", "scene-main", "hello", "https://faberlang.org", cb]
        for route in ["apple:ios/share", "@faberlang/apple:ios/share"] {
            let result = try FaberSermo.open(route, opener: validArgs).readText()
            XCTAssertEqual(FaberAppleShareResult.parse(result), .rejected("unsupported"))
        }

        let directResult = try host.apple_ios_share(validArgs)
        XCTAssertEqual(directResult, "rejected\nunsupported")
        XCTAssertEqual(callbackCount, 0)
    }
    #endif
}

#if os(iOS)
@MainActor
final class FaberAppleShareIOSTests: XCTestCase {
    private var sceneStates: [ObjectIdentifier: FaberAppleSceneState] = [:]
    private var notificationCenter: NotificationCenter!
    private var registry: FaberApplePresentationRegistry!
    private var presenter: FakeSharePresenter!
    private var coordinator: FaberAppleShareCoordinator!
    private var dispatchedEvents: [(route: String, event: FaberAppleShareEvent, onMain: Bool)] = []

    override func setUp() {
        super.setUp()
        FaberSermo.reset()
        FaberAppleShare.cancelAll()
        FaberApplePresentationRegistry.shared.unregisterAll()
        sceneStates = [:]
        dispatchedEvents = []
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
        presenter = FakeSharePresenter()
        coordinator = FaberAppleShareCoordinator(
            registry: registry,
            presenter: presenter,
            notificationCenter: notificationCenter
        ) { [weak self] route, payload in
            guard let self else { return }
            let decoded = try? JSONDecoder().decode(FaberAppleShareEvent.self, from: Data(payload.utf8))
            if let decoded {
                self.dispatchedEvents.append((route: route, event: decoded, onMain: Thread.isMainThread))
            } else {
                XCTFail("Failed to decode share event JSON: \(payload)")
            }
        }
    }

    override func tearDown() {
        coordinator.cancelAll()
        registry.unregisterAll()
        FaberAppleShare.cancelAll()
        FaberApplePresentationRegistry.shared.unregisterAll()
        coordinator = nil
        presenter = nil
        registry = nil
        notificationCenter = nil
        sceneStates = [:]
        dispatchedEvents = []
        FaberSermo.reset()
        super.tearDown()
    }

    private func makeActiveWindow(
        rootViewController: UIViewController? = nil,
        omitRoot: Bool = false
    ) -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = omitRoot ? nil : (rootViewController ?? ShareStubViewController())
        window.isHidden = false
        sceneStates[ObjectIdentifier(window)] = FaberAppleSceneState(
            activationState: .foregroundActive,
            isConnected: true
        )
        return window
    }

    private func makeInput(
        id: String = "req-1",
        sceneID: String = "scene-a",
        text: String = "Hello Faber",
        url: String = "https://faberlang.org/docs",
        callbackRoute: String = "@test/share:done"
    ) -> FaberAppleShareValidatedInput {
        guard case .valid(let input) = FaberAppleShare.validate(
            id: id,
            sceneID: sceneID,
            text: text,
            rawURL: url,
            callbackRoute: callbackRoute
        ) else {
            fatalError("Expected valid share input")
        }
        return input
    }

    func testMissingAnchorAndUnavailableSceneStatesRejectWithoutPresenting() {
        XCTAssertEqual(coordinator.present(input: makeInput(sceneID: "missing")), .rejected("missing_anchor"))
        XCTAssertEqual(presenter.presentations.count, 0)
        XCTAssertEqual(coordinator.activeRequestCount, 0)
        XCTAssertTrue(dispatchedEvents.isEmpty)

        let window = makeActiveWindow()
        registry.register(sceneID: "scene-a", window: window)

        sceneStates[ObjectIdentifier(window)] = FaberAppleSceneState(activationState: .foregroundInactive, isConnected: true)
        XCTAssertEqual(coordinator.present(input: makeInput(sceneID: "scene-a")), .rejected("scene_inactive"))

        sceneStates[ObjectIdentifier(window)] = FaberAppleSceneState(activationState: .background, isConnected: true)
        XCTAssertEqual(coordinator.present(input: makeInput(sceneID: "scene-a")), .rejected("scene_in_background"))

        sceneStates[ObjectIdentifier(window)] = FaberAppleSceneState(activationState: .foregroundActive, isConnected: false)
        XCTAssertEqual(coordinator.present(input: makeInput(sceneID: "scene-a")), .rejected("scene_disconnected"))

        sceneStates[ObjectIdentifier(window)] = FaberAppleSceneState(activationState: .foregroundActive, isConnected: true)
        window.isHidden = true
        XCTAssertEqual(coordinator.present(input: makeInput(sceneID: "scene-a")), .rejected("window_hidden"))
        window.isHidden = false

        let rootless = makeActiveWindow(omitRoot: true)
        registry.register(sceneID: "rootless", window: rootless)
        XCTAssertEqual(coordinator.present(input: makeInput(sceneID: "rootless")), .rejected("missing_presenter"))

        let detached = ShareStubViewController()
        _ = detached.view
        registry.register(sceneID: "detached", window: window, presenter: detached)
        XCTAssertEqual(coordinator.present(input: makeInput(sceneID: "detached")), .rejected("presenter_detached"))

        XCTAssertEqual(presenter.presentations.count, 0)
        XCTAssertEqual(coordinator.activeRequestCount, 0)
        XCTAssertTrue(dispatchedEvents.isEmpty)
    }

    func testBusyPresenterAndDuplicateRequestIDRejected() {
        let root = ShareStubViewController()
        let window = makeActiveWindow(rootViewController: root)
        registry.register(sceneID: "scene-a", window: window)

        root.stubPresentedViewController = UIViewController()
        XCTAssertEqual(coordinator.present(input: makeInput()), .rejected("busy_existing_presentation"))
        root.stubPresentedViewController = nil

        root.stubIsBeingPresented = true
        XCTAssertEqual(coordinator.present(input: makeInput()), .rejected("busy_transition_in_progress"))
        root.stubIsBeingPresented = false

        XCTAssertEqual(presenter.presentations.count, 0)

        // Accepting req-1 blocks a duplicate req-1 until completion.
        XCTAssertEqual(coordinator.present(input: makeInput(id: "req-1")), .accepted)
        XCTAssertEqual(coordinator.present(input: makeInput(id: "req-1")), .rejected("duplicate_request"))
        XCTAssertEqual(presenter.presentations.count, 1)
        XCTAssertEqual(coordinator.activeRequestCount, 1)

        presenter.presentations[0].onComplete(FaberAppleShareCompletion(completed: true, activityType: "copy"))
        XCTAssertEqual(coordinator.activeRequestCount, 0)
        XCTAssertEqual(dispatchedEvents.count, 1)

        // After terminal completion, the same ID can be reused for a fresh request.
        XCTAssertEqual(coordinator.present(input: makeInput(id: "req-1")), .accepted)
        XCTAssertEqual(presenter.presentations.count, 2)
    }

    func testSuccessCancelAsyncErrorAndDuplicateCompletionDeliverSingleReply() {
        let window = makeActiveWindow()
        registry.register(sceneID: "scene-a", window: window)

        // 1. Success + duplicate completions -> strictly one completed event.
        XCTAssertEqual(coordinator.present(input: makeInput(id: "ok-1", text: "hi", url: "")), .accepted)
        let first = presenter.presentations[0]
        XCTAssertEqual(first.request.items.count, 1)
        XCTAssertEqual(first.request.items[0] as? String, "hi")
        first.onComplete(FaberAppleShareCompletion(completed: true, activityType: "com.apple.UIKit.activity.CopyToPasteboard"))
        first.onComplete(FaberAppleShareCompletion(completed: false))
        first.onComplete(FaberAppleShareCompletion(completed: false, error: "late error"))
        XCTAssertEqual(dispatchedEvents.count, 1)
        XCTAssertEqual(
            dispatchedEvents[0].event,
            FaberAppleShareEvent(
                id: "ok-1",
                sceneID: "scene-a",
                outcome: "completed",
                completed: true,
                activityType: "com.apple.UIKit.activity.CopyToPasteboard",
                error: ""
            )
        )
        XCTAssertTrue(dispatchedEvents[0].onMain)
        XCTAssertEqual(coordinator.activeRequestCount, 0)

        // 2. User dismissal / cancel + duplicate completion.
        XCTAssertEqual(coordinator.present(input: makeInput(id: "cancel-1", text: "", url: "https://faberlang.org")), .accepted)
        let second = presenter.presentations[1]
        XCTAssertEqual(second.request.items.count, 1)
        XCTAssertEqual((second.request.items[0] as? URL)?.absoluteString, "https://faberlang.org")
        second.onComplete(FaberAppleShareCompletion(completed: false))
        second.onComplete(FaberAppleShareCompletion(completed: true, activityType: "late"))
        XCTAssertEqual(dispatchedEvents.count, 2)
        XCTAssertEqual(
            dispatchedEvents[1].event,
            FaberAppleShareEvent(
                id: "cancel-1",
                sceneID: "scene-a",
                outcome: "cancelled",
                completed: false,
                activityType: "",
                error: ""
            )
        )

        // 3. Asynchronous presentation error after acceptance -> single failed event.
        XCTAssertEqual(coordinator.present(input: makeInput(id: "err-1")), .accepted)
        let third = presenter.presentations[2]
        XCTAssertEqual(third.request.items.count, 2)
        third.onComplete(FaberAppleShareCompletion(completed: false, activityType: "", error: "sheet exploded"))
        third.onComplete(FaberAppleShareCompletion(completed: true, activityType: "ignored"))
        XCTAssertEqual(dispatchedEvents.count, 3)
        XCTAssertEqual(
            dispatchedEvents[2].event,
            FaberAppleShareEvent(
                id: "err-1",
                sceneID: "scene-a",
                outcome: "failed",
                completed: false,
                activityType: "",
                error: "sheet exploded"
            )
        )
        XCTAssertEqual(coordinator.activeRequestCount, 0)
    }

    func testSynchronousPresentationErrorLeavesNoLeakOrCallback() {
        let window = makeActiveWindow()
        registry.register(sceneID: "scene-a", window: window)
        presenter.startResult = .failed("presentation_error")

        XCTAssertEqual(coordinator.present(input: makeInput(id: "sync-fail")), .rejected("presentation_error"))
        XCTAssertEqual(coordinator.activeRequestCount, 0)
        XCTAssertTrue(dispatchedEvents.isEmpty)

        // Even if the faulty presenter later invokes the completion closure, nothing fires.
        presenter.presentations[0].onComplete(FaberAppleShareCompletion(completed: true, activityType: "ghost"))
        XCTAssertTrue(dispatchedEvents.isEmpty)
        XCTAssertEqual(coordinator.activeRequestCount, 0)
    }

    func testLosingSceneNeverRedirectsToAnotherWindow() {
        let sceneTokenA = FakeShareSceneToken()
        let sceneTokenB = FakeShareSceneToken()
        let rootA = ShareStubViewController()
        let windowA = makeActiveWindow(rootViewController: rootA)
        let rootB = ShareStubViewController()
        let windowB = makeActiveWindow(rootViewController: rootB)

        registry.register(sceneID: "scene-a", window: windowA, sceneIdentityOverride: sceneTokenA)
        registry.register(sceneID: "scene-b", window: windowB, sceneIdentityOverride: sceneTokenB)

        // Scene A disconnects before presentation: must reject, never present on Scene B.
        notificationCenter.post(name: UIScene.didDisconnectNotification, object: sceneTokenA)
        XCTAssertEqual(coordinator.present(input: makeInput(id: "lost-a", sceneID: "scene-a")), .rejected("missing_anchor"))
        XCTAssertEqual(presenter.presentations.count, 0)

        // Scene B remains completely usable and presents on windowB/rootB only.
        XCTAssertEqual(coordinator.present(input: makeInput(id: "ok-b", sceneID: "scene-b")), .accepted)
        XCTAssertEqual(presenter.presentations.count, 1)
        XCTAssertTrue(presenter.presentations[0].request.anchor.window === windowB)
        XCTAssertTrue(presenter.presentations[0].request.anchor.presenter === rootB)
        presenter.presentations[0].onComplete(FaberAppleShareCompletion(completed: false))
        XCTAssertEqual(dispatchedEvents.count, 1)
        XCTAssertEqual(dispatchedEvents[0].event.sceneID, "scene-b")
        XCTAssertEqual(dispatchedEvents[0].event.id, "ok-b")
    }

    func testActiveSceneDisconnectFailsOnlyAffectedRequestAndSuppressesLateEvent() {
        let sceneTokenA = FakeShareSceneToken()
        let sceneTokenB = FakeShareSceneToken()
        let windowA = makeActiveWindow()
        let windowB = makeActiveWindow()

        registry.register(sceneID: "scene-a", window: windowA, sceneIdentityOverride: sceneTokenA)
        registry.register(sceneID: "scene-b", window: windowB, sceneIdentityOverride: sceneTokenB)

        XCTAssertEqual(
            coordinator.present(
                input: makeInput(id: "active-a", sceneID: "scene-a", callbackRoute: "@test/share:a"),
                sceneIdentityOverride: sceneTokenA
            ),
            .accepted
        )
        XCTAssertEqual(
            coordinator.present(
                input: makeInput(id: "active-b", sceneID: "scene-b", callbackRoute: "@test/share:b"),
                sceneIdentityOverride: sceneTokenB
            ),
            .accepted
        )
        XCTAssertEqual(coordinator.activeRequestCount, 2)

        // Disconnect scene-a: only active-a fails with scene_disconnected.
        notificationCenter.post(name: UIScene.didDisconnectNotification, object: sceneTokenA)
        XCTAssertEqual(coordinator.activeRequestCount, 1)
        XCTAssertEqual(dispatchedEvents.count, 1)
        XCTAssertEqual(dispatchedEvents[0].route, "@test/share:a")
        XCTAssertEqual(dispatchedEvents[0].event.id, "active-a")
        XCTAssertEqual(dispatchedEvents[0].event.outcome, "failed")
        XCTAssertEqual(dispatchedEvents[0].event.error, "scene_disconnected")

        // Late UIKit completion from scene-a is ignored.
        presenter.presentations[0].onComplete(FaberAppleShareCompletion(completed: true, activityType: "late"))
        XCTAssertEqual(dispatchedEvents.count, 1)

        // scene-b completes independently and correlated to active-b.
        presenter.presentations[1].onComplete(FaberAppleShareCompletion(completed: true, activityType: "copy"))
        XCTAssertEqual(coordinator.activeRequestCount, 0)
        XCTAssertEqual(dispatchedEvents.count, 2)
        XCTAssertEqual(dispatchedEvents[1].route, "@test/share:b")
        XCTAssertEqual(dispatchedEvents[1].event.id, "active-b")
        XCTAssertEqual(dispatchedEvents[1].event.sceneID, "scene-b")
        XCTAssertEqual(dispatchedEvents[1].event.outcome, "completed")
    }

    func testBackgroundCompletionSerializesViaFaberAppleEventsOnMainActor() {
        let window = makeActiveWindow()
        let realEventCoordinator = FaberAppleShareCoordinator(
            registry: registry,
            presenter: presenter,
            notificationCenter: notificationCenter
        )
        registry.register(sceneID: "scene-bg", window: window)

        let delivered = expectation(description: "FaberAppleEvents delivered completion on main thread")
        final class CaptureBox: @unchecked Sendable {
            var onMain = false
            var payload = ""
            var count = 0
        }
        let box = CaptureBox()

        FaberSermo.registerRoute("@test/share:bg_done") { opener in
            box.onMain = Thread.isMainThread
            box.payload = (opener as? String) ?? ""
            box.count += 1
            delivered.fulfill()
            return nil
        }

        XCTAssertEqual(
            realEventCoordinator.present(
                input: makeInput(id: "bg-1", sceneID: "scene-bg", callbackRoute: "@test/share:bg_done")
            ),
            .accepted
        )
        let completion = presenter.presentations[0].onComplete

        DispatchQueue.global(qos: .userInitiated).async {
            completion(FaberAppleShareCompletion(completed: true, activityType: "airdrop"))
            // Duplicate completion from background queue must be dropped.
            completion(FaberAppleShareCompletion(completed: false))
        }

        wait(for: [delivered], timeout: 2.0)

        // Drain main queue once more to confirm no duplicate delivery follows.
        let drained = expectation(description: "drain main queue")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 1.0)

        XCTAssertTrue(box.onMain)
        XCTAssertEqual(box.count, 1)
        let event = try? JSONDecoder().decode(FaberAppleShareEvent.self, from: Data(box.payload.utf8))
        XCTAssertEqual(event?.id, "bg-1")
        XCTAssertEqual(event?.sceneID, "scene-bg")
        XCTAssertEqual(event?.outcome, "completed")
        XCTAssertEqual(event?.completed, true)
        XCTAssertEqual(event?.activityType, "airdrop")
        XCTAssertEqual(realEventCoordinator.activeRequestCount, 0)
    }

    func testTeardownSuppressesLateEventsAndRetainsNoSceneOrWindow() {
        weak var weakWindow: UIWindow?
        weak var weakPresenter: UIViewController?
        weak var weakSceneToken: FakeShareSceneToken?
        var lateCompletion: (@Sendable (FaberAppleShareCompletion) -> Void)?

        autoreleasepool {
            let transientWindow = makeActiveWindow()
            let transientPresenter = ShareStubViewController()
            transientWindow.rootViewController = transientPresenter
            let transientSceneToken = FakeShareSceneToken()

            weakWindow = transientWindow
            weakPresenter = transientPresenter
            weakSceneToken = transientSceneToken

            registry.register(
                sceneID: "ephemeral",
                window: transientWindow,
                presenter: transientPresenter,
                sceneIdentityOverride: transientSceneToken
            )
            XCTAssertEqual(
                coordinator.present(
                    input: makeInput(id: "eph-1", sceneID: "ephemeral"),
                    sceneIdentityOverride: transientSceneToken
                ),
                .accepted
            )
            lateCompletion = presenter.presentations[0].onComplete
            presenter.clearRecordedPresentations()
        }

        XCTAssertNil(weakWindow, "Share coordinator must not retain UIWindow")
        XCTAssertNil(weakPresenter, "Share coordinator must not retain presenter")
        XCTAssertNil(weakSceneToken, "Share coordinator must not retain scene identity")

        coordinator.cancelAll()
        XCTAssertEqual(coordinator.activeRequestCount, 0)

        lateCompletion?(FaberAppleShareCompletion(completed: true, activityType: "late"))
        XCTAssertTrue(dispatchedEvents.isEmpty)
    }

    func testConfigurePopoverProvidesValidAnchorOnIPad() {
        let root = ShareStubViewController()
        let window = makeActiveWindow(rootViewController: root)
        _ = root.view
        window.addSubview(root.view)
        root.view.frame = CGRect(x: 0, y: 0, width: 820, height: 1180)
        let anchor = FaberApplePresentationAnchor(sceneID: "ipad-scene", window: window, presenter: root)

        let controller = UIActivityViewController(activityItems: ["Faber iPad"], applicationActivities: nil)
        FaberAppleShare.configurePopover(on: controller, anchor: anchor)

        if UIDevice.current.userInterfaceIdiom == .pad {
            guard let popover = controller.popoverPresentationController else {
                return XCTFail("Expected popoverPresentationController on iPad")
            }
            XCTAssertTrue(popover.sourceView === root.view)
            XCTAssertGreaterThan(popover.sourceRect.width, 0)
            XCTAssertGreaterThan(popover.sourceRect.height, 0)
            XCTAssertEqual(popover.permittedArrowDirections, [])
        }
    }

    func testRealUIActivityViewControllerPresentAndCancelOnSimulator() throws {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let sceneSummary = scenes.map { "state=\($0.activationState.rawValue),windows=\($0.windows.count)" }.joined(separator: "; ")
        guard let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        else {
            throw XCTSkip("No UIWindowScene available in test host (scenes: \(sceneSummary))")
        }
        print("SIM_SHARE_SCENE: \(sceneSummary)")

        let previousKeyWindow = activeScene.windows.first(where: { $0.isKeyWindow })
        let testWindow = UIWindow(windowScene: activeScene)
        let root = UIViewController()
        root.view.backgroundColor = .systemBackground
        testWindow.rootViewController = root
        testWindow.makeKeyAndVisible()

        let sceneID = "sim-share-\(UUID().uuidString)"
        let token = FaberApplePresentation.register(sceneID: sceneID, window: testWindow, presenter: root)
        XCTAssertNotNil(token)

        defer {
            if let token {
                FaberApplePresentation.unregister(token: token)
            }
            FaberAppleShare.cancelAll()
            testWindow.isHidden = true
            testWindow.rootViewController = nil
            previousKeyWindow?.makeKey()
        }

        let callbackRoute = "@test/share:real_cancel"
        let completed = expectation(description: "UIActivityViewController completion callback delivered")
        final class ResultBox: @unchecked Sendable {
            var count = 0
            var onMain = false
            var event: FaberAppleShareEvent?
        }
        let box = ResultBox()

        FaberSermo.registerRoute(callbackRoute) { opener in
            box.count += 1
            box.onMain = Thread.isMainThread
            if let json = opener as? String {
                box.event = try? JSONDecoder().decode(FaberAppleShareEvent.self, from: Data(json.utf8))
            }
            completed.fulfill()
            return nil
        }

        let requestID = "sim-req-\(UUID().uuidString)"
        let rawResult = FaberAppleShare.present(
            id: requestID,
            sceneID: sceneID,
            text: "Hello from Faber Simulator",
            url: "https://faberlang.org",
            callbackRoute: callbackRoute
        )
        XCTAssertEqual(FaberAppleShareResult.parse(rawResult), .accepted)

        let presentedAppeared = expectation(description: "UIActivityViewController presented")
        func pollPresented(attemptsRemaining: Int) {
            if root.presentedViewController is UIActivityViewController {
                presentedAppeared.fulfill()
            } else if attemptsRemaining > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50)) {
                    pollPresented(attemptsRemaining: attemptsRemaining - 1)
                }
            }
        }
        pollPresented(attemptsRemaining: 40)
        wait(for: [presentedAppeared], timeout: 3.0)

        guard let shareSheet = root.presentedViewController as? UIActivityViewController else {
            return XCTFail("Expected UIActivityViewController to be presented")
        }
        if UIDevice.current.userInterfaceIdiom == .pad {
            guard let popover = shareSheet.popoverPresentationController else {
                return XCTFail("Expected valid popoverPresentationController on iPad")
            }
            XCTAssertNotNil(popover.sourceView)
            XCTAssertGreaterThan(popover.sourceRect.width, 0)
            XCTAssertGreaterThan(popover.sourceRect.height, 0)
        }

        // Verify busy rejection while the real sheet is presented.
        let busyResult = FaberAppleShare.present(
            id: "busy-\(UUID().uuidString)",
            sceneID: sceneID,
            text: "Second attempt",
            callbackRoute: callbackRoute
        )
        XCTAssertEqual(FaberAppleShareResult.parse(busyResult), .rejected("busy_existing_presentation"))

        let dismissed = expectation(description: "UIActivityViewController dismissed")
        shareSheet.dismiss(animated: false) {
            dismissed.fulfill()
        }
        wait(for: [dismissed, completed], timeout: 5.0)

        XCTAssertNil(root.presentedViewController)
        XCTAssertEqual(box.count, 1)
        XCTAssertTrue(box.onMain)
        XCTAssertEqual(box.event?.id, requestID)
        XCTAssertEqual(box.event?.sceneID, sceneID)
        XCTAssertEqual(box.event?.outcome, "cancelled")
        XCTAssertEqual(box.event?.completed, false)
    }
}
#endif
