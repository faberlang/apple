#if os(iOS)
import UIKit
import XCTest
@testable import FaberApple

@MainActor
final class FaberAppleSceneTests: XCTestCase {
    func testAttachMoveAndDetach() {
        let first = UIWindow()
        let second = UIWindow()
        var changes: [String?] = []
        let anchor = FaberAppleSceneAnchor { changes.append($0) }
        anchor.update(window: first, sceneID: "first")
        anchor.update(window: first, sceneID: "first")
        anchor.update(window: second, sceneID: "second")
        anchor.update(window: nil)
        XCTAssertEqual(changes, ["first", nil, "second", nil])
        XCTAssertEqual(FaberApplePresentationRegistry.shared.resolve(sceneID: "first").unavailableReasonForSceneTest, .missingAnchor)
        XCTAssertEqual(FaberApplePresentationRegistry.shared.resolve(sceneID: "second").unavailableReasonForSceneTest, .missingAnchor)
    }

    func testStaleTeardownDoesNotRemoveReplacement() {
        let first = UIWindow()
        let second = UIWindow()
        let old = FaberAppleSceneAnchor { _ in }
        let replacement = FaberAppleSceneAnchor { _ in }
        old.update(window: first, sceneID: "replacement")
        replacement.update(window: second, sceneID: "replacement")
        old.clear()
        XCTAssertNotEqual(FaberApplePresentationRegistry.shared.resolve(sceneID: "replacement").unavailableReasonForSceneTest, .missingAnchor)
        replacement.clear()
        XCTAssertEqual(FaberApplePresentationRegistry.shared.resolve(sceneID: "replacement").unavailableReasonForSceneTest, .missingAnchor)
    }
}

private extension FaberApplePresentationResolution {
    var unavailableReasonForSceneTest: FaberApplePresentationUnavailableReason? {
        if case .unavailable(let reason) = self { return reason }
        return nil
    }
}
#endif
