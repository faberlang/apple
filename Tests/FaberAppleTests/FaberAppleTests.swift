import Foundation
import XCTest
import FaberApple
import FaberRuntime

final class FaberAppleTests: XCTestCase {
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        FaberSermo.reset()
        suiteName = "org.faberlang.apple.tests.\(UUID().uuidString)"
    }

    override func tearDown() {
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
}
