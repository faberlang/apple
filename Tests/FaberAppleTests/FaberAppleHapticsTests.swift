import Foundation
import XCTest
@testable import FaberApple
import FaberRuntime

#if os(iOS)
import UIKit

@MainActor
private final class SpyHapticsEngine: FaberAppleHapticsEngine {
    enum Event: Equatable {
        case selection
        case impact(FaberAppleHapticsImpactStyle)
        case notification(FaberAppleHapticsNotificationType)
    }

    struct RecordedCall: Equatable {
        let event: Event
        let onMainThread: Bool
    }

    private(set) var calls: [RecordedCall] = []

    func clear() {
        calls.removeAll()
    }

    func selection() {
        MainActor.assertIsolated()
        calls.append(RecordedCall(event: .selection, onMainThread: Thread.isMainThread))
    }

    func impact(_ style: FaberAppleHapticsImpactStyle) {
        MainActor.assertIsolated()
        calls.append(RecordedCall(event: .impact(style), onMainThread: Thread.isMainThread))
    }

    func notification(_ kind: FaberAppleHapticsNotificationType) {
        MainActor.assertIsolated()
        calls.append(RecordedCall(event: .notification(kind), onMainThread: Thread.isMainThread))
    }
}
#endif

final class FaberAppleHapticsCrossPlatformTests: XCTestCase {
    override func setUp() {
        super.setUp()
        FaberSermo.reset()
    }

    override func tearDown() {
        FaberSermo.reset()
        super.tearDown()
    }

    func testResultParseAndWireFormat() {
        XCTAssertEqual(FaberAppleHapticsResult.parse("accepted"), .accepted)
        XCTAssertEqual(FaberAppleHapticsResult.accepted.wireValue, "accepted")
        XCTAssertEqual(
            FaberAppleHapticsResult.parse("rejected\nunsupported"),
            .rejected("unsupported")
        )
        XCTAssertEqual(
            FaberAppleHapticsResult.rejected("invalid_style").wireValue,
            "rejected\ninvalid_style"
        )
        XCTAssertNil(FaberAppleHapticsResult.parse(""))
        XCTAssertNil(FaberAppleHapticsResult.parse("rejected"))
        XCTAssertNil(FaberAppleHapticsResult.parse("rejected\n"))
        XCTAssertNil(FaberAppleHapticsResult.parse("accepted\nextra"))
        XCTAssertNil(FaberAppleHapticsResult.parse("unknown"))
    }

    func testImpactStyleAndNotificationTypeParsing() {
        let expectedImpacts: [(String, FaberAppleHapticsImpactStyle)] = [
            ("light", .light),
            ("medium", .medium),
            ("heavy", .heavy),
            ("soft", .soft),
            ("rigid", .rigid),
        ]
        XCTAssertEqual(FaberAppleHapticsImpactStyle.allCases.count, expectedImpacts.count)
        for (raw, expected) in expectedImpacts {
            XCTAssertEqual(FaberAppleHapticsImpactStyle.parse(raw), expected)
        }
        for invalid in ["", " ", "light ", " light", "LIGHT", "Medium", "ultra", "success", "selection"] {
            XCTAssertNil(FaberAppleHapticsImpactStyle.parse(invalid), "expected invalid impact style: \(invalid)")
        }

        let expectedNotifications: [(String, FaberAppleHapticsNotificationType)] = [
            ("success", .success),
            ("warning", .warning),
            ("error", .error),
        ]
        XCTAssertEqual(FaberAppleHapticsNotificationType.allCases.count, expectedNotifications.count)
        for (raw, expected) in expectedNotifications {
            XCTAssertEqual(FaberAppleHapticsNotificationType.parse(raw), expected)
        }
        for invalid in ["", " ", "success ", " error", "SUCCESS", "Warning", "info", "light", "selection"] {
            XCTAssertNil(FaberAppleHapticsNotificationType.parse(invalid), "expected invalid notification kind: \(invalid)")
        }
    }

    func testInvalidStylesRejectedAcrossAllPlatformsAndRoutes() throws {
        let host = FaberAppleHost()
        host.install()

        let invalidStyles = ["", "   ", "LIGHT", " light", "heavy ", "unknown", "warning"]
        for bad in invalidStyles {
            XCTAssertEqual(FaberAppleHaptics.impact(bad), "rejected\ninvalid_style")
            XCTAssertEqual(try host.apple_ios_haptics_impact(bad), "rejected\ninvalid_style")
            for route in ["apple:ios/haptics/impact", "@faberlang/apple:ios/haptics/impact"] {
                let value = try FaberSermo.open(route, opener: bad).readText()
                XCTAssertEqual(value, "rejected\ninvalid_style", "route=\(route) bad=\(String(reflecting: bad))")
            }
        }

        let invalidNotifications = ["", "   ", "SUCCESS", " error", "warning ", "info", "medium"]
        for bad in invalidNotifications {
            XCTAssertEqual(FaberAppleHaptics.notification(bad), "rejected\ninvalid_style")
            XCTAssertEqual(try host.apple_ios_haptics_notification(bad), "rejected\ninvalid_style")
            for route in ["apple:ios/haptics/notification", "@faberlang/apple:ios/haptics/notification"] {
                let value = try FaberSermo.open(route, opener: bad).readText()
                XCTAssertEqual(value, "rejected\ninvalid_style", "route=\(route) bad=\(String(reflecting: bad))")
            }
        }
    }

    func testDynamicDispatchRejectsMalformedOpenerTypes() {
        let host = FaberAppleHost()
        host.install()

        let routes = [
            "apple:ios/haptics/impact",
            "@faberlang/apple:ios/haptics/impact",
            "apple:ios/haptics/notification",
            "@faberlang/apple:ios/haptics/notification",
        ]
        for route in routes {
            for badOpener in [42 as Any, ["light"] as Any, true as Any] {
                XCTAssertThrowsError(try FaberSermo.open(route, opener: badOpener).readText()) { error in
                    guard let fault = error as? FaberSermoFault else {
                        return XCTFail("Expected FaberSermoFault for \(route), got \(error)")
                    }
                    XCTAssertEqual(fault.kind, "wrong_type", "route=\(route)")
                }
            }
        }
    }

    #if !os(iOS)
    func testUnsupportedPlatformReturnsRejectedWithoutFeedback() throws {
        let host = FaberAppleHost()
        host.install()

        XCTAssertEqual(FaberAppleHaptics.selection(), "rejected\nunsupported")
        XCTAssertEqual(try host.apple_ios_haptics_selection(), "rejected\nunsupported")
        for route in ["apple:ios/haptics/selection", "@faberlang/apple:ios/haptics/selection"] {
            XCTAssertEqual(try FaberSermo.open(route, opener: nil).readText(), "rejected\nunsupported")
        }

        for style in FaberAppleHapticsImpactStyle.allCases {
            XCTAssertEqual(FaberAppleHaptics.impact(style.rawValue), "rejected\nunsupported")
            XCTAssertEqual(try host.apple_ios_haptics_impact(style.rawValue), "rejected\nunsupported")
            for route in ["apple:ios/haptics/impact", "@faberlang/apple:ios/haptics/impact"] {
                XCTAssertEqual(
                    try FaberSermo.open(route, opener: style.rawValue).readText(),
                    "rejected\nunsupported"
                )
            }
        }

        for kind in FaberAppleHapticsNotificationType.allCases {
            XCTAssertEqual(FaberAppleHaptics.notification(kind.rawValue), "rejected\nunsupported")
            XCTAssertEqual(try host.apple_ios_haptics_notification(kind.rawValue), "rejected\nunsupported")
            for route in ["apple:ios/haptics/notification", "@faberlang/apple:ios/haptics/notification"] {
                XCTAssertEqual(
                    try FaberSermo.open(route, opener: kind.rawValue).readText(),
                    "rejected\nunsupported"
                )
            }
        }
    }
    #endif
}

#if os(iOS)
@MainActor
final class FaberAppleHapticsIOSTests: XCTestCase {
    private var spy: SpyHapticsEngine!

    override func setUp() async throws {
        try await super.setUp()
        FaberSermo.reset()
        spy = SpyHapticsEngine()
        FaberAppleHapticsCoordinator.shared.setEngine(spy)
    }

    override func tearDown() async throws {
        FaberAppleHapticsCoordinator.shared.resetEngine()
        spy = nil
        FaberSermo.reset()
        try await super.tearDown()
    }

    func testUIKitEnumMappings() {
        XCTAssertEqual(FaberAppleHapticsImpactStyle.light.uiKitStyle, .light)
        XCTAssertEqual(FaberAppleHapticsImpactStyle.medium.uiKitStyle, .medium)
        XCTAssertEqual(FaberAppleHapticsImpactStyle.heavy.uiKitStyle, .heavy)
        XCTAssertEqual(FaberAppleHapticsImpactStyle.soft.uiKitStyle, .soft)
        XCTAssertEqual(FaberAppleHapticsImpactStyle.rigid.uiKitStyle, .rigid)

        XCTAssertEqual(FaberAppleHapticsNotificationType.success.uiKitType, .success)
        XCTAssertEqual(FaberAppleHapticsNotificationType.warning.uiKitType, .warning)
        XCTAssertEqual(FaberAppleHapticsNotificationType.error.uiKitType, .error)
    }

    func testSelectionImpactAndNotificationMappingsWithSpy() throws {
        let host = FaberAppleHost()
        host.install()

        XCTAssertEqual(FaberAppleHaptics.selection(), "accepted")
        for style in FaberAppleHapticsImpactStyle.allCases {
            XCTAssertEqual(FaberAppleHaptics.impact(style.rawValue), "accepted")
        }
        for kind in FaberAppleHapticsNotificationType.allCases {
            XCTAssertEqual(FaberAppleHaptics.notification(kind.rawValue), "accepted")
        }

        let expectedEvents: [SpyHapticsEngine.Event] = [
            .selection,
            .impact(.light),
            .impact(.medium),
            .impact(.heavy),
            .impact(.soft),
            .impact(.rigid),
            .notification(.success),
            .notification(.warning),
            .notification(.error),
        ]
        XCTAssertEqual(spy.calls.map(\.event), expectedEvents)
        XCTAssertTrue(spy.calls.allSatisfy(\.onMainThread))

        spy.clear()
        for route in ["apple:ios/haptics/selection", "@faberlang/apple:ios/haptics/selection"] {
            XCTAssertEqual(try FaberSermo.open(route, opener: nil).readText(), "accepted")
        }
        for route in ["apple:ios/haptics/impact", "@faberlang/apple:ios/haptics/impact"] {
            XCTAssertEqual(try FaberSermo.open(route, opener: "rigid").readText(), "accepted")
        }
        for route in ["apple:ios/haptics/notification", "@faberlang/apple:ios/haptics/notification"] {
            XCTAssertEqual(try FaberSermo.open(route, opener: "warning").readText(), "accepted")
        }
        XCTAssertEqual(
            spy.calls.map(\.event),
            [.selection, .selection, .impact(.rigid), .impact(.rigid), .notification(.warning), .notification(.warning)]
        )
        XCTAssertTrue(spy.calls.allSatisfy(\.onMainThread))
    }

    func testInvalidStylesProduceZeroSpyEffects() throws {
        let host = FaberAppleHost()
        host.install()

        for bad in ["", " ", "LIGHT", " light", "medium ", "invalid", "error"] {
            XCTAssertEqual(FaberAppleHaptics.impact(bad), "rejected\ninvalid_style")
            XCTAssertEqual(try FaberSermo.open("apple:ios/haptics/impact", opener: bad).readText(), "rejected\ninvalid_style")
            XCTAssertEqual(try FaberSermo.open("@faberlang/apple:ios/haptics/impact", opener: bad).readText(), "rejected\ninvalid_style")
        }

        for bad in ["", " ", "SUCCESS", " error", "warning ", "info", "heavy"] {
            XCTAssertEqual(FaberAppleHaptics.notification(bad), "rejected\ninvalid_style")
            XCTAssertEqual(try FaberSermo.open("apple:ios/haptics/notification", opener: bad).readText(), "rejected\ninvalid_style")
            XCTAssertEqual(try FaberSermo.open("@faberlang/apple:ios/haptics/notification", opener: bad).readText(), "rejected\ninvalid_style")
        }

        XCTAssertTrue(spy.calls.isEmpty, "Invalid requests must produce zero feedback generator calls")
    }

    func testBackgroundCallersMarshalToMainActor() async {
        final class ResultsBox: @unchecked Sendable {
            var results: [String] = []
            var callerWasBackground: [Bool] = []
        }

        let box = ResultsBox()
        let done = expectation(description: "background haptics completed")
        DispatchQueue.global(qos: .userInitiated).async {
            box.callerWasBackground.append(!Thread.isMainThread)
            box.results.append(FaberAppleHaptics.selection())
            box.callerWasBackground.append(!Thread.isMainThread)
            box.results.append(FaberAppleHaptics.impact("heavy"))
            box.callerWasBackground.append(!Thread.isMainThread)
            box.results.append(FaberAppleHaptics.notification("success"))
            done.fulfill()
        }

        await fulfillment(of: [done], timeout: 5.0)
        XCTAssertEqual(box.callerWasBackground, [true, true, true])
        XCTAssertEqual(box.results, ["accepted", "accepted", "accepted"])
        XCTAssertEqual(
            spy.calls,
            [
                SpyHapticsEngine.RecordedCall(event: .selection, onMainThread: true),
                SpyHapticsEngine.RecordedCall(event: .impact(.heavy), onMainThread: true),
                SpyHapticsEngine.RecordedCall(event: .notification(.success), onMainThread: true),
            ]
        )
    }

    func testRealUIKitGeneratorsOnSimulator() async {
        FaberAppleHapticsCoordinator.shared.resetEngine()

        XCTAssertEqual(FaberAppleHaptics.selection(), "accepted")
        for style in FaberAppleHapticsImpactStyle.allCases {
            XCTAssertEqual(FaberAppleHaptics.impact(style.rawValue), "accepted")
        }
        for kind in FaberAppleHapticsNotificationType.allCases {
            XCTAssertEqual(FaberAppleHaptics.notification(kind.rawValue), "accepted")
        }
        XCTAssertEqual(FaberAppleHaptics.impact("bogus"), "rejected\ninvalid_style")
        XCTAssertEqual(FaberAppleHaptics.notification("bogus"), "rejected\ninvalid_style")

        // Exercise real UIKit generators via background caller marshalling as well.
        final class ResultsBox: @unchecked Sendable {
            var results: [String] = []
        }
        let box = ResultsBox()
        let done = expectation(description: "background real UIKit haptics")
        DispatchQueue.global(qos: .userInitiated).async {
            box.results.append(FaberAppleHaptics.selection())
            box.results.append(FaberAppleHaptics.impact("medium"))
            box.results.append(FaberAppleHaptics.notification("error"))
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 5.0)
        XCTAssertEqual(box.results, ["accepted", "accepted", "accepted"])
    }
}
#endif
