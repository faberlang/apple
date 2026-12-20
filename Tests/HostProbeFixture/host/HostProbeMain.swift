import Foundation
import FaberApple
import FaberRuntime

/// Conform the real `FaberAppleHost` directly to the generated `FaberHost` protocol.
extension FaberAppleHost: FaberHost {}

struct RouteProbeContext {
    let tempDir: URL
    let host: FaberAppleHost
    let suiteName: String
}

struct RouteProbeExecution {
    /// Expected unique payload produced by the case (must differ from `wrapperFallback`).
    let expected: String
    /// Opener value passed to `FaberSermo.open` for direct `FaberAppleHost.dispatch` checks.
    let validOpener: Any?
    /// Optional per-check setup executed immediately before invoking a dynamic route open.
    let prepareDynamic: () -> Void
    /// Invoke the generated Faber wrapper function.
    let invokeWrapper: () throws -> String
    /// Invoke the generated Faber-served `answer` route via `FaberSermo.answer`.
    let invokeAnswerRoute: () throws -> String
    /// Read the typed result from a `FaberSermo` conversation opened on the route.
    let readResult: (FaberSermo) throws -> String

    init(
        expected: String,
        validOpener: Any?,
        prepareDynamic: @escaping () -> Void = {},
        invokeWrapper: @escaping () throws -> String,
        invokeAnswerRoute: @escaping () throws -> String,
        readResult: @escaping (FaberSermo) throws -> String
    ) {
        self.expected = expected
        self.validOpener = validOpener
        self.prepareDynamic = prepareDynamic
        self.invokeWrapper = invokeWrapper
        self.invokeAnswerRoute = invokeAnswerRoute
        self.readResult = readResult
    }
}

struct RouteProbeCase {
    let name: String
    let shortRoute: String
    let canonicalRoute: String
    let answerRoute: String
    let wrapperFallback: String
    let wrongOpener: Any?
    let prepare: (RouteProbeContext) throws -> RouteProbeExecution
}

@main
struct HostProbeCLI {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        let caseFilter = parseCaseFilter(args)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-apple-host-probe-\(UUID().uuidString)", isDirectory: true)
        let suiteName = "org.faberlang.apple.hostprobe.\(UUID().uuidString)"
        defer {
            FaberSermo.reset()
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        } catch {
            fputs("ERROR: failed to create temp directory \(tempDir.path): \(error)\n", stderr)
            exit(1)
        }

        let host = FaberAppleHost(defaultsSuiteName: suiteName)
        let context = RouteProbeContext(tempDir: tempDir, host: host, suiteName: suiteName)

        let allCases = makeRouteCases()
        let selectedCases: [RouteProbeCase]
        if let caseFilter {
            selectedCases = allCases.filter {
                $0.name == caseFilter || $0.shortRoute == caseFilter || $0.canonicalRoute == caseFilter
            }
            guard !selectedCases.isEmpty else {
                fputs("ERROR: unknown probe case '\(caseFilter)'\n", stderr)
                exit(2)
            }
        } else {
            selectedCases = allCases
        }

        var passed = 0
        var failed = 0

        func record(_ label: String, _ body: () throws -> Void) {
            FaberSermo.reset()
            FaberAppleApp.resetLifecycle()
            defer {
                FaberAppleApp.resetLifecycle()
                FaberSermo.reset()
            }
            do {
                try body()
                print("PASS [\(label)]")
                passed += 1
            } catch {
                fputs("FAIL [\(label)] \(error)\n", stderr)
                failed += 1
            }
        }

        for probeCase in selectedCases {
            let execution: RouteProbeExecution
            do {
                execution = try probeCase.prepare(context)
            } catch {
                fputs("FAIL [\(probeCase.name) :: prepare] \(error)\n", stderr)
                failed += 1
                continue
            }

            // 1. Generated Faber wrapper via `faberInstallRoutes()` + `installFaberHost(host)`.
            record("\(probeCase.name) :: generated-wrapper") {
                try expect(
                    execution.expected != probeCase.wrapperFallback,
                    "probe expected payload must differ from wrapper fallback \(String(reflecting: probeCase.wrapperFallback))"
                )
                faberInstallRoutes()
                installFaberHost(host)
                let actual = try execution.invokeWrapper()
                try expectEqual(actual, execution.expected)
            }

            // 2. Generated Faber-served `answer` route calling through to the generated host binding.
            record("\(probeCase.name) :: generated-answer") {
                faberInstallRoutes()
                installFaberHost(host)
                let actual = try execution.invokeAnswerRoute()
                try expectEqual(actual, execution.expected)
            }

            // 3. Generated `installFaberHost` rejects a wrong opener type.
            record("\(probeCase.name) :: generated-wrong-opener") {
                installFaberHost(host)
                try expectFault(kind: "wrong_type") {
                    _ = try execution.readResult(
                        FaberSermo.open(probeCase.canonicalRoute, opener: probeCase.wrongOpener)
                    )
                }
            }

            // 4. Isolated dynamic `FaberAppleHost.dispatch` via short `apple:` route name.
            record("\(probeCase.name) :: dynamic-short") {
                host.install()
                execution.prepareDynamic()
                let actual = try execution.readResult(
                    FaberSermo.open(probeCase.shortRoute, opener: execution.validOpener)
                )
                try expectEqual(actual, execution.expected)
            }

            // 5. Isolated dynamic `FaberAppleHost.dispatch` via canonical `@faberlang/apple:` route name.
            record("\(probeCase.name) :: dynamic-canonical") {
                host.install()
                execution.prepareDynamic()
                let actual = try execution.readResult(
                    FaberSermo.open(probeCase.canonicalRoute, opener: execution.validOpener)
                )
                try expectEqual(actual, execution.expected)
            }

            // 6. Isolated dynamic `FaberAppleHost.dispatch` rejects wrong opener via short `apple:` name.
            record("\(probeCase.name) :: dynamic-wrong-opener-short") {
                host.install()
                try expectFault(kind: "wrong_type") {
                    _ = try execution.readResult(
                        FaberSermo.open(probeCase.shortRoute, opener: probeCase.wrongOpener)
                    )
                }
            }

            // 7. Isolated dynamic `FaberAppleHost.dispatch` rejects wrong opener via canonical name.
            record("\(probeCase.name) :: dynamic-wrong-opener-canonical") {
                host.install()
                try expectFault(kind: "wrong_type") {
                    _ = try execution.readResult(
                        FaberSermo.open(probeCase.canonicalRoute, opener: probeCase.wrongOpener)
                    )
                }
            }

            // 8. Isolated dynamic `FaberAppleHost.dispatch` fails closed on unknown route name.
            record("\(probeCase.name) :: dynamic-unknown-route") {
                host.install()
                try expectFault(kind: "unavailable") {
                    _ = try execution.readResult(
                        FaberSermo.open(probeCase.canonicalRoute + "_unknown", opener: execution.validOpener)
                    )
                }
            }

            // 9. Absent host fails closed on direct open, and wrapper fallback cannot match expected payload.
            record("\(probeCase.name) :: absent-host-fails-closed") {
                faberInstallRoutes()
                try expectFault(kind: "unavailable") {
                    _ = try execution.readResult(
                        FaberSermo.open(probeCase.canonicalRoute, opener: execution.validOpener)
                    )
                }
                let fallbackActual = try execution.invokeWrapper()
                try expectEqual(fallbackActual, probeCase.wrapperFallback)
                try expect(
                    fallbackActual != execution.expected,
                    "wrapper fallback unexpectedly matched expected payload"
                )
            }
        }

        if selectedCases.contains(where: { $0.name == "apple:fs/read_text_checked" }) {
            verifyReadTextCheckedMatrix(context: context, record: record)
        }
        if selectedCases.contains(where: { $0.name == "apple:ios/share" }) {
            verifyIOSShareMatrix(context: context, record: record)
        }

        if selectedCases.contains(where: {
            $0.name == "apple:app/subscribe_lifecycle" || $0.name == "apple:app/unsubscribe_lifecycle"
        }) {
            verifyLifecycleCallbackMatrix(context: context, record: record)
        }

        if failed > 0 {
            fputs("Host probe failed: \(failed) failure(s), \(passed) pass(es) across \(selectedCases.count) case(s).\n", stderr)
            exit(1)
        }
        print("Host probe passed: \(selectedCases.count) case(s), \(passed) check(s).")
    }

    private static func parseCaseFilter(_ args: [String]) -> String? {
        if args.isEmpty {
            return nil
        }
        if args.count == 2, args[0] == "--case" {
            return args[1]
        }
        fputs("ERROR: invalid arguments '\(args.joined(separator: " "))' (expected optional --case <name>)\n", stderr)
        exit(2)
    }

    /// Registered route cases. Add new `apple:*` route cases here after updating `src/apple.fab` and `src/main.fab`.
    private static func makeRouteCases() -> [RouteProbeCase] {
        [
            RouteProbeCase(
                name: "apple:fs/read_text",
                shortRoute: "apple:fs/read_text",
                canonicalRoute: "@faberlang/apple:fs/read_text",
                answerRoute: "@faberlang/apple-host-probe:read_text",
                wrapperFallback: "",
                wrongOpener: 42,
                prepare: { ctx in
                    let unique = "faber-host-probe-\(UUID().uuidString)-salve-café\nline-two"
                    let fileURL = ctx.tempDir.appendingPathComponent("read-text-\(UUID().uuidString).txt")
                    try Data(unique.utf8).write(to: fileURL)
                    let path = fileURL.path
                    return RouteProbeExecution(
                        expected: unique,
                        validOpener: path,
                        invokeWrapper: {
                            probe_read_text(path: path)
                        },
                        invokeAnswerRoute: {
                            guard let value = try FaberSermo.answer("@faberlang/apple-host-probe:read_text", opener: path) as? String else {
                                throw ProbeError(message: "answer route did not return String")
                            }
                            return value
                        },
                        readResult: { sermo in
                            try sermo.readText()
                        }
                    )
                }
            ),
            RouteProbeCase(
                name: "apple:fs/read_text_checked",
                shortRoute: "apple:fs/read_text_checked",
                canonicalRoute: "@faberlang/apple:fs/read_text_checked",
                answerRoute: "@faberlang/apple-host-probe:read_text_checked",
                wrapperFallback: "error\nhost unavailable",
                wrongOpener: 42,
                prepare: { ctx in
                    let unique = "faber-checked-probe-\(UUID().uuidString)\nline\t«§» Café 🚀"
                    let fileURL = ctx.tempDir.appendingPathComponent("read-text-checked-\(UUID().uuidString).txt")
                    try Data(unique.utf8).write(to: fileURL)
                    let path = fileURL.path
                    return RouteProbeExecution(
                        expected: "ok\n" + unique,
                        validOpener: path,
                        invokeWrapper: {
                            probe_read_text_checked(path: path)
                        },
                        invokeAnswerRoute: {
                            guard let value = try FaberSermo.answer("@faberlang/apple-host-probe:read_text_checked", opener: path) as? String else {
                                throw ProbeError(message: "answer route did not return String")
                            }
                            return value
                        },
                        readResult: { sermo in
                            try sermo.readText()
                        }
                    )
                }
            ),
            RouteProbeCase(
                name: "apple:app/subscribe_lifecycle",
                shortRoute: "apple:app/subscribe_lifecycle",
                canonicalRoute: "@faberlang/apple:app/subscribe_lifecycle",
                answerRoute: "@faberlang/apple-host-probe:subscribe_lifecycle",
                wrapperFallback: "false",
                wrongOpener: 42,
                prepare: { _ in
                    let subName = "probe.lifecycle.sub"
                    let cbRoute = "@faberlang/apple-host-probe:lifecycle_cb"
                    return RouteProbeExecution(
                        expected: "true",
                        validOpener: [subName, cbRoute],
                        invokeWrapper: {
                            String(probe_subscribe_lifecycle(name: subName, callback_route: cbRoute))
                        },
                        invokeAnswerRoute: {
                            guard let value = try FaberSermo.answer(
                                "@faberlang/apple-host-probe:subscribe_lifecycle",
                                opener: [subName, cbRoute]
                            ) as? Bool else {
                                throw ProbeError(message: "answer route did not return Bool")
                            }
                            return String(value)
                        },
                        readResult: { sermo in
                            String(try sermo.readBool())
                        }
                    )
                }
            ),
            RouteProbeCase(
                name: "apple:app/unsubscribe_lifecycle",
                shortRoute: "apple:app/unsubscribe_lifecycle",
                canonicalRoute: "@faberlang/apple:app/unsubscribe_lifecycle",
                answerRoute: "@faberlang/apple-host-probe:unsubscribe_lifecycle",
                wrapperFallback: "false",
                wrongOpener: 42,
                prepare: { _ in
                    let subName = "probe.lifecycle.unsub"
                    let cbRoute = "@faberlang/apple-host-probe:lifecycle_cb"
                    return RouteProbeExecution(
                        expected: "true",
                        validOpener: subName,
                        prepareDynamic: {
                            _ = FaberAppleApp.subscribeLifecycle(name: subName, callbackRoute: cbRoute)
                        },
                        invokeWrapper: {
                            _ = FaberAppleApp.subscribeLifecycle(name: subName, callbackRoute: cbRoute)
                            return String(probe_unsubscribe_lifecycle(name: subName))
                        },
                        invokeAnswerRoute: {
                            _ = FaberAppleApp.subscribeLifecycle(name: subName, callbackRoute: cbRoute)
                            guard let value = try FaberSermo.answer(
                                "@faberlang/apple-host-probe:unsubscribe_lifecycle",
                                opener: subName
                            ) as? Bool else {
                                throw ProbeError(message: "answer route did not return Bool")
                            }
                            return String(value)
                        },
                        readResult: { sermo in
                            String(try sermo.readBool())
                        }
                    )
                }
            ),
            RouteProbeCase(
                name: "apple:ios/share",
                shortRoute: "apple:ios/share",
                canonicalRoute: "@faberlang/apple:ios/share",
                answerRoute: "@faberlang/apple-host-probe:share",
                wrapperFallback: "rejected\nhost_unavailable",
                wrongOpener: 42,
                prepare: { _ in
                    let args = [
                        "share-\(UUID().uuidString)",
                        "scene-main",
                        "Hello from Faber",
                        "https://faberlang.org/docs",
                        "@faberlang/apple-host-probe:share_done",
                    ]
                    return RouteProbeExecution(
                        expected: "rejected\nunsupported",
                        validOpener: args,
                        invokeWrapper: {
                            probe_share(
                                id: args[0],
                                scene_id: args[1],
                                text: args[2],
                                url: args[3],
                                callback_route: args[4]
                            )
                        },
                        invokeAnswerRoute: {
                            guard let value = try FaberSermo.answer("@faberlang/apple-host-probe:share", opener: args) as? String else {
                                throw ProbeError(message: "answer route did not return String")
                            }
                            return value
                        },
                        readResult: { sermo in
                            try sermo.readText()
                        }
                    )
                }
            ),
        ]
    }

    private static func verifyReadTextCheckedMatrix(
        context: RouteProbeContext,
        record: (String, () throws -> Void) -> Void
    ) {
        final class DeniedReadHost: FaberAppleHost, @unchecked Sendable {
            override func apple_fs_read_text_checked(_ path: String) throws -> String {
                FaberAppleFS.readTextChecked(path) { _ in
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
                }
            }
        }

        let matrixDir = context.tempDir.appendingPathComponent("checked-matrix-\(UUID().uuidString)", isDirectory: true)
        let emptyURL = matrixDir.appendingPathComponent("empty.txt")
        let richText = "row-1\nrow-2\r\n\ttab\\slash\n«§» Café 日本語 🚀"
        let richURL = matrixDir.appendingPathComponent("rich.txt")
        let sentinelURL = matrixDir.appendingPathComponent("missing-literal.txt")
        let badUTF8URL = matrixDir.appendingPathComponent("bad-utf8.bin")
        let badBytes = Data([0xff, 0xfe, 0xfd])
        let absentURL = matrixDir.appendingPathComponent("absent.txt")
        let enotdirURL = richURL.appendingPathComponent("child.txt")

        record("apple:fs/read_text_checked :: matrix-prepare") {
            try FileManager.default.createDirectory(at: matrixDir, withIntermediateDirectories: true)
            try Data().write(to: emptyURL)
            try Data(richText.utf8).write(to: richURL)
            try Data("missing".utf8).write(to: sentinelURL)
            try badBytes.write(to: badUTF8URL)
        }

        let exactCases: [(label: String, path: String, expected: String, expectedBytes: Data?)] = [
            ("empty", emptyURL.path, "ok\n", Data()),
            ("rich-unicode", richURL.path, "ok\n" + richText, Data(richText.utf8)),
            ("literal-missing", sentinelURL.path, "ok\nmissing", Data("missing".utf8)),
            ("missing", absentURL.path, "missing", nil),
            ("invalid-utf8", badUTF8URL.path, "error\ninvalid utf-8", badBytes),
            ("invalid-empty-path", "", "error\ninvalid path", nil),
            ("invalid-nul-path", "/tmp/bad\0path", "error\ninvalid path", nil),
        ]

        record("apple:fs/read_text_checked :: matrix-generated-and-dynamic") {
            for entry in exactCases {
                FaberSermo.reset()
                faberInstallRoutes()
                installFaberHost(context.host)
                try expectEqual(probe_read_text_checked(path: entry.path), entry.expected)
                guard let answerVal = try FaberSermo.answer(
                    "@faberlang/apple-host-probe:read_text_checked",
                    opener: entry.path
                ) as? String else {
                    throw ProbeError(message: "\(entry.label): answer route did not return String")
                }
                try expectEqual(answerVal, entry.expected)

                FaberSermo.reset()
                context.host.install()
                let shortVal = try FaberSermo.open("apple:fs/read_text_checked", opener: entry.path).readText()
                let canonVal = try FaberSermo.open("@faberlang/apple:fs/read_text_checked", opener: entry.path).readText()
                try expectEqual(shortVal, entry.expected)
                try expectEqual(canonVal, entry.expected)

                if let expectedBytes = entry.expectedBytes {
                    let actualBytes = try Data(contentsOf: URL(fileURLWithPath: entry.path))
                    try expect(actualBytes == expectedBytes, "\(entry.label): file bytes changed after read")
                }
            }

            // Directory and ENOTDIR paths must produce error payloads (never ok or missing).
            for (label, path) in [("directory", matrixDir.path), ("enotdir", enotdirURL.path)] {
                FaberSermo.reset()
                faberInstallRoutes()
                installFaberHost(context.host)
                let genVal = probe_read_text_checked(path: path)
                guard case .error = FaberAppleFSReadResult.parse(genVal) else {
                    throw ProbeError(message: "\(label): expected error from generated call, got \(String(reflecting: genVal))")
                }

                FaberSermo.reset()
                context.host.install()
                for route in ["apple:fs/read_text_checked", "@faberlang/apple:fs/read_text_checked"] {
                    let dynVal = try FaberSermo.open(route, opener: path).readText()
                    guard case .error = FaberAppleFSReadResult.parse(dynVal) else {
                        throw ProbeError(message: "\(label): expected error from \(route), got \(String(reflecting: dynVal))")
                    }
                }
            }

            // Legacy read_text behavior remains unchanged.
            FaberSermo.reset()
            faberInstallRoutes()
            installFaberHost(context.host)
            try expectEqual(probe_read_text(path: richURL.path), richText)
            try expectEqual(probe_read_text(path: absentURL.path), "")
            try expectEqual(probe_read_text(path: badUTF8URL.path), "")
            try expectEqual(probe_read_text(path: matrixDir.path), "")
        }

        record("apple:fs/read_text_checked :: matrix-injected-access-denial") {
            let deniedHost = DeniedReadHost(defaultsSuiteName: context.suiteName)

            faberInstallRoutes()
            installFaberHost(deniedHost)
            let genVal = probe_read_text_checked(path: richURL.path)
            guard case .error = FaberAppleFSReadResult.parse(genVal) else {
                throw ProbeError(message: "expected error from generated DeniedReadHost, got \(String(reflecting: genVal))")
            }

            FaberSermo.reset()
            deniedHost.install()
            for route in ["apple:fs/read_text_checked", "@faberlang/apple:fs/read_text_checked"] {
                let dynVal = try FaberSermo.open(route, opener: richURL.path).readText()
                guard case .error = FaberAppleFSReadResult.parse(dynVal) else {
                    throw ProbeError(message: "expected error from \(route) DeniedReadHost, got \(String(reflecting: dynVal))")
                }
            }

            let actualBytes = try Data(contentsOf: richURL)
            try expect(actualBytes == Data(richText.utf8), "file bytes changed after denied read")
        }

        record("apple:fs/read_text_checked :: matrix-no-host-fallback") {
            faberInstallRoutes()
            let fallback = probe_read_text_checked(path: richURL.path)
            guard case .error(let reason) = FaberAppleFSReadResult.parse(fallback) else {
                throw ProbeError(message: "no-host fallback must return error payload, got \(String(reflecting: fallback))")
            }
            try expect(!reason.isEmpty, "no-host fallback error reason must be non-empty")
            try expect(fallback != "missing", "no-host fallback must never return missing")
            try expect(!fallback.hasPrefix("ok\n"), "no-host fallback must never return ok")
        }
    }

    private static func verifyLifecycleCallbackMatrix(
        context: RouteProbeContext,
        record: (String, () throws -> Void) -> Void
    ) {
        final class PhaseCapture: @unchecked Sendable {
            var events: [String] = []
            var allOnMain = true
        }

        record("apple:app/lifecycle :: matrix-generated-callbacks-and-malformed") {
            let v1 = PhaseCapture()
            let v2 = PhaseCapture()

            faberInstallRoutes()
            installFaberHost(context.host)
            FaberSermo.registerRoute("@test/probe:lc_v1") { opener in
                v1.allOnMain = v1.allOnMain && Thread.isMainThread
                v1.events.append((opener as? String) ?? "")
                return nil
            }
            FaberSermo.registerRoute("@test/probe:lc_v2") { opener in
                v2.allOnMain = v2.allOnMain && Thread.isMainThread
                v2.events.append((opener as? String) ?? "")
                return nil
            }

            // Initial inactive delivered immediately on subscribe via generated FaberHost call.
            try expect(FaberAppleApp.reportLifecyclePhase("inactive"), "expected inactive transition")
            try expect(probe_subscribe_lifecycle(name: "main", callback_route: "@test/probe:lc_v1"), "subscribe must succeed")
            try expectEqual(v1.events.joined(separator: ","), "inactive")
            try expect(v1.allOnMain, "callback must run on main thread")

            // Duplicate inactive and unknown phase emit no callbacks.
            try expect(!FaberAppleApp.reportLifecyclePhase("inactive"), "duplicate inactive ignored")
            try expect(!FaberAppleApp.reportLifecyclePhase("suspended"), "unknown token ignored")
            try expectEqual(v1.events.joined(separator: ","), "inactive")

            // Pause/resume sequence.
            try expect(FaberAppleApp.reportLifecyclePhase("active"), "expected active transition")
            try expect(FaberAppleApp.reportLifecyclePhase("background"), "expected background transition")
            try expect(!FaberAppleApp.reportLifecyclePhase("background"), "duplicate background ignored")
            try expectEqual(v1.events.joined(separator: ","), "inactive,active,background")

            // Replace subscription via generated call: new route receives current background, old stops.
            try expect(probe_subscribe_lifecycle(name: "main", callback_route: "@test/probe:lc_v2"), "replace must succeed")
            try expectEqual(v2.events.joined(separator: ","), "background")
            try expect(FaberAppleApp.reportLifecyclePhase("active"), "resume after replace")
            try expectEqual(v1.events.joined(separator: ","), "inactive,active,background")
            try expectEqual(v2.events.joined(separator: ","), "background,active")

            // Unsubscribe returns true once, false on repeat, and stops delivery.
            try expect(probe_unsubscribe_lifecycle(name: "main"), "unsubscribe must succeed")
            try expect(!probe_unsubscribe_lifecycle(name: "main"), "second unsubscribe must return false")
            try expect(FaberAppleApp.reportLifecyclePhase("inactive"), "transition after unsubscribe")
            try expectEqual(v2.events.joined(separator: ","), "background,active")

            // Empty/whitespace inputs fail closed returning false.
            try expect(!probe_subscribe_lifecycle(name: "", callback_route: "@test/probe:lc_v1"), "empty name rejected")
            try expect(!probe_subscribe_lifecycle(name: "   ", callback_route: "@test/probe:lc_v1"), "blank name rejected")
            try expect(!probe_subscribe_lifecycle(name: "main", callback_route: "  "), "blank route rejected")
            try expect(!probe_unsubscribe_lifecycle(name: "  "), "blank unsubscribe rejected")

            // Malformed list arity on generated FaberHost binding throws invalid_argument.
            for badArgs in [[], ["only-name"]] {
                try expectFault(kind: "invalid_argument") {
                    _ = try FaberSermo.open("@faberlang/apple:app/subscribe_lifecycle", opener: badArgs).readBool()
                }
            }
            try expectFault(kind: "wrong_type") {
                _ = try FaberSermo.open("@faberlang/apple:app/subscribe_lifecycle", opener: nil).readBool()
            }
            try expectFault(kind: "wrong_type") {
                _ = try FaberSermo.open("@faberlang/apple:app/unsubscribe_lifecycle", opener: nil).readBool()
            }
        }

        record("apple:app/lifecycle :: matrix-dynamic-short-and-canonical") {
            let cap = PhaseCapture()
            context.host.install()
            FaberSermo.registerRoute("@test/probe:dyn_lc") { opener in
                cap.allOnMain = cap.allOnMain && Thread.isMainThread
                cap.events.append((opener as? String) ?? "")
                return nil
            }

            try expect(FaberAppleApp.reportLifecyclePhase("background"), "pre-report background")
            for pair in [
                (sub: "apple:app/subscribe_lifecycle", unsub: "apple:app/unsubscribe_lifecycle", name: "dyn-short"),
                (sub: "@faberlang/apple:app/subscribe_lifecycle", unsub: "@faberlang/apple:app/unsubscribe_lifecycle", name: "dyn-canon"),
            ] {
                cap.events.removeAll()
                let subOK = try FaberSermo.open(pair.sub, opener: [pair.name, "@test/probe:dyn_lc"]).readBool()
                try expect(subOK, "\(pair.sub) must return true")
                try expectEqual(cap.events.joined(separator: ","), "background")
                try expect(cap.allOnMain, "\(pair.sub) callback must run on main thread")

                for badArgs in [[], ["only-name"]] {
                    try expectFault(kind: "invalid_argument") {
                        _ = try FaberSermo.open(pair.sub, opener: badArgs).readBool()
                    }
                }
                try expectFault(kind: "wrong_type") {
                    _ = try FaberSermo.open(pair.sub, opener: nil).readBool()
                }
                try expectFault(kind: "wrong_type") {
                    _ = try FaberSermo.open(pair.unsub, opener: nil).readBool()
                }

                let unsubOK = try FaberSermo.open(pair.unsub, opener: pair.name).readBool()
                try expect(unsubOK, "\(pair.unsub) must return true")
                let unsubAgain = try FaberSermo.open(pair.unsub, opener: pair.name).readBool()
                try expect(!unsubAgain, "\(pair.unsub) repeat must return false")
            }
        }
    }

    private static func verifyIOSShareMatrix(
        context: RouteProbeContext,
        record: (String, () throws -> Void) -> Void
    ) {
        final class CallbackCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() {
                lock.lock()
                value += 1
                lock.unlock()
            }
            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }

        let callbackRoute = "@faberlang/apple-host-probe:share_callback"
        let exactCases: [(label: String, args: [String], expected: String)] = [
            ("empty-id", ["  ", "scene-1", "hi", "", callbackRoute], "rejected\ninvalid_id"),
            ("empty-scene-id", ["req-1", "   ", "hi", "", callbackRoute], "rejected\ninvalid_scene_id"),
            ("empty-callback", ["req-2", "scene-1", "hi", "", "  "], "rejected\ninvalid_callback_route"),
            ("empty-content", ["req-3", "scene-1", "  ", "  ", callbackRoute], "rejected\nempty_content"),
            ("file-url", ["req-4", "scene-1", "", "file:///etc/passwd", callbackRoute], "rejected\ninvalid_url"),
            ("bad-url", ["req-5", "scene-1", "hello", "not a url", callbackRoute], "rejected\ninvalid_url"),
            ("hostless-url", ["req-6", "scene-1", "", "https://", callbackRoute], "rejected\ninvalid_url"),
            ("unsupported-text", ["req-7", "scene-1", "hello", "", callbackRoute], "rejected\nunsupported"),
            ("unsupported-url", ["req-8", "scene-1", "", "https://faberlang.org", callbackRoute], "rejected\nunsupported"),
            ("unsupported-both", ["req-9", "scene-1", "hello", "https://faberlang.org", callbackRoute], "rejected\nunsupported"),
        ]

        record("apple:ios/share :: matrix-validation-and-unsupported") {
            let counter = CallbackCounter()
            for entry in exactCases {
                FaberSermo.reset()
                faberInstallRoutes()
                installFaberHost(context.host)
                FaberSermo.registerRoute(callbackRoute) { _ in
                    counter.increment()
                    return nil
                }
                let genVal = probe_share(
                    id: entry.args[0],
                    scene_id: entry.args[1],
                    text: entry.args[2],
                    url: entry.args[3],
                    callback_route: entry.args[4]
                )
                try expectEqual(genVal, entry.expected)
                guard let parsed = FaberAppleShareResult.parse(genVal) else {
                    throw ProbeError(message: "\(entry.label): failed to parse generated result \(String(reflecting: genVal))")
                }
                try expectEqual(parsed.wireValue, entry.expected)

                guard let answerVal = try FaberSermo.answer(
                    "@faberlang/apple-host-probe:share",
                    opener: entry.args
                ) as? String else {
                    throw ProbeError(message: "\(entry.label): answer route did not return String")
                }
                try expectEqual(answerVal, entry.expected)

                FaberSermo.reset()
                context.host.install()
                FaberSermo.registerRoute(callbackRoute) { _ in
                    counter.increment()
                    return nil
                }
                for route in ["apple:ios/share", "@faberlang/apple:ios/share"] {
                    let dynVal = try FaberSermo.open(route, opener: entry.args).readText()
                    try expectEqual(dynVal, entry.expected)
                }
            }
            try expect(counter.count == 0, "rejected share calls must never invoke callbackRoute (got \(counter.count))")
        }

        record("apple:ios/share :: matrix-wrong-arg-count") {
            for badArgs in [
                ["a", "b", "c", "d"],
                ["a", "b", "c", "d", "e", "f"],
            ] {
                FaberSermo.reset()
                installFaberHost(context.host)
                try expectFault(kind: "invalid_argument") {
                    _ = try FaberSermo.open("@faberlang/apple:ios/share", opener: badArgs).readText()
                }

                FaberSermo.reset()
                context.host.install()
                for route in ["apple:ios/share", "@faberlang/apple:ios/share"] {
                    try expectFault(kind: "invalid_argument") {
                        _ = try FaberSermo.open(route, opener: badArgs).readText()
                    }
                }
            }
        }
    }
}

private struct ProbeError: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

private func expect(_ condition: Bool, _ message: String) throws {
    if !condition {
        throw ProbeError(message: message)
    }
}

private func expectEqual(_ actual: String, _ expected: String) throws {
    if actual != expected {
        throw ProbeError(message: "expected \(String(reflecting: expected)) but got \(String(reflecting: actual))")
    }
}

private func expectFault(kind expectedKind: String, _ body: () throws -> Void) throws {
    do {
        try body()
    } catch let fault as FaberSermoFault {
        if fault.kind != expectedKind {
            throw ProbeError(message: "expected FaberSermoFault(kind: \(String(reflecting: expectedKind))), got \(fault.kind): \(fault.message)")
        }
        return
    } catch {
        throw ProbeError(message: "expected FaberSermoFault(kind: \(String(reflecting: expectedKind))), got \(error)")
    }
    throw ProbeError(message: "expected FaberSermoFault(kind: \(String(reflecting: expectedKind))), but call succeeded")
}
