import Foundation
import FaberApple
import FaberRuntime
#if canImport(Security)
import Security
#endif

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
    /// Optional host override for cases that require deterministic injected platform state
    /// (for example active biometric authentication cancellation on non-iOS hosts).
    let hostOverride: FaberAppleHost?
    /// Read the typed result from a `FaberSermo` conversation opened on the route.
    let readResult: (FaberSermo) throws -> String

    init(
        expected: String,
        validOpener: Any?,
        prepareDynamic: @escaping () -> Void = {},
        invokeWrapper: @escaping () throws -> String,
        invokeAnswerRoute: @escaping () throws -> String,
        hostOverride: FaberAppleHost? = nil,
        readResult: @escaping (FaberSermo) throws -> String
    ) {
        self.expected = expected
        self.validOpener = validOpener
        self.prepareDynamic = prepareDynamic
        self.invokeWrapper = invokeWrapper
        self.invokeAnswerRoute = invokeAnswerRoute
        self.hostOverride = hostOverride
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
    let expectsGeneratedOpenerValidation: Bool
    let prepare: (RouteProbeContext) throws -> RouteProbeExecution

    init(
        name: String,
        shortRoute: String,
        canonicalRoute: String,
        answerRoute: String,
        wrapperFallback: String,
        wrongOpener: Any?,
        expectsGeneratedOpenerValidation: Bool = true,
        prepare: @escaping (RouteProbeContext) throws -> RouteProbeExecution
    ) {
        self.name = name
        self.shortRoute = shortRoute
        self.canonicalRoute = canonicalRoute
        self.answerRoute = answerRoute
        self.wrapperFallback = wrapperFallback
        self.wrongOpener = wrongOpener
        self.expectsGeneratedOpenerValidation = expectsGeneratedOpenerValidation
        self.prepare = prepare
    }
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
            FaberAppleURL.resetInbound()
            FaberAppleApp.resetLifecycle()
            FaberAppleKeychain.resetPendingLookups()
            FaberAppleNotify.resetPendingLookups()
            FaberAppleNet.reset()
            defer {
                FaberAppleNet.reset()
                FaberAppleNotify.resetPendingLookups()
                FaberAppleKeychain.resetPendingLookups()
                FaberAppleApp.resetLifecycle()
                FaberAppleURL.resetInbound()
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

            let activeHost = execution.hostOverride ?? host

            // 1. Generated Faber wrapper via `faberInstallRoutes()` + `installFaberHost(activeHost)`.
            record("\(probeCase.name) :: generated-wrapper") {
                try expect(
                    execution.expected != probeCase.wrapperFallback,
                    "probe expected payload must differ from wrapper fallback \(String(reflecting: probeCase.wrapperFallback))"
                )
                faberInstallRoutes()
                installFaberHost(activeHost)
                let actual = try execution.invokeWrapper()
                try expectEqual(actual, execution.expected)
            }

            // 2. Generated Faber-served `answer` route calling through to the generated host binding.
            record("\(probeCase.name) :: generated-answer") {
                faberInstallRoutes()
                installFaberHost(activeHost)
                let actual = try execution.invokeAnswerRoute()
                try expectEqual(actual, execution.expected)
            }

            // 3. Generated `installFaberHost` rejects a wrong opener type (for opener-taking routes).
            if probeCase.expectsGeneratedOpenerValidation {
                record("\(probeCase.name) :: generated-wrong-opener") {
                    installFaberHost(activeHost)
                    try expectFault(kind: "wrong_type") {
                        _ = try execution.readResult(
                            FaberSermo.open(probeCase.canonicalRoute, opener: probeCase.wrongOpener)
                        )
                    }
                }
            }

            // 4. Isolated dynamic `FaberAppleHost.dispatch` via short `apple:` route name.
            record("\(probeCase.name) :: dynamic-short") {
                activeHost.install()
                execution.prepareDynamic()
                let actual = try execution.readResult(
                    FaberSermo.open(probeCase.shortRoute, opener: execution.validOpener)
                )
                try expectEqual(actual, execution.expected)
            }

            // 5. Isolated dynamic `FaberAppleHost.dispatch` via canonical `@faberlang/apple:` route name.
            record("\(probeCase.name) :: dynamic-canonical") {
                activeHost.install()
                execution.prepareDynamic()
                let actual = try execution.readResult(
                    FaberSermo.open(probeCase.canonicalRoute, opener: execution.validOpener)
                )
                try expectEqual(actual, execution.expected)
            }

            // 6. Isolated dynamic `FaberAppleHost.dispatch` rejects wrong opener via short `apple:` name.
            record("\(probeCase.name) :: dynamic-wrong-opener-short") {
                activeHost.install()
                try expectFault(kind: "wrong_type") {
                    _ = try execution.readResult(
                        FaberSermo.open(probeCase.shortRoute, opener: probeCase.wrongOpener)
                    )
                }
            }

            // 7. Isolated dynamic `FaberAppleHost.dispatch` rejects wrong opener via canonical name.
            record("\(probeCase.name) :: dynamic-wrong-opener-canonical") {
                activeHost.install()
                try expectFault(kind: "wrong_type") {
                    _ = try execution.readResult(
                        FaberSermo.open(probeCase.canonicalRoute, opener: probeCase.wrongOpener)
                    )
                }
            }

            // 8. Isolated dynamic `FaberAppleHost.dispatch` fails closed on unknown route name.
            record("\(probeCase.name) :: dynamic-unknown-route") {
                activeHost.install()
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
            $0.name == "apple:ios/haptics/impact" || $0.name == "apple:ios/haptics/notification"
        }) {
            verifyIOSHapticsMatrix(context: context, record: record)
        }

        if selectedCases.contains(where: {
            $0.name == "apple:app/subscribe_lifecycle" || $0.name == "apple:app/unsubscribe_lifecycle"
        }) {
            verifyLifecycleCallbackMatrix(context: context, record: record)
        }

        if selectedCases.contains(where: {
            $0.name == "apple:keychain/get_checked" || $0.name == "apple:keychain/exists_checked"
        }) {
            verifyKeychainCheckedMatrix(context: context, record: record)
        }

        if selectedCases.contains(where: { $0.name == "apple:notify/get_status" }) {
            verifyNotifyGetStatusMatrix(context: context, record: record)
        }

        if selectedCases.contains(where: {
            $0.name == "apple:url/subscribe_inbound" || $0.name == "apple:url/unsubscribe_inbound"
        }) {
            verifyInboundURLMatrix(context: context, record: record)
        }

        if selectedCases.contains(where: {
            $0.name == "apple:net/subscribe" || $0.name == "apple:net/unsubscribe"
        }) {
            verifyNetMatrix(context: context, record: record)
        }

        if selectedCases.contains(where: {
            $0.name == "apple:ios/biometrics/availability"
                || $0.name == "apple:ios/biometrics/authenticate"
                || $0.name == "apple:ios/biometrics/cancel"
        }) {
            verifyIOSBiometricsMatrix(context: context, record: record)
        }

        if selectedCases.contains(where: {
            $0.name == "apple:ios/web_auth/start" || $0.name == "apple:ios/web_auth/cancel"
        }) {
            verifyIOSWebAuthMatrix(context: context, record: record)
        }

        if selectedCases.contains(where: { $0.name == "apple:json/batch" }) {
            verifyJSONBatchMatrix(context: context, record: record)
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
            RouteProbeCase(
                name: "apple:ios/haptics/impact",
                shortRoute: "apple:ios/haptics/impact",
                canonicalRoute: "@faberlang/apple:ios/haptics/impact",
                answerRoute: "@faberlang/apple-host-probe:haptics_impact",
                wrapperFallback: "rejected\nhost_unavailable",
                wrongOpener: 42,
                prepare: { _ in
                    RouteProbeExecution(
                        expected: "rejected\nunsupported",
                        validOpener: "medium",
                        invokeWrapper: {
                            probe_haptics_impact(style: "medium")
                        },
                        invokeAnswerRoute: {
                            guard let value = try FaberSermo.answer(
                                "@faberlang/apple-host-probe:haptics_impact",
                                opener: "medium"
                            ) as? String else {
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
                name: "apple:ios/haptics/notification",
                shortRoute: "apple:ios/haptics/notification",
                canonicalRoute: "@faberlang/apple:ios/haptics/notification",
                answerRoute: "@faberlang/apple-host-probe:haptics_notification",
                wrapperFallback: "rejected\nhost_unavailable",
                wrongOpener: 42,
                prepare: { _ in
                    RouteProbeExecution(
                        expected: "rejected\nunsupported",
                        validOpener: "success",
                        invokeWrapper: {
                            probe_haptics_notification(kind: "success")
                        },
                        invokeAnswerRoute: {
                            guard let value = try FaberSermo.answer(
                                "@faberlang/apple-host-probe:haptics_notification",
                                opener: "success"
                            ) as? String else {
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
                name: "apple:keychain/get_checked",
                shortRoute: "apple:keychain/get_checked",
                canonicalRoute: "@faberlang/apple:keychain/get_checked",
                answerRoute: "@faberlang/apple-host-probe:keychain_get_checked",
                wrapperFallback: "false",
                wrongOpener: 42,
                prepare: { _ in
                    let reqID = "probe-kc-get"
                    let service = "org.faberlang.probe.keychain.\(UUID().uuidString)"
                    let account = "probe-acct"
                    let cbRoute = "@faberlang/apple-host-probe:kc_get_cb"
                    return RouteProbeExecution(
                        expected: "true",
                        validOpener: [reqID, service, account, cbRoute],
                        invokeWrapper: {
                            String(probe_keychain_get_checked(
                                id: reqID,
                                service: service,
                                account: account,
                                callback_route: cbRoute
                            ))
                        },
                        invokeAnswerRoute: {
                            guard let value = try FaberSermo.answer(
                                "@faberlang/apple-host-probe:keychain_get_checked",
                                opener: [reqID, service, account, cbRoute]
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
                name: "apple:keychain/exists_checked",
                shortRoute: "apple:keychain/exists_checked",
                canonicalRoute: "@faberlang/apple:keychain/exists_checked",
                answerRoute: "@faberlang/apple-host-probe:keychain_exists_checked",
                wrapperFallback: "false",
                wrongOpener: 42,
                prepare: { _ in
                    let reqID = "probe-kc-exists"
                    let service = "org.faberlang.probe.keychain.\(UUID().uuidString)"
                    let account = "probe-acct"
                    let cbRoute = "@faberlang/apple-host-probe:kc_exists_cb"
                    return RouteProbeExecution(
                        expected: "true",
                        validOpener: [reqID, service, account, cbRoute],
                        invokeWrapper: {
                            String(probe_keychain_exists_checked(
                                id: reqID,
                                service: service,
                                account: account,
                                callback_route: cbRoute
                            ))
                        },
                        invokeAnswerRoute: {
                            guard let value = try FaberSermo.answer(
                                "@faberlang/apple-host-probe:keychain_exists_checked",
                                opener: [reqID, service, account, cbRoute]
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
                name: "apple:notify/get_status",
                shortRoute: "apple:notify/get_status",
                canonicalRoute: "@faberlang/apple:notify/get_status",
                answerRoute: "@faberlang/apple-host-probe:notify_get_status",
                wrapperFallback: "false",
                wrongOpener: 42,
                prepare: { _ in
                    let cbRoute = "@faberlang/apple-host-probe:notify_status_cb"
                    return RouteProbeExecution(
                        expected: "true",
                        validOpener: cbRoute,
                        invokeWrapper: {
                            String(probe_notify_get_status(callback_route: cbRoute))
                        },
                        invokeAnswerRoute: {
                            guard let value = try FaberSermo.answer(
                                "@faberlang/apple-host-probe:notify_get_status",
                                opener: cbRoute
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
                name: "apple:url/subscribe_inbound",
                shortRoute: "apple:url/subscribe_inbound",
                canonicalRoute: "@faberlang/apple:url/subscribe_inbound",
                answerRoute: "@faberlang/apple-host-probe:url_subscribe_inbound",
                wrapperFallback: "false",
                wrongOpener: 42,
                prepare: { _ in
                    let subName = "probe.url.sub"
                    let cbRoute = "@faberlang/apple-host-probe:url_cb"
                    return RouteProbeExecution(
                        expected: "true",
                        validOpener: [subName, cbRoute],
                        invokeWrapper: {
                            String(probe_url_subscribe_inbound(name: subName, callback_route: cbRoute))
                        },
                        invokeAnswerRoute: {
                            guard let value = try FaberSermo.answer(
                                "@faberlang/apple-host-probe:url_subscribe_inbound",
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
                name: "apple:url/unsubscribe_inbound",
                shortRoute: "apple:url/unsubscribe_inbound",
                canonicalRoute: "@faberlang/apple:url/unsubscribe_inbound",
                answerRoute: "@faberlang/apple-host-probe:url_unsubscribe_inbound",
                wrapperFallback: "false",
                wrongOpener: 42,
                prepare: { _ in
                    let subName = "probe.url.unsub"
                    let cbRoute = "@faberlang/apple-host-probe:url_cb"
                    return RouteProbeExecution(
                        expected: "true",
                        validOpener: subName,
                        prepareDynamic: {
                            _ = FaberAppleURL.subscribeInbound(name: subName, callbackRoute: cbRoute)
                        },
                        invokeWrapper: {
                            _ = FaberAppleURL.subscribeInbound(name: subName, callbackRoute: cbRoute)
                            return String(probe_url_unsubscribe_inbound(name: subName))
                        },
                        invokeAnswerRoute: {
                            _ = FaberAppleURL.subscribeInbound(name: subName, callbackRoute: cbRoute)
                            guard let value = try FaberSermo.answer(
                                "@faberlang/apple-host-probe:url_unsubscribe_inbound",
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
                name: "apple:net/subscribe",
                shortRoute: "apple:net/subscribe",
                canonicalRoute: "@faberlang/apple:net/subscribe",
                answerRoute: "@faberlang/apple-host-probe:net_subscribe",
                wrapperFallback: "false",
                wrongOpener: 42,
                prepare: { _ in
                    let subName = "probe.net.sub"
                    let cbRoute = "@faberlang/apple-host-probe:net_cb"
                    return RouteProbeExecution(
                        expected: "true",
                        validOpener: [subName, cbRoute],
                        invokeWrapper: {
                            String(probe_net_subscribe(name: subName, callback_route: cbRoute))
                        },
                        invokeAnswerRoute: {
                            guard let value = try FaberSermo.answer(
                                "@faberlang/apple-host-probe:net_subscribe",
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
                name: "apple:net/unsubscribe",
                shortRoute: "apple:net/unsubscribe",
                canonicalRoute: "@faberlang/apple:net/unsubscribe",
                answerRoute: "@faberlang/apple-host-probe:net_unsubscribe",
                wrapperFallback: "false",
                wrongOpener: 42,
                prepare: { _ in
                    let subName = "probe.net.unsub"
                    let cbRoute = "@faberlang/apple-host-probe:net_cb"
                    return RouteProbeExecution(
                        expected: "true",
                        validOpener: subName,
                        prepareDynamic: {
                            _ = FaberAppleNet.subscribe(name: subName, callbackRoute: cbRoute)
                        },
                        invokeWrapper: {
                            _ = FaberAppleNet.subscribe(name: subName, callbackRoute: cbRoute)
                            return String(probe_net_unsubscribe(name: subName))
                        },
                        invokeAnswerRoute: {
                            _ = FaberAppleNet.subscribe(name: subName, callbackRoute: cbRoute)
                            guard let value = try FaberSermo.answer(
                                "@faberlang/apple-host-probe:net_unsubscribe",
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
                name: "apple:ios/biometrics/availability",
                shortRoute: "apple:ios/biometrics/availability",
                canonicalRoute: "@faberlang/apple:ios/biometrics/availability",
                answerRoute: "@faberlang/apple-host-probe:ios_biometrics_availability",
                wrapperFallback: #"{"authenticated":false,"available":false,"biometry_type":"none","reason":"host unavailable","status":"unavailable"}"#,
                wrongOpener: 42,
                expectsGeneratedOpenerValidation: false,
                prepare: { _ in
                    let expected = FaberAppleBiometrics.availability().json
                    return RouteProbeExecution(
                        expected: expected,
                        validOpener: nil,
                        invokeWrapper: {
                            probe_ios_biometrics_availability()
                        },
                        invokeAnswerRoute: {
                            guard let value = try FaberSermo.answer("@faberlang/apple-host-probe:ios_biometrics_availability") as? String else {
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
                name: "apple:ios/biometrics/authenticate",
                shortRoute: "apple:ios/biometrics/authenticate",
                canonicalRoute: "@faberlang/apple:ios/biometrics/authenticate",
                answerRoute: "@faberlang/apple-host-probe:ios_biometrics_authenticate",
                wrapperFallback: "rejected\nhost_unavailable",
                wrongOpener: 42,
                prepare: { _ in
                    let args = ["probe-bio-1", "Verify probe action", "@test/probe:bio_auth_cb"]
                    #if os(iOS)
                    let expected = "accepted"
                    #else
                    let expected = "rejected\nunsupported"
                    #endif
                    return RouteProbeExecution(
                        expected: expected,
                        validOpener: args,
                        prepareDynamic: {
                            FaberAppleBiometrics.resetPendingAuthentications()
                        },
                        invokeWrapper: {
                            probe_ios_biometrics_authenticate(
                                id: args[0],
                                reason: args[1],
                                callback_route: args[2]
                            )
                        },
                        invokeAnswerRoute: {
                            guard let value = try FaberSermo.answer("@faberlang/apple-host-probe:ios_biometrics_authenticate", opener: args) as? String else {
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
                name: "apple:ios/biometrics/cancel",
                shortRoute: "apple:ios/biometrics/cancel",
                canonicalRoute: "@faberlang/apple:ios/biometrics/cancel",
                answerRoute: "@faberlang/apple-host-probe:ios_biometrics_cancel",
                wrapperFallback: "false",
                wrongOpener: 42,
                prepare: { context in
                    final class PendingBiometricsContext: FaberAppleBiometricsContext, @unchecked Sendable {
                        var biometryType: FaberAppleBiometryType { .faceID }
                        func canEvaluatePolicy(_ policy: FaberAppleBiometricsPolicy, error: inout NSError?) -> Bool {
                            true
                        }
                        func evaluatePolicy(
                            _ policy: FaberAppleBiometricsPolicy,
                            localizedReason: String,
                            reply: @escaping @Sendable (Bool, Error?) -> Void
                        ) {
                            // Keep active until explicitly cancelled.
                        }
                        func invalidate() {}
                    }
                    let cancelID = "probe-bio-cancel-1"
                    let cancelHost = FaberAppleHost(
                        defaultsSuiteName: context.suiteName,
                        biometricsContextFactory: { PendingBiometricsContext() }
                    )
                    let seedActive = {
                        cancelHost.resetPendingBiometricAuthentications()
                        let started = (try? cancelHost.apple_ios_biometrics_authenticate([
                            cancelID,
                            "Verify probe cancellation",
                            "@test/probe:bio_cancel_cb",
                        ])) ?? ""
                        if started != "accepted" {
                            fatalError("failed to seed active biometric request for cancel probe: \(started)")
                        }
                    }
                    return RouteProbeExecution(
                        expected: "true",
                        validOpener: cancelID,
                        prepareDynamic: seedActive,
                        invokeWrapper: {
                            seedActive()
                            return String(probe_ios_biometrics_cancel(id: cancelID))
                        },
                        invokeAnswerRoute: {
                            seedActive()
                            guard let value = try FaberSermo.answer(
                                "@faberlang/apple-host-probe:ios_biometrics_cancel",
                                opener: cancelID
                            ) as? Bool else {
                                throw ProbeError(message: "answer route did not return Bool")
                            }
                            return String(value)
                        },
                        hostOverride: cancelHost,
                        readResult: { sermo in
                            String(try sermo.readBool())
                        }
                    )
                }
            ),
            RouteProbeCase(
                name: "apple:ios/web_auth/start",
                shortRoute: "apple:ios/web_auth/start",
                canonicalRoute: "@faberlang/apple:ios/web_auth/start",
                answerRoute: "@faberlang/apple-host-probe:web_auth_start",
                wrapperFallback: "rejected\nhost_unavailable",
                wrongOpener: 42,
                prepare: { _ in
                    let args = [
                        "web-auth-\(UUID().uuidString)",
                        "scene-main",
                        "https://idp.example.com/authorize?client_id=probe&state=abc",
                        "faber-auth://callback",
                        "true",
                        "@faberlang/apple-host-probe:web_auth_done",
                    ]
                    return RouteProbeExecution(
                        expected: "rejected\nunsupported",
                        validOpener: args,
                        invokeWrapper: {
                            probe_web_auth_start(
                                id: args[0],
                                scene_id: args[1],
                                url: args[2],
                                callback_destination: args[3],
                                prefers_ephemeral: true,
                                callback_route: args[5]
                            )
                        },
                        invokeAnswerRoute: {
                            guard let value = try FaberSermo.answer("@faberlang/apple-host-probe:web_auth_start", opener: args) as? String else {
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
                name: "apple:ios/web_auth/cancel",
                shortRoute: "apple:ios/web_auth/cancel",
                canonicalRoute: "@faberlang/apple:ios/web_auth/cancel",
                answerRoute: "@faberlang/apple-host-probe:web_auth_cancel",
                wrapperFallback: "host_unavailable",
                wrongOpener: 42,
                prepare: { _ in
                    let reqID = "web-auth-cancel-\(UUID().uuidString)"
                    return RouteProbeExecution(
                        expected: "unsupported",
                        validOpener: reqID,
                        invokeWrapper: {
                            probe_web_auth_cancel(id: reqID)
                        },
                        invokeAnswerRoute: {
                            guard let value = try FaberSermo.answer("@faberlang/apple-host-probe:web_auth_cancel", opener: reqID) as? String else {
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
                name: "apple:json/batch",
                shortRoute: "apple:json/batch",
                canonicalRoute: "@faberlang/apple:json/batch",
                answerRoute: "@faberlang/apple-host-probe:json_batch",
                wrapperFallback: encodeByteFramed([]),
                wrongOpener: 42,
                prepare: { _ in
                    let doc = #"{"ok":true,"empty":null,"arr":[10,20],"obj":{"z":2,"a":1},"label":"café"}"#
                    let opsAndPaths = [
                        "has", "ok",
                        "get", "label",
                        "len", "arr",
                        "raw", "obj",
                        "raw", "empty",
                        "get", "missing",
                        "get", "label",
                    ]
                    let opener = [doc] + opsAndPaths
                    let expectedList = ["true", "café", "2", #"{"a":1,"z":2}"#, "null", "", "café"]
                    return RouteProbeExecution(
                        expected: encodeByteFramed(expectedList),
                        validOpener: opener,
                        invokeWrapper: {
                            encodeByteFramed(probe_json_batch(json_str: doc, ops_and_paths: opsAndPaths))
                        },
                        invokeAnswerRoute: {
                            guard let value = try FaberSermo.answer(
                                "@faberlang/apple-host-probe:json_batch",
                                opener: opener
                            ) as? [String] else {
                                throw ProbeError(message: "answer route did not return [String]")
                            }
                            return encodeByteFramed(value)
                        },
                        readResult: { sermo in
                            encodeByteFramed(try sermo.readValue([String].self))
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

    private static func verifyKeychainCheckedMatrix(
        context: RouteProbeContext,
        record: (String, () throws -> Void) -> Void
    ) {
        final class FakeKeychainHost: FaberAppleHost, @unchecked Sendable {
            let lock = NSLock()
            var handler: @Sendable ([String: Any], Bool) -> FaberAppleKeychainQueryResponse

            init(
                defaultsSuiteName: String,
                handler: @escaping @Sendable ([String: Any], Bool) -> FaberAppleKeychainQueryResponse
            ) {
                self.handler = handler
                super.init(defaultsSuiteName: defaultsSuiteName)
            }

            override func apple_keychain_get_checked(_ args: [String]) throws -> Bool {
                guard args.count >= 4 else {
                    throw FaberSermoFault(
                        kind: "invalid_argument",
                        message: "apple:keychain/get_checked expects [id, service, account, callbackRoute]"
                    )
                }
                let exec = handler
                return FaberAppleKeychain.getChecked(
                    id: args[0],
                    service: args[1],
                    account: args[2],
                    callbackRoute: args[3],
                    executor: exec
                )
            }

            override func apple_keychain_exists_checked(_ args: [String]) throws -> Bool {
                guard args.count >= 4 else {
                    throw FaberSermoFault(
                        kind: "invalid_argument",
                        message: "apple:keychain/exists_checked expects [id, service, account, callbackRoute]"
                    )
                }
                let exec = handler
                return FaberAppleKeychain.existsChecked(
                    id: args[0],
                    service: args[1],
                    account: args[2],
                    callbackRoute: args[3],
                    executor: exec
                )
            }
        }

        final class CallbackCapture: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [(payload: String, onMain: Bool)] = []

            func append(_ payload: String) {
                lock.lock()
                items.append((payload: payload, onMain: Thread.isMainThread))
                lock.unlock()
            }

            var all: [(payload: String, onMain: Bool)] {
                lock.lock()
                defer { lock.unlock() }
                return items
            }

            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return items.count
            }

            func clear() {
                lock.lock()
                items.removeAll()
                lock.unlock()
            }
        }

        func pumpMain(until predicate: () -> Bool, timeout: TimeInterval = 3.0) throws {
            let deadline = Date().addingTimeInterval(timeout)
            while !predicate() && Date() < deadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }
            try expect(predicate(), "timed out waiting for main-actor keychain callback(s)")
        }

        let statusSuccess: Int32 = 0
        let statusNotFound: Int32 = -25300
        let statusLocked: Int32 = -25308
        let statusDenied: Int32 = -34018
        let statusUnavailable: Int32 = -25291
        let richSecret = "line1\nline2\t\"quoted\"\\slash\0nul «§» Café 🚀"
        let sentinel = "synthetic-never-leak-\(UUID().uuidString)"

        record("apple:keychain/checked :: matrix-generated-outcomes-and-malformed") {
            let fakeHost = FakeKeychainHost(defaultsSuiteName: context.suiteName) { query, expectsData in
                #if canImport(Security)
                let account = (query[kSecAttrAccount as String] as? String) ?? ""
                #else
                let account = (query["acct"] as? String) ?? ""
                #endif
                switch account {
                case "empty":
                    return FaberAppleKeychainQueryResponse(
                        status: statusSuccess,
                        payload: expectsData ? .data(Data()) : .none
                    )
                case "rich":
                    return FaberAppleKeychainQueryResponse(
                        status: statusSuccess,
                        payload: expectsData ? .data(Data(richSecret.utf8)) : .none
                    )
                case "literal-missing":
                    return FaberAppleKeychainQueryResponse(
                        status: statusSuccess,
                        payload: expectsData ? .data(Data("missing".utf8)) : .none
                    )
                case "missing":
                    return FaberAppleKeychainQueryResponse(status: statusNotFound, payload: .none)
                case "locked":
                    return FaberAppleKeychainQueryResponse(status: statusLocked, payload: .none)
                case "denied":
                    return FaberAppleKeychainQueryResponse(status: statusDenied, payload: .none)
                case "unavailable":
                    return FaberAppleKeychainQueryResponse(status: statusUnavailable, payload: .none)
                case "bad-utf8":
                    return FaberAppleKeychainQueryResponse(
                        status: statusSuccess,
                        payload: expectsData ? .data(Data(sentinel.utf8) + Data([0xff])) : .none
                    )
                default:
                    return FaberAppleKeychainQueryResponse(status: statusNotFound, payload: .none)
                }
            }

            let cap = CallbackCapture()
            faberInstallRoutes()
            installFaberHost(fakeHost)
            FaberSermo.registerRoute("@test/probe:kc_cb") { opener in
                cap.append((opener as? String) ?? "")
                return nil
            }

            let cases: [(id: String, acct: String)] = [
                ("g-empty", "empty"),
                ("g-rich", "rich"),
                ("g-lit-missing", "literal-missing"),
                ("g-missing", "missing"),
                ("g-locked", "locked"),
                ("g-denied", "denied"),
                ("g-unavail", "unavailable"),
                ("g-bad-utf8", "bad-utf8"),
                ("g-bad-query", "   "),
            ]
            for entry in cases {
                try expect(
                    probe_keychain_get_checked(
                        id: entry.id,
                        service: "org.faberlang.probe",
                        account: entry.acct,
                        callback_route: "@test/probe:kc_cb"
                    ),
                    "get_checked(\(entry.id)) should enqueue"
                )
            }
            for entry in cases {
                try expect(
                    probe_keychain_exists_checked(
                        id: "e-" + entry.id,
                        service: "org.faberlang.probe",
                        account: entry.acct,
                        callback_route: "@test/probe:kc_cb"
                    ),
                    "exists_checked(\(entry.id)) should enqueue"
                )
            }
            try pumpMain(until: { cap.count == cases.count * 2 })
            try expect(cap.all.allSatisfy(\.onMain), "all keychain callbacks must execute on main thread")

            var byID: [String: FaberAppleKeychainLookupResponse] = [:]
            for item in cap.all {
                guard let decoded = FaberAppleKeychain.decodeLookupResponse(item.payload) else {
                    throw ProbeError(message: "failed to decode callback payload: \(item.payload)")
                }
                try expect(!item.payload.contains(sentinel), "callback payload leaked secret bytes")
                try expect(byID[decoded.id] == nil, "duplicate callback delivered for id \(decoded.id)")
                byID[decoded.id] = decoded
            }

            try expect(byID["g-empty"]?.status == "ok" && byID["g-empty"]?.value == "", "empty secret must survive")
            try expect(byID["g-rich"]?.status == "ok" && byID["g-rich"]?.value == richSecret, "rich secret must survive")
            try expect(byID["g-lit-missing"]?.status == "ok" && byID["g-lit-missing"]?.value == "missing", "literal 'missing' must stay ok")
            try expect(byID["g-missing"]?.status == "missing" && byID["g-missing"]?.value == nil, "missing must omit value")
            try expect(byID["g-locked"]?.status == "error" && byID["g-locked"]?.errorKind == "locked", "locked must be error")
            try expect(byID["g-denied"]?.status == "error" && byID["g-denied"]?.errorKind == "denied", "denied must be error")
            try expect(byID["g-unavail"]?.status == "error" && byID["g-unavail"]?.errorKind == "unavailable", "unavailable must be error")
            try expect(byID["g-bad-utf8"]?.status == "error" && byID["g-bad-utf8"]?.errorKind == "invalid_data", "bad utf-8 must be error")
            try expect(byID["g-bad-query"]?.status == "error" && byID["g-bad-query"]?.errorKind == "invalid_query", "blank account must be invalid_query")

            try expect(byID["e-g-empty"]?.status == "ok" && byID["e-g-empty"]?.exists == true, "exists empty must be ok/true")
            try expect(byID["e-g-missing"]?.status == "missing" && byID["e-g-missing"]?.exists == false, "exists missing must be missing/false")
            try expect(byID["e-g-locked"]?.status == "error" && byID["e-g-locked"]?.errorKind == "locked", "exists locked must be error")
            try expect(byID["e-g-denied"]?.status == "error" && byID["e-g-denied"]?.errorKind == "denied", "exists denied must be error")
            try expect(byID["e-g-unavail"]?.status == "error" && byID["e-g-unavail"]?.errorKind == "unavailable", "exists unavailable must be error")
            try expect(byID["e-g-bad-utf8"]?.status == "ok" && byID["e-g-bad-utf8"]?.exists == true, "exists must ignore invalid payload bytes")
            try expect(byID["e-g-bad-query"]?.status == "error" && byID["e-g-bad-query"]?.errorKind == "invalid_query", "exists blank account must be invalid_query")

            // Blank id / callback_route rejected synchronously without scheduling callbacks.
            cap.clear()
            try expect(!probe_keychain_get_checked(id: "  ", service: "svc", account: "empty", callback_route: "@test/probe:kc_cb"), "blank id rejected")
            try expect(!probe_keychain_get_checked(id: "r1", service: "svc", account: "empty", callback_route: "  "), "blank route rejected")
            try expect(!probe_keychain_exists_checked(id: "", service: "svc", account: "empty", callback_route: "@test/probe:kc_cb"), "blank exists id rejected")
            try expect(!probe_keychain_exists_checked(id: "r2", service: "svc", account: "empty", callback_route: ""), "blank exists route rejected")
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
            try expect(cap.count == 0, "blank id/route must not emit callbacks")

            // Malformed arity and opener type fail closed on generated binding.
            for route in ["@faberlang/apple:keychain/get_checked", "@faberlang/apple:keychain/exists_checked"] {
                for badArgs in [[], ["a"], ["a", "b"], ["a", "b", "c"]] {
                    try expectFault(kind: "invalid_argument") {
                        _ = try FaberSermo.open(route, opener: badArgs).readBool()
                    }
                }
                try expectFault(kind: "wrong_type") {
                    _ = try FaberSermo.open(route, opener: nil).readBool()
                }
            }
        }

        record("apple:keychain/checked :: matrix-dynamic-short-and-canonical-and-teardown") {
            let gate = DispatchSemaphore(value: 0)
            let entered = DispatchSemaphore(value: 0)
            let fakeHost = FakeKeychainHost(defaultsSuiteName: context.suiteName) { query, expectsData in
                #if canImport(Security)
                let account = (query[kSecAttrAccount as String] as? String) ?? ""
                #else
                let account = (query["acct"] as? String) ?? ""
                #endif
                if account == "delayed" {
                    entered.signal()
                    gate.wait()
                }
                return FaberAppleKeychainQueryResponse(
                    status: statusSuccess,
                    payload: expectsData ? .data(Data("ok-\(account)".utf8)) : .none
                )
            }
            let cap = CallbackCapture()
            fakeHost.install()
            FaberSermo.registerRoute("@test/probe:kc_dyn") { opener in
                cap.append((opener as? String) ?? "")
                return nil
            }

            // Short and canonical dynamic dispatch return actual callbacks on main actor.
            let routes: [(route: String, id: String, operation: String)] = [
                ("apple:keychain/get_checked", "short-get", "get"),
                ("@faberlang/apple:keychain/get_checked", "canon-get", "get"),
                ("apple:keychain/exists_checked", "short-exists", "exists"),
                ("@faberlang/apple:keychain/exists_checked", "canon-exists", "exists"),
            ]
            for entry in routes {
                for badArgs in [[], ["a", "b", "c"]] {
                    try expectFault(kind: "invalid_argument") {
                        _ = try FaberSermo.open(entry.route, opener: badArgs).readBool()
                    }
                }
                try expectFault(kind: "wrong_type") {
                    _ = try FaberSermo.open(entry.route, opener: 99).readBool()
                }
                let ok = try FaberSermo.open(
                    entry.route,
                    opener: [entry.id, "org.faberlang.probe", "fast", "@test/probe:kc_dyn"]
                ).readBool()
                try expect(ok, "\(entry.route) must return true")
            }
            try pumpMain(until: { cap.count == routes.count })
            try expect(cap.all.allSatisfy(\.onMain), "dynamic callbacks must run on main thread")
            var dynByID: [String: FaberAppleKeychainLookupResponse] = [:]
            for item in cap.all {
                guard let decoded = FaberAppleKeychain.decodeLookupResponse(item.payload) else {
                    throw ProbeError(message: "failed to decode dynamic callback payload: \(item.payload)")
                }
                try expect(dynByID[decoded.id] == nil, "duplicate dynamic callback for \(decoded.id)")
                dynByID[decoded.id] = decoded
            }
            for entry in routes {
                guard let resp = dynByID[entry.id] else {
                    throw ProbeError(message: "missing dynamic callback for \(entry.id)")
                }
                try expectEqual(resp.operation, entry.operation)
                try expectEqual(resp.status, "ok")
                if entry.operation == "get" {
                    try expect(resp.value == "ok-fast", "unexpected value for \(entry.id)")
                } else {
                    try expect(resp.exists == true, "unexpected exists for \(entry.id)")
                }
            }

            // Delayed lookup dropped on teardown (resetPendingLookups).
            cap.clear()
            let enqueued = try FaberSermo.open(
                "apple:keychain/get_checked",
                opener: ["late-id", "org.faberlang.probe", "delayed", "@test/probe:kc_dyn"]
            ).readBool()
            try expect(enqueued, "delayed lookup must enqueue")
            try expect(entered.wait(timeout: .now() + .seconds(2)) == .success, "worker should enter executor")
            FaberAppleKeychain.resetPendingLookups()
            gate.signal()
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.08))
            try expect(cap.count == 0, "teardown must drop late callback")
        }
    }

    private static func verifyNotifyGetStatusMatrix(
        context: RouteProbeContext,
        record: (String, () throws -> Void) -> Void
    ) {
        final class CallbackCapture: @unchecked Sendable {
            private let lock = NSLock()
            private var entries: [(payload: String, onMain: Bool)] = []

            func append(_ payload: String) {
                let onMain = Thread.isMainThread
                lock.lock()
                entries.append((payload: payload, onMain: onMain))
                lock.unlock()
            }

            func clear() {
                lock.lock()
                entries.removeAll()
                lock.unlock()
            }

            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return entries.count
            }

            var all: [(payload: String, onMain: Bool)] {
                lock.lock()
                defer { lock.unlock() }
                return entries
            }
        }

        func pumpMain(until predicate: () -> Bool, timeout: TimeInterval = 2.0) throws {
            let deadline = Date().addingTimeInterval(timeout)
            while !predicate() && Date() < deadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }
            if !predicate() {
                throw ProbeError(message: "timed out waiting for main-actor notification callback")
            }
        }

        record("apple:notify/get_status :: matrix-generated-and-snapshot") {
            let host = FaberAppleHost(defaultsSuiteName: context.suiteName)
            let cap = CallbackCapture()
            installFaberHost(host)
            faberInstallRoutes()
            FaberSermo.registerRoute("@test/probe:notify_cb") { opener in
                cap.append((opener as? String) ?? "")
                return nil
            }

            // Cold start snapshot is strictly false and nonblocking.
            try expect(FaberAppleNotify.lastKnownStatus == nil, "cold start lastKnownStatus must be nil")
            try expect(try host.apple_notify_is_allowed() == false, "cold start is_allowed must be false")

            // Blank/whitespace callback routes are rejected synchronously without callbacks.
            for blank in ["", "   ", "\n\t"] {
                try expect(!probe_notify_get_status(callback_route: blank), "blank route must return false")
                try expect(!(try host.apple_notify_get_status(blank)), "host blank route must return false")
            }
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
            try expect(cap.count == 0, "blank routes must not emit callbacks")

            // Unbundled CLI host returns true and delivers exactly one main-actor "unavailable" reply.
            let accepted = probe_notify_get_status(callback_route: "  @test/probe:notify_cb  ")
            try expect(accepted, "generated probe_notify_get_status must return true")
            try pumpMain(until: { cap.count == 1 })
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03))
            try expect(cap.count == 1, "expected exactly one reply, got \(cap.count)")
            try expect(cap.all[0].onMain, "callback must run on main thread")
            try expectEqual(cap.all[0].payload, "unavailable")
            try expect(FaberAppleNotify.lastKnownStatus == .unavailable, "snapshot must update to unavailable")
            try expect(try host.apple_notify_is_allowed() == false, "unavailable snapshot must keep is_allowed false")

            // Teardown resets cached snapshot back to cold start.
            FaberAppleNotify.resetPendingLookups()
            try expect(FaberAppleNotify.lastKnownStatus == nil, "reset must clear lastKnownStatus")
            try expect(try host.apple_notify_is_allowed() == false, "reset must return is_allowed to false")
        }

        record("apple:notify/get_status :: matrix-dynamic-short-and-canonical-and-malformed") {
            let host = FaberAppleHost(defaultsSuiteName: context.suiteName)
            let cap = CallbackCapture()
            host.install()
            FaberSermo.registerRoute("@test/probe:notify_dyn") { opener in
                cap.append((opener as? String) ?? "")
                return nil
            }

            let routes = [
                "apple:notify/get_status",
                "@faberlang/apple:notify/get_status",
            ]
            for route in routes {
                cap.clear()
                try expectFault(kind: "wrong_type") {
                    _ = try FaberSermo.open(route, opener: 99).readBool()
                }
                try expectFault(kind: "wrong_type") {
                    _ = try FaberSermo.open(route, opener: ["bad"]).readBool()
                }
                let blankResult = try FaberSermo.open(route, opener: "   ").readBool()
                try expect(!blankResult, "\(route) must reject blank callback route")
                try expect(cap.count == 0, "\(route) must not invoke callback on blank route")

                let accepted = try FaberSermo.open(route, opener: "@test/probe:notify_dyn").readBool()
                try expect(accepted, "\(route) must return true")
                try pumpMain(until: { cap.count == 1 })
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03))
                try expect(cap.count == 1, "\(route) must emit exactly one callback")
                try expect(cap.all[0].onMain, "\(route) callback must execute on main thread")
                try expectEqual(cap.all[0].payload, "unavailable")

                let allowed = try FaberSermo.open(
                    route.replacingOccurrences(of: "get_status", with: "is_allowed")
                ).readBool()
                try expect(!allowed, "is_allowed snapshot must remain false when unavailable")
            }
        }
    }

    private static func verifyInboundURLMatrix(
        context: RouteProbeContext,
        record: (String, () throws -> Void) -> Void
    ) {
        final class URLCapture: @unchecked Sendable {
            var events: [FaberAppleInboundURLEvent] = []
            var allOnMain = true
        }

        record("apple:url/inbound :: matrix-generated-callbacks-and-malformed") {
            let v1 = URLCapture()
            let v2 = URLCapture()

            faberInstallRoutes()
            installFaberHost(context.host)
            FaberSermo.registerRoute("@test/probe:url_v1") { opener in
                v1.allOnMain = v1.allOnMain && Thread.isMainThread
                if let raw = opener as? String, let ev = FaberAppleURL.decodeInboundEvent(raw) {
                    v1.events.append(ev)
                }
                return nil
            }
            FaberSermo.registerRoute("@test/probe:url_v2") { opener in
                v2.allOnMain = v2.allOnMain && Thread.isMainThread
                if let raw = opener as? String, let ev = FaberAppleURL.decodeInboundEvent(raw) {
                    v2.events.append(ev)
                }
                return nil
            }

            // Cold-start event with percent encoding, query, and fragment buffered before first subscribe.
            let coldURL = "faberprobe://cold/a%20b?token=x%3Dy#frag%201"
            try expect(FaberAppleURL.reportInboundURL(coldURL, source: .openURL), "cold-start URL buffered")
            // Duplicate via different hook suppressed.
            try expect(!FaberAppleURL.reportInboundURL(coldURL, source: .appDelegate), "cross-hook duplicate suppressed")
            // Malformed input rejected.
            try expect(!FaberAppleURL.reportInboundURL("not a url", source: .openURL), "malformed rejected")
            // Outbound open contract remains available and rejects malformed URL.
            try expect(!probe_url_open(url: "not a valid url"), "outbound open rejects malformed URL")

            try expect(probe_url_subscribe_inbound(name: "main", callback_route: "@test/probe:url_v1"), "subscribe succeeds")
            try expect(v1.allOnMain, "callback must run on main thread")
            try expect(v1.events == [FaberAppleInboundURLEvent(url: coldURL, source: .openURL, coldStart: true)], "cold-start event mismatch")

            // Universal Link via synthetic NSUserActivityTypeBrowsingWeb.
            let ulURL = "https://example.test/doc/a%20b?k=v%262#sec"
            let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
            activity.webpageURL = URL(string: ulURL)
            try expect(FaberAppleURL.reportUserActivity(activity), "universal link forwarded")
            try expect(!FaberAppleURL.reportInboundURL(ulURL, source: .openURL), "universal link openURL dup suppressed")
            try expect(v1.events.count == 2, "expected 2 events on v1")
            try expect(v1.events[1] == FaberAppleInboundURLEvent(url: ulURL, source: .universalLink, coldStart: false), "universal link mismatch")

            // Replace subscription: no cold-start replay; future events go to v2 only.
            try expect(probe_url_subscribe_inbound(name: "main", callback_route: "@test/probe:url_v2"), "replace succeeds")
            try expect(v2.events.isEmpty, "replace must not replay stale cold-start event")
            let warmURL = "faberprobe://warm/item"
            try expect(FaberAppleURL.reportInboundURL(warmURL, source: .openURL), "warm event delivered")
            try expect(v1.events.count == 2, "replaced v1 must stop receiving events")
            try expect(v2.events == [FaberAppleInboundURLEvent(url: warmURL, source: .openURL, coldStart: false)], "v2 mismatch")

            // Unsubscribe stops delivery and drops events while unsubscribed.
            try expect(probe_url_unsubscribe_inbound(name: "main"), "unsubscribe succeeds")
            try expect(!probe_url_unsubscribe_inbound(name: "main"), "second unsubscribe returns false")
            try expect(!FaberAppleURL.reportInboundURL("faberprobe://after-unsub", source: .openURL), "unsubscribed event dropped")
            try expect(v2.events.count == 1, "unsubscribed v2 must stop receiving events")

            // Blank/whitespace names and routes return false.
            try expect(!probe_url_subscribe_inbound(name: "", callback_route: "@test/probe:url_v1"), "blank name rejected")
            try expect(!probe_url_subscribe_inbound(name: "main", callback_route: "  "), "blank route rejected")
            try expect(!probe_url_unsubscribe_inbound(name: "  "), "blank unsubscribe rejected")

            // Malformed arity and opener type on generated FaberHost binding.
            for badArgs in [[], ["only-name"]] {
                try expectFault(kind: "invalid_argument") {
                    _ = try FaberSermo.open("@faberlang/apple:url/subscribe_inbound", opener: badArgs).readBool()
                }
            }
            try expectFault(kind: "wrong_type") {
                _ = try FaberSermo.open("@faberlang/apple:url/subscribe_inbound", opener: nil).readBool()
            }
            try expectFault(kind: "wrong_type") {
                _ = try FaberSermo.open("@faberlang/apple:url/unsubscribe_inbound", opener: nil).readBool()
            }
        }

        record("apple:url/inbound :: matrix-dynamic-short-and-canonical") {
            let cap = URLCapture()
            context.host.install()
            FaberSermo.registerRoute("@test/probe:dyn_url") { opener in
                cap.allOnMain = cap.allOnMain && Thread.isMainThread
                if let raw = opener as? String, let ev = FaberAppleURL.decodeInboundEvent(raw) {
                    cap.events.append(ev)
                }
                return nil
            }

            for pair in [
                (sub: "apple:url/subscribe_inbound", unsub: "apple:url/unsubscribe_inbound", name: "dyn-short", url: "faberprobe://dyn-short?x=1%202#s"),
                (sub: "@faberlang/apple:url/subscribe_inbound", unsub: "@faberlang/apple:url/unsubscribe_inbound", name: "dyn-canon", url: "faberprobe://dyn-canon?y=3%204#c"),
            ] {
                FaberAppleURL.resetInbound()
                cap.events.removeAll()
                let subOK = try FaberSermo.open(pair.sub, opener: [pair.name, "@test/probe:dyn_url"]).readBool()
                try expect(subOK, "\(pair.sub) must return true")
                try expect(FaberAppleURL.reportInboundURL(pair.url, source: .openURL), "\(pair.sub) event accepted")
                try expect(cap.events == [FaberAppleInboundURLEvent(url: pair.url, source: .openURL, coldStart: false)], "\(pair.sub) callback mismatch")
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

    private static func verifyIOSHapticsMatrix(
        context: RouteProbeContext,
        record: (String, () throws -> Void) -> Void
    ) {
        record("apple:ios/haptics/selection :: generated-and-dynamic-matrix") {
            // Absent host fails closed and wrapper fallback cannot match expected payload.
            FaberSermo.reset()
            faberInstallRoutes()
            try expectFault(kind: "unavailable") {
                _ = try FaberSermo.open("@faberlang/apple:ios/haptics/selection", opener: nil).readText()
            }
            try expectEqual(probe_haptics_selection(), "rejected\nhost_unavailable")

            // Generated wrapper & answer route.
            FaberSermo.reset()
            faberInstallRoutes()
            installFaberHost(context.host)
            let genVal = probe_haptics_selection()
            try expectEqual(genVal, "rejected\nunsupported")
            guard let answerVal = try FaberSermo.answer(
                "@faberlang/apple-host-probe:haptics_selection",
                opener: nil
            ) as? String else {
                throw ProbeError(message: "haptics_selection answer route did not return String")
            }
            try expectEqual(answerVal, "rejected\nunsupported")

            // Short and canonical dynamic dispatch + unknown route fault.
            FaberSermo.reset()
            context.host.install()
            for route in ["apple:ios/haptics/selection", "@faberlang/apple:ios/haptics/selection"] {
                let dynVal = try FaberSermo.open(route, opener: nil).readText()
                try expectEqual(dynVal, "rejected\nunsupported")
            }
            try expectFault(kind: "unavailable") {
                _ = try FaberSermo.open("@faberlang/apple:ios/haptics/selection_unknown", opener: nil).readText()
            }
        }

        record("apple:ios/haptics/impact :: matrix-styles-and-malformed") {
            let cases: [(style: String, expected: String)] = [
                ("light", "rejected\nunsupported"),
                ("medium", "rejected\nunsupported"),
                ("heavy", "rejected\nunsupported"),
                ("soft", "rejected\nunsupported"),
                ("rigid", "rejected\nunsupported"),
                ("", "rejected\ninvalid_style"),
                ("LIGHT", "rejected\ninvalid_style"),
                (" light", "rejected\ninvalid_style"),
                ("unknown", "rejected\ninvalid_style"),
                ("success", "rejected\ninvalid_style"),
            ]
            for entry in cases {
                FaberSermo.reset()
                faberInstallRoutes()
                installFaberHost(context.host)
                let genVal = probe_haptics_impact(style: entry.style)
                try expectEqual(genVal, entry.expected)
                guard let parsed = FaberAppleHapticsResult.parse(genVal) else {
                    throw ProbeError(message: "impact(\(entry.style)): failed to parse \(String(reflecting: genVal))")
                }
                try expectEqual(parsed.wireValue, entry.expected)
                guard let answerVal = try FaberSermo.answer(
                    "@faberlang/apple-host-probe:haptics_impact",
                    opener: entry.style
                ) as? String else {
                    throw ProbeError(message: "haptics_impact answer route did not return String")
                }
                try expectEqual(answerVal, entry.expected)

                FaberSermo.reset()
                context.host.install()
                for route in ["apple:ios/haptics/impact", "@faberlang/apple:ios/haptics/impact"] {
                    try expectEqual(try FaberSermo.open(route, opener: entry.style).readText(), entry.expected)
                }
            }

            FaberSermo.reset()
            context.host.install()
            for route in ["apple:ios/haptics/impact", "@faberlang/apple:ios/haptics/impact"] {
                try expectFault(kind: "wrong_type") {
                    _ = try FaberSermo.open(route, opener: 42).readText()
                }
            }
        }

        record("apple:ios/haptics/notification :: matrix-kinds-and-malformed") {
            let cases: [(kind: String, expected: String)] = [
                ("success", "rejected\nunsupported"),
                ("warning", "rejected\nunsupported"),
                ("error", "rejected\nunsupported"),
                ("", "rejected\ninvalid_style"),
                ("SUCCESS", "rejected\ninvalid_style"),
                (" error", "rejected\ninvalid_style"),
                ("info", "rejected\ninvalid_style"),
                ("medium", "rejected\ninvalid_style"),
            ]
            for entry in cases {
                FaberSermo.reset()
                faberInstallRoutes()
                installFaberHost(context.host)
                let genVal = probe_haptics_notification(kind: entry.kind)
                try expectEqual(genVal, entry.expected)
                guard let parsed = FaberAppleHapticsResult.parse(genVal) else {
                    throw ProbeError(message: "notification(\(entry.kind)): failed to parse \(String(reflecting: genVal))")
                }
                try expectEqual(parsed.wireValue, entry.expected)
                guard let answerVal = try FaberSermo.answer(
                    "@faberlang/apple-host-probe:haptics_notification",
                    opener: entry.kind
                ) as? String else {
                    throw ProbeError(message: "haptics_notification answer route did not return String")
                }
                try expectEqual(answerVal, entry.expected)

                FaberSermo.reset()
                context.host.install()
                for route in ["apple:ios/haptics/notification", "@faberlang/apple:ios/haptics/notification"] {
                    try expectEqual(try FaberSermo.open(route, opener: entry.kind).readText(), entry.expected)
                }
            }

            FaberSermo.reset()
            context.host.install()
            for route in ["apple:ios/haptics/notification", "@faberlang/apple:ios/haptics/notification"] {
                try expectFault(kind: "wrong_type") {
                    _ = try FaberSermo.open(route, opener: 42).readText()
                }
            }
        }
    }

    private static func verifyNetMatrix(
        context: RouteProbeContext,
        record: (String, () throws -> Void) -> Void
    ) {
        final class CallbackCapture: @unchecked Sendable {
            private let lock = NSLock()
            private var entries: [(payload: String, onMain: Bool)] = []

            func append(_ payload: String) {
                let onMain = Thread.isMainThread
                lock.lock()
                entries.append((payload: payload, onMain: onMain))
                lock.unlock()
            }

            func clear() {
                lock.lock()
                entries.removeAll()
                lock.unlock()
            }

            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return entries.count
            }

            var all: [(payload: String, onMain: Bool)] {
                lock.lock()
                defer { lock.unlock() }
                return entries
            }
        }

        func pumpMain(until predicate: () -> Bool, timeout: TimeInterval = 5.0) throws {
            let deadline = Date().addingTimeInterval(timeout)
            while !predicate() && Date() < deadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }
            if !predicate() {
                throw ProbeError(message: "timed out waiting for main-actor network path callback")
            }
        }

        record("apple:net :: matrix-generated-real-monitor-and-fallback") {
            let host = FaberAppleHost(defaultsSuiteName: context.suiteName)
            let v1 = CallbackCapture()
            let v2 = CallbackCapture()

            // No-host fallback for current() distinguishes host unavailability from offline.
            faberInstallRoutes()
            let fallbackJSON = probe_net_current()
            guard let fallback = FaberAppleNet.decodeCurrentSnapshot(fallbackJSON) else {
                throw ProbeError(message: "failed to decode no-host net_current fallback: \(fallbackJSON)")
            }
            try expect(!fallback.observed, "no-host fallback must have observed=false")
            try expectEqual(fallback.status, "unavailable")

            installFaberHost(host)
            FaberSermo.registerRoute("@test/probe:net_v1") { opener in
                v1.append((opener as? String) ?? "")
                return nil
            }
            FaberSermo.registerRoute("@test/probe:net_v2") { opener in
                v2.append((opener as? String) ?? "")
                return nil
            }

            // Before first observation: pending, NOT offline (unsatisfied).
            guard let pending = FaberAppleNet.decodeCurrentSnapshot(probe_net_current()) else {
                throw ProbeError(message: "failed to decode initial probe_net_current")
            }
            try expect(pending == .pending, "initial snapshot must be pending, got \(pending)")

            // Blank inputs fail closed without starting monitor.
            try expect(!probe_net_subscribe(name: "  ", callback_route: "@test/probe:net_v1"), "blank name rejected")
            try expect(!probe_net_subscribe(name: "main", callback_route: "  "), "blank route rejected")
            try expect(!probe_net_unsubscribe(name: "  "), "blank unsubscribe rejected")
            try expect(!FaberAppleNet.isMonitoring, "blank subscribe must not start monitor")

            // Subscribe via generated FaberHost call -> real NWPathMonitor starts & reports on main actor.
            try expect(probe_net_subscribe(name: "main", callback_route: "@test/probe:net_v1"), "subscribe must succeed")
            try expect(FaberAppleNet.isMonitoring, "monitor must be active after subscribe")
            try pumpMain(until: { v1.count >= 1 })
            try expect(v1.all.allSatisfy(\.onMain), "net callback must run on main thread")
            guard let ev1 = FaberAppleNet.decodeEvent(v1.all[0].payload) else {
                throw ProbeError(message: "failed to decode net event: \(v1.all[0].payload)")
            }
            try expectEqual(ev1.name, "main")
            try expect(!ev1.subscriptionID.isEmpty, "subscription_id must be non-empty")
            try expect(ev1.sequence >= 1, "sequence must be >= 1")
            try expect(ev1.status != .unavailable, "real Apple host monitor must not report unavailable")

            // Generated answer route for probe:net_current reflects observed state.
            guard let answerJSON = try FaberSermo.answer("@faberlang/apple-host-probe:net_current") as? String,
                  let observed = FaberAppleNet.decodeCurrentSnapshot(answerJSON)
            else {
                throw ProbeError(message: "answer route probe:net_current did not return decodable JSON")
            }
            try expect(observed.observed, "snapshot must report observed=true after first event")
            try expect(observed.status != "pending", "observed status must not remain pending")
            try expectEqual(observed.status, ev1.status.rawValue)

            // Replace subscription via generated call -> v2 gets immediate initial delivery with new subscription_id.
            try expect(probe_net_subscribe(name: "main", callback_route: "@test/probe:net_v2"), "replace must succeed")
            try pumpMain(until: { v2.count >= 1 })
            try expect(v2.all.allSatisfy(\.onMain), "replacement callback must run on main thread")
            guard let ev2 = FaberAppleNet.decodeEvent(v2.all[0].payload) else {
                throw ProbeError(message: "failed to decode replacement net event: \(v2.all[0].payload)")
            }
            try expect(ev2.subscriptionID != ev1.subscriptionID, "replacement must issue new subscription_id")
            try expect(ev2.sequence > ev1.sequence, "replacement initial event must advance sequence")

            // Unsubscribe stops monitor & resets current back to pending.
            try expect(probe_net_unsubscribe(name: "main"), "unsubscribe must succeed")
            try expect(!probe_net_unsubscribe(name: "main"), "repeat unsubscribe must return false")
            try expect(!FaberAppleNet.isMonitoring, "last unsubscribe must stop monitor")
            guard let stopped = FaberAppleNet.decodeCurrentSnapshot(probe_net_current()) else {
                throw ProbeError(message: "failed to decode stopped probe_net_current")
            }
            try expect(stopped == .pending, "stopped snapshot must return to pending")
        }

        record("apple:net :: matrix-dynamic-short-and-canonical-and-malformed") {
            let host = FaberAppleHost(defaultsSuiteName: context.suiteName)
            let cap = CallbackCapture()
            host.install()
            FaberSermo.registerRoute("@test/probe:net_dyn") { opener in
                cap.append((opener as? String) ?? "")
                return nil
            }

            let pairs = [
                (sub: "apple:net/subscribe", unsub: "apple:net/unsubscribe", cur: "apple:net/current", name: "dyn-short"),
                (sub: "@faberlang/apple:net/subscribe", unsub: "@faberlang/apple:net/unsubscribe", cur: "@faberlang/apple:net/current", name: "dyn-canon"),
            ]
            for pair in pairs {
                cap.clear()
                for badArgs in [[], ["only-name"]] {
                    try expectFault(kind: "invalid_argument") {
                        _ = try FaberSermo.open(pair.sub, opener: badArgs).readBool()
                    }
                }
                try expectFault(kind: "wrong_type") {
                    _ = try FaberSermo.open(pair.sub, opener: 42).readBool()
                }
                try expectFault(kind: "wrong_type") {
                    _ = try FaberSermo.open(pair.unsub, opener: 42).readBool()
                }

                let ok = try FaberSermo.open(pair.sub, opener: [pair.name, "@test/probe:net_dyn"]).readBool()
                try expect(ok, "\(pair.sub) must return true")
                try pumpMain(until: { cap.count >= 1 })
                try expect(cap.all.allSatisfy(\.onMain), "\(pair.sub) callback must run on main thread")
                guard let ev = FaberAppleNet.decodeEvent(cap.all[0].payload) else {
                    throw ProbeError(message: "\(pair.sub) payload failed decoding: \(cap.all[0].payload)")
                }
                try expectEqual(ev.name, pair.name)

                let curJSON = try FaberSermo.open(pair.cur).readText()
                guard let cur = FaberAppleNet.decodeCurrentSnapshot(curJSON) else {
                    throw ProbeError(message: "\(pair.cur) payload failed decoding: \(curJSON)")
                }
                try expect(cur.observed, "\(pair.cur) must report observed=true")

                try expect(try FaberSermo.open(pair.unsub, opener: pair.name).readBool(), "\(pair.unsub) must return true")
                try expect(!(try FaberSermo.open(pair.unsub, opener: pair.name).readBool()), "\(pair.unsub) repeat must return false")
                try expect(!FaberAppleNet.isMonitoring, "\(pair.unsub) must stop monitor")
            }
        }
    }

    private static func verifyIOSBiometricsMatrix(
        context: RouteProbeContext,
        record: (String, () throws -> Void) -> Void
    ) {
        final class ProbeBiometricsContext: FaberAppleBiometricsContext, @unchecked Sendable {
            private let lock = NSLock()
            private let configuredType: FaberAppleBiometryType
            private let configuredCanEvaluate: Bool
            private let configuredError: NSError?
            private var _canEvaluateCalls = 0
            private var _evaluateCalls = 0

            var canEvaluateCalls: Int {
                lock.lock()
                defer { lock.unlock() }
                return _canEvaluateCalls
            }

            var evaluateCalls: Int {
                lock.lock()
                defer { lock.unlock() }
                return _evaluateCalls
            }

            init(
                biometryType: FaberAppleBiometryType,
                canEvaluate: Bool,
                error: NSError? = nil
            ) {
                self.configuredType = biometryType
                self.configuredCanEvaluate = canEvaluate
                self.configuredError = error
            }

            var biometryType: FaberAppleBiometryType { configuredType }

            func canEvaluatePolicy(_ policy: FaberAppleBiometricsPolicy, error: inout NSError?) -> Bool {
                lock.lock()
                _canEvaluateCalls += 1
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
                reply(false, FaberAppleBiometricsContextError(status: .unavailable, message: "unexpected prompt"))
            }

            func invalidate() {}
        }

        record("apple:ios/biometrics/availability :: matrix-platform-default") {
            let raw = FaberAppleBiometrics.availabilityJSON()
            guard let parsed = FaberAppleBiometricsAvailability.parse(raw) else {
                throw ProbeError(message: "default payload failed to parse: \(String(reflecting: raw))")
            }
            try expect(!parsed.authenticated, "default payload must never set authenticated=true")
            #if !os(iOS)
            try expect(!parsed.available, "non-iOS default must not report available=true")
            try expectEqual(parsed.status.rawValue, FaberAppleBiometricsStatus.unsupported.rawValue)
            try expectEqual(parsed.biometryType.rawValue, FaberAppleBiometryType.none.rawValue)
            #endif
        }

        let matrix: [(label: String, type: FaberAppleBiometryType, canEval: Bool, error: NSError?, available: Bool, status: FaberAppleBiometricsStatus)] = [
            ("available-face-id", .faceID, true, nil, true, .available),
            ("available-touch-id", .touchID, true, nil, true, .available),
            ("available-unknown", .unknown, true, nil, true, .available),
            ("not-available", .none, false, FaberAppleBiometricsContextError(status: .notAvailable, code: -6, message: "no hardware") as NSError, false, .notAvailable),
            ("not-enrolled", .faceID, false, FaberAppleBiometricsContextError(status: .notEnrolled, code: -7, message: "not enrolled") as NSError, false, .notEnrolled),
            ("passcode-not-set", .touchID, false, FaberAppleBiometricsContextError(status: .passcodeNotSet, code: -5, message: "passcode not set") as NSError, false, .passcodeNotSet),
            ("lockout", .faceID, false, FaberAppleBiometricsContextError(status: .lockout, code: -8, message: "locked out") as NSError, false, .lockout),
            ("other-unavailable", .faceID, false, FaberAppleBiometricsContextError(status: .unavailable, code: -9, message: "policy failed") as NSError, false, .unavailable),
        ]

        record("apple:ios/biometrics/availability :: matrix-generated-and-dynamic") {
            for entry in matrix {
                let fake = ProbeBiometricsContext(
                    biometryType: entry.type,
                    canEvaluate: entry.canEval,
                    error: entry.error
                )
                let injectedHost = FaberAppleHost(
                    defaultsSuiteName: context.suiteName,
                    biometricsContextFactory: { fake }
                )

                FaberSermo.reset()
                faberInstallRoutes()
                installFaberHost(injectedHost)
                let genRaw = probe_ios_biometrics_availability()
                guard let genParsed = FaberAppleBiometricsAvailability.parse(genRaw) else {
                    throw ProbeError(message: "\(entry.label): generated payload failed to parse: \(String(reflecting: genRaw))")
                }
                guard let answerRaw = try FaberSermo.answer("@faberlang/apple-host-probe:ios_biometrics_availability") as? String else {
                    throw ProbeError(message: "\(entry.label): answer route did not return String")
                }
                try expectEqual(answerRaw, genRaw)

                FaberSermo.reset()
                injectedHost.install()
                let shortRaw = try FaberSermo.open("apple:ios/biometrics/availability").readText()
                let canonRaw = try FaberSermo.open("@faberlang/apple:ios/biometrics/availability").readText()
                try expectEqual(shortRaw, genRaw)
                try expectEqual(canonRaw, genRaw)

                try expect(genParsed.available == entry.available, "\(entry.label): unexpected available=\(genParsed.available)")
                try expectEqual(genParsed.status.rawValue, entry.status.rawValue)
                try expectEqual(genParsed.biometryType.rawValue, entry.type.rawValue)
                try expect(!genParsed.authenticated, "\(entry.label): authenticated must stay false")
                try expect(fake.canEvaluateCalls == 4, "\(entry.label): expected 4 canEvaluatePolicy calls, got \(fake.canEvaluateCalls)")
                try expect(fake.evaluateCalls == 0, "\(entry.label): capability check must never call evaluatePolicy")
            }
        }

        record("apple:ios/biometrics/availability :: matrix-malformed-openers") {
            context.host.install()
            let malformedOpeners: [Any] = [42, "unexpected", ["extra"]]
            for route in ["apple:ios/biometrics/availability", "@faberlang/apple:ios/biometrics/availability"] {
                for bad in malformedOpeners {
                    try expectFault(kind: "wrong_type") {
                        _ = try FaberSermo.open(route, opener: bad).readText()
                    }
                }
            }
            let boxedNil: String? = nil
            for route in ["apple:ios/biometrics/availability", "@faberlang/apple:ios/biometrics/availability"] {
                let raw = try FaberSermo.open(route, opener: boxedNil as Any).readText()
                guard FaberAppleBiometricsAvailability.parse(raw) != nil else {
                    throw ProbeError(message: "boxed nil opener returned invalid payload: \(String(reflecting: raw))")
                }
            }
        }

        // Authenticate & Cancel probe matrix (generated + dynamic short/canonical + malformed + callbacks).
        final class ProbeAuthContext: FaberAppleBiometricsContext, @unchecked Sendable {
            private let lock = NSLock()
            private let configuredType: FaberAppleBiometryType
            private let autoReply: (Bool, Error?)?
            private var _invalidateCalls = 0
            private var _savedReply: (@Sendable (Bool, Error?) -> Void)?

            var invalidateCalls: Int {
                lock.lock(); defer { lock.unlock() }; return _invalidateCalls
            }

            init(biometryType: FaberAppleBiometryType = .faceID, autoReply: (Bool, Error?)? = nil) {
                self.configuredType = biometryType
                self.autoReply = autoReply
            }

            var biometryType: FaberAppleBiometryType { configuredType }

            func canEvaluatePolicy(_ policy: FaberAppleBiometricsPolicy, error: inout NSError?) -> Bool {
                true
            }

            func evaluatePolicy(
                _ policy: FaberAppleBiometricsPolicy,
                localizedReason: String,
                reply: @escaping @Sendable (Bool, Error?) -> Void
            ) {
                lock.lock()
                _savedReply = reply
                lock.unlock()
                if let autoReply {
                    reply(autoReply.0, autoReply.1)
                }
            }

            func triggerReply(success: Bool, error: Error? = nil) {
                lock.lock()
                let reply = _savedReply
                lock.unlock()
                reply?(success, error)
            }

            func invalidate() {
                lock.lock()
                _invalidateCalls += 1
                lock.unlock()
            }
        }

        final class AuthContextQueue: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [ProbeAuthContext]
            init(_ items: [ProbeAuthContext]) { self.items = items }
            func next() -> (any FaberAppleBiometricsContext)? {
                lock.lock(); defer { lock.unlock() }
                return items.isEmpty ? nil : items.removeFirst()
            }
        }

        final class AuthCallbackCapture: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [(payload: String, onMain: Bool)] = []
            var count: Int { lock.lock(); defer { lock.unlock() }; return items.count }
            var all: [(payload: String, onMain: Bool)] { lock.lock(); defer { lock.unlock() }; return items }
            func append(_ payload: String) {
                lock.lock()
                items.append((payload, Thread.isMainThread))
                lock.unlock()
            }
        }

        func pumpAuthMain(timeout: TimeInterval = 2.0, until predicate: () -> Bool) throws {
            let deadline = Date().addingTimeInterval(timeout)
            while !predicate() && Date() < deadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }
            if !predicate() {
                throw ProbeError(message: "timed out waiting for main-actor biometric callback")
            }
        }

        record("apple:ios/biometrics/authenticate :: matrix-platform-default") {
            let cap = AuthCallbackCapture()
            context.host.install()
            FaberSermo.registerRoute("@test/probe:bio_default_cb") { opener in
                cap.append((opener as? String) ?? "")
                return nil
            }
            #if !os(iOS)
            for route in ["apple:ios/biometrics/authenticate", "@faberlang/apple:ios/biometrics/authenticate"] {
                let raw = try FaberSermo.open(route, opener: ["def-1", "Unlock", "@test/probe:bio_default_cb"]).readText()
                try expectEqual(raw, "rejected\nunsupported")
            }
            for route in ["apple:ios/biometrics/cancel", "@faberlang/apple:ios/biometrics/cancel"] {
                try expect(!(try FaberSermo.open(route, opener: "def-1").readBool()), "default non-iOS cancel must return false")
            }
            try expect(cap.count == 0, "unsupported authenticate must emit zero callbacks")
            #endif
        }

        record("apple:ios/biometrics/authenticate :: matrix-malformed-openers") {
            context.host.install()
            for route in ["apple:ios/biometrics/authenticate", "@faberlang/apple:ios/biometrics/authenticate"] {
                try expectFault(kind: "wrong_type") {
                    _ = try FaberSermo.open(route, opener: 42).readText()
                }
                for badArgs in [[], ["id"], ["id", "reason"], ["id", "reason", "cb", "extra"]] {
                    try expectFault(kind: "invalid_argument") {
                        _ = try FaberSermo.open(route, opener: badArgs).readText()
                    }
                }
            }
            for route in ["apple:ios/biometrics/cancel", "@faberlang/apple:ios/biometrics/cancel"] {
                try expectFault(kind: "wrong_type") {
                    _ = try FaberSermo.open(route, opener: 42).readBool()
                }
            }
        }

        record("apple:ios/biometrics/authenticate :: matrix-generated-dynamic-cancel-late-and-retry") {
            let ctx1 = ProbeAuthContext()
            let ctx2 = ProbeAuthContext(autoReply: (true, nil))
            let ctx3 = ProbeAuthContext(autoReply: (false, FaberAppleBiometricsAuthError(outcome: .fallbackRequested, code: -3, message: "fallback")))
            let queue = AuthContextQueue([ctx1, ctx2, ctx3])
            let injectedHost = FaberAppleHost(
                defaultsSuiteName: context.suiteName,
                biometricsContextFactory: { queue.next() }
            )
            let cap = AuthCallbackCapture()
            let cbRoute = "@test/probe:bio_matrix_cb"

            faberInstallRoutes()
            installFaberHost(injectedHost)
            FaberSermo.registerRoute(cbRoute) { opener in
                cap.append((opener as? String) ?? "")
                return nil
            }

            // Generated wrapper: accept, reject duplicate, cancel, suppress late success.
            try expectEqual(probe_ios_biometrics_authenticate(id: "m-1", reason: "Unlock", callback_route: cbRoute), "accepted")
            try expectEqual(probe_ios_biometrics_authenticate(id: "m-1", reason: "Dup", callback_route: cbRoute), "rejected\nduplicate_request")
            try expect(probe_ios_biometrics_cancel(id: "m-1"), "cancel of active request must return true")
            ctx1.triggerReply(success: true, error: nil)

            // Fresh retry with same ID through short dynamic dispatch succeeds.
            injectedHost.install()
            FaberSermo.registerRoute(cbRoute) { opener in
                cap.append((opener as? String) ?? "")
                return nil
            }
            try expectEqual(
                try FaberSermo.open("apple:ios/biometrics/authenticate", opener: ["m-1", "Retry unlock", cbRoute]).readText(),
                "accepted"
            )

            // Canonical dynamic dispatch: fallback_requested is never authenticated.
            try expectEqual(
                try FaberSermo.open("@faberlang/apple:ios/biometrics/authenticate", opener: ["m-2", "Fallback test", cbRoute]).readText(),
                "accepted"
            )

            try pumpAuthMain(until: { cap.count >= 3 })
            try expect(cap.all.allSatisfy(\.onMain), "biometric callbacks must run on main thread")
            try expect(cap.count == 3, "expected exactly 3 terminal biometric callbacks, got \(cap.count)")
            try expect(ctx1.invalidateCalls == 1 && ctx2.invalidateCalls == 1 && ctx3.invalidateCalls == 1, "each context must be invalidated once")

            guard let ev1 = FaberAppleBiometricsAuthEvent.parse(cap.all[0].payload),
                  let ev2 = FaberAppleBiometricsAuthEvent.parse(cap.all[1].payload),
                  let ev3 = FaberAppleBiometricsAuthEvent.parse(cap.all[2].payload)
            else {
                throw ProbeError(message: "failed to parse biometric auth callback payload(s)")
            }
            try expectEqual(ev1.outcome.rawValue, FaberAppleBiometricsAuthOutcome.appCancelled.rawValue)
            try expect(!ev1.authenticated, "cancelled event must not authenticate")
            try expectEqual(ev2.outcome.rawValue, FaberAppleBiometricsAuthOutcome.authenticated.rawValue)
            try expect(ev2.authenticated, "retry success must authenticate")
            try expectEqual(ev3.outcome.rawValue, FaberAppleBiometricsAuthOutcome.fallbackRequested.rawValue)
            try expect(!ev3.authenticated, "fallback_requested must never authenticate")
        }
    }

    private static func verifyIOSWebAuthMatrix(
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

        let callbackRoute = "@faberlang/apple-host-probe:web_auth_callback"
        let secret = "probe-secret-token-xyz"
        let validURL = "https://idp.example.com/authorize?client_id=probe"
        let startCases: [(label: String, args: [String], expected: String)] = [
            ("empty-id", ["  ", "scene-1", validURL, "faber-auth", "false", callbackRoute], "rejected\ninvalid_id"),
            ("empty-scene-id", ["req-1", "   ", validURL, "faber-auth", "false", callbackRoute], "rejected\ninvalid_scene_id"),
            ("empty-callback", ["req-2", "scene-1", validURL, "faber-auth", "false", "  "], "rejected\ninvalid_callback_route"),
            ("http-url", ["req-3", "scene-1", "http://idp.example.com/auth?secret=\(secret)", "faber-auth", "false", callbackRoute], "rejected\ninvalid_url"),
            ("file-url", ["req-4", "scene-1", "file:///etc/passwd", "faber-auth", "false", callbackRoute], "rejected\ninvalid_url"),
            ("bad-url", ["req-5", "scene-1", "not a url \(secret)", "faber-auth", "false", callbackRoute], "rejected\ninvalid_url"),
            ("hostless-url", ["req-6", "scene-1", "https://?secret=\(secret)", "faber-auth", "false", callbackRoute], "rejected\ninvalid_url"),
            ("empty-dest", ["req-7", "scene-1", validURL, "  ", "false", callbackRoute], "rejected\ninvalid_callback_destination"),
            ("http-dest", ["req-8", "scene-1", validURL, "http://cb.example.com/done", "false", callbackRoute], "rejected\ninvalid_callback_destination"),
            ("query-dest", ["req-9", "scene-1", validURL, "https://cb.example.com/done?token=\(secret)", "false", callbackRoute], "rejected\ninvalid_callback_destination"),
            ("bare-https-dest", ["req-10", "scene-1", validURL, "https", "false", callbackRoute], "rejected\ninvalid_callback_destination"),
            ("unsupported-custom-scheme", ["req-11", "scene-1", validURL, "faber-auth", "false", callbackRoute], "rejected\nunsupported"),
            ("unsupported-custom-url", ["req-12", "scene-1", validURL, "faber-auth://callback", "true", callbackRoute], "rejected\nunsupported"),
            ("unsupported-https-dest", ["req-13", "scene-1", validURL, "https://cb.example.com/done", "false", callbackRoute], "rejected\nunsupported"),
        ]

        record("apple:ios/web_auth :: matrix-validation-and-unsupported") {
            let counter = CallbackCounter()
            for entry in startCases {
                FaberSermo.reset()
                faberInstallRoutes()
                installFaberHost(context.host)
                FaberSermo.registerRoute(callbackRoute) { _ in
                    counter.increment()
                    return nil
                }
                let genVal = probe_web_auth_start(
                    id: entry.args[0],
                    scene_id: entry.args[1],
                    url: entry.args[2],
                    callback_destination: entry.args[3],
                    prefers_ephemeral: entry.args[4] == "true",
                    callback_route: entry.args[5]
                )
                try expectEqual(genVal, entry.expected)
                try expect(!genVal.contains(secret), "\(entry.label): secret leaked in wire value")
                guard let parsed = FaberAppleWebAuthResult.parse(genVal) else {
                    throw ProbeError(message: "\(entry.label): failed to parse generated result \(String(reflecting: genVal))")
                }
                try expectEqual(parsed.wireValue, entry.expected)

                guard let answerVal = try FaberSermo.answer(
                    "@faberlang/apple-host-probe:web_auth_start",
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
                for route in ["apple:ios/web_auth/start", "@faberlang/apple:ios/web_auth/start"] {
                    let dynVal = try FaberSermo.open(route, opener: entry.args).readText()
                    try expectEqual(dynVal, entry.expected)
                    try expect(!dynVal.contains(secret), "\(entry.label): secret leaked via \(route)")
                }
            }

            // Invalid ephemeral flag via dynamic dispatch (wrapper converts bool to "true"/"false").
            FaberSermo.reset()
            context.host.install()
            let badEphemeralArgs = ["req-eph", "scene-1", validURL, "faber-auth", "maybe", callbackRoute]
            for route in ["apple:ios/web_auth/start", "@faberlang/apple:ios/web_auth/start"] {
                let dynVal = try FaberSermo.open(route, opener: badEphemeralArgs).readText()
                try expectEqual(dynVal, "rejected\ninvalid_ephemeral_flag")
            }

            // Cancel validation and unsupported path on macOS.
            FaberSermo.reset()
            faberInstallRoutes()
            installFaberHost(context.host)
            try expectEqual(probe_web_auth_cancel(id: "   "), "invalid_id")
            try expectEqual(probe_web_auth_cancel(id: "req-1"), "unsupported")
            FaberSermo.reset()
            context.host.install()
            for route in ["apple:ios/web_auth/cancel", "@faberlang/apple:ios/web_auth/cancel"] {
                try expectEqual(try FaberSermo.open(route, opener: "  ").readText(), "invalid_id")
                try expectEqual(try FaberSermo.open(route, opener: "req-1").readText(), "unsupported")
            }

            try expect(counter.count == 0, "rejected web_auth calls must never invoke callbackRoute (got \(counter.count))")
        }

        record("apple:ios/web_auth :: matrix-malformed-input") {
            let validArgs = ["req-1", "scene-1", validURL, "faber-auth", "false", callbackRoute]
            for badArgs in [Array(validArgs.prefix(5)), validArgs + ["extra"]] {
                FaberSermo.reset()
                installFaberHost(context.host)
                try expectFault(kind: "invalid_argument") {
                    _ = try FaberSermo.open("@faberlang/apple:ios/web_auth/start", opener: badArgs).readText()
                }
                FaberSermo.reset()
                context.host.install()
                for route in ["apple:ios/web_auth/start", "@faberlang/apple:ios/web_auth/start"] {
                    try expectFault(kind: "invalid_argument") {
                        _ = try FaberSermo.open(route, opener: badArgs).readText()
                    }
                }
            }

            FaberSermo.reset()
            context.host.install()
            for route in ["apple:ios/web_auth/start", "@faberlang/apple:ios/web_auth/start", "apple:ios/web_auth/cancel", "@faberlang/apple:ios/web_auth/cancel"] {
                try expectFault(kind: "wrong_type") {
                    _ = try FaberSermo.open(route, opener: 42).readText()
                }
            }
        }
    }

    private static func verifyJSONBatchMatrix(
        context: RouteProbeContext,
        record: (String, () throws -> Void) -> Void
    ) {
        record("apple:json/batch :: matrix-generated-and-dynamic-bytes") {
            let nfcWord = "caf\u{00E9}"
            let nfdWord = "cafe\u{0301}"
            let nfcDoc = "{\"label\":\"\(nfcWord)\",\"ok\":true,\"nullv\":null,\"items\":[{\"id\":\"a\"},{\"id\":\"b\"}],\"obj\":{\"z\":1,\"a\":2}}"
            let nfdDoc = "{\"label\":\"\(nfdWord)\",\"ok\":true,\"nullv\":null,\"items\":[{\"id\":\"a\"},{\"id\":\"b\"}],\"obj\":{\"z\":1,\"a\":2}}"
            let opsAndPaths = [
                "get", "label",
                "has", "ok",
                "has", "nullv",
                "raw", "nullv",
                "get", "missing",
                "len", "items",
                "get", "items.1.id",
                "get", "items.9.id",
                "raw", "obj",
                "get", "label", // duplicate
            ]

            for (label, doc) in [("nfc", nfcDoc), ("nfd", nfdDoc), ("nfc-again", nfcDoc), ("invalid", "{bad")] {
                let expected: [String]
                if label == "invalid" {
                    expected = ["", "false", "false", "", "", "0", "", "", "", ""]
                } else {
                    let word = label == "nfd" ? nfdWord : nfcWord
                    expected = [word, "true", "false", "null", "", "2", "b", "", #"{"a":2,"z":1}"#, word]
                }
                let wantBytes = expected.map { Data($0.utf8) }
                let fullOpener = [doc] + opsAndPaths

                FaberSermo.reset()
                faberInstallRoutes()
                installFaberHost(context.host)
                let genOut = probe_json_batch(json_str: doc, ops_and_paths: opsAndPaths)
                try expect(
                    genOut.map { Data($0.utf8) } == wantBytes,
                    "\(label): generated wrapper UTF-8 bytes mismatch"
                )
                guard let answerOut = try FaberSermo.answer(
                    "@faberlang/apple-host-probe:json_batch",
                    opener: fullOpener
                ) as? [String] else {
                    throw ProbeError(message: "\(label): answer route did not return [String]")
                }
                try expect(
                    answerOut.map { Data($0.utf8) } == wantBytes,
                    "\(label): generated answer route UTF-8 bytes mismatch"
                )

                FaberSermo.reset()
                context.host.install()
                for route in ["apple:json/batch", "@faberlang/apple:json/batch"] {
                    let dynOut = try FaberSermo.open(route, opener: fullOpener).readValue([String].self)
                    try expect(
                        dynOut.map { Data($0.utf8) } == wantBytes,
                        "\(label): \(route) UTF-8 bytes mismatch"
                    )
                }
            }

            // Empty query list returns [] on both generated and dynamic paths.
            FaberSermo.reset()
            faberInstallRoutes()
            installFaberHost(context.host)
            try expect(probe_json_batch(json_str: nfcDoc, ops_and_paths: []).isEmpty, "empty generated batch must return []")
            FaberSermo.reset()
            context.host.install()
            for route in ["apple:json/batch", "@faberlang/apple:json/batch"] {
                let emptyOut = try FaberSermo.open(route, opener: [nfcDoc]).readValue([String].self)
                try expect(emptyOut.isEmpty, "empty \(route) batch must return []")
            }
        }

        record("apple:json/batch :: matrix-malformed-openers") {
            let doc = #"{"ok":true}"#
            let badOpeners: [[String]] = [
                [],
                [doc, "has"],
                [doc, "get", "ok", "len"],
                [doc, "bogus", "ok"],
                [doc, "HAS", "ok"],
                [doc, "", "ok"],
            ]

            // Generated FaberHost binding rejects malformed openers and wrapper falls back to [].
            faberInstallRoutes()
            installFaberHost(context.host)
            for bad in badOpeners {
                try expectFault(kind: "invalid_argument") {
                    _ = try FaberSermo.open("@faberlang/apple:json/batch", opener: bad).readValue([String].self)
                }
            }
            try expect(probe_json_batch(json_str: doc, ops_and_paths: ["has"]).isEmpty, "odd-length wrapper must fall back to []")
            try expect(probe_json_batch(json_str: doc, ops_and_paths: ["bogus", "ok"]).isEmpty, "unknown-op wrapper must fall back to []")
            try expectFault(kind: "wrong_type") {
                _ = try FaberSermo.open("@faberlang/apple:json/batch", opener: nil).readValue([String].self)
            }

            // Both dynamic aliases reject malformed openers and wrong types identically.
            FaberSermo.reset()
            context.host.install()
            for route in ["apple:json/batch", "@faberlang/apple:json/batch"] {
                for bad in badOpeners {
                    try expectFault(kind: "invalid_argument") {
                        _ = try FaberSermo.open(route, opener: bad).readValue([String].self)
                    }
                }
                for wrong in [nil as Any?, 42 as Any?, doc as Any?] {
                    try expectFault(kind: "wrong_type") {
                        _ = try FaberSermo.open(route, opener: wrong).readValue([String].self)
                    }
                }
            }
        }
    }
}

private func encodeByteFramed(_ values: [String]) -> String {
    var out = "\(values.count):"
    for value in values {
        out.append("\(value.utf8.count):")
        out.append(value)
    }
    return out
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
