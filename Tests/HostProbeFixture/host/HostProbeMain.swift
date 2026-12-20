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
    /// Invoke the generated Faber wrapper function.
    let invokeWrapper: () throws -> String
    /// Invoke the generated Faber-served `answer` route via `FaberSermo.answer`.
    let invokeAnswerRoute: () throws -> String
    /// Read the typed result from a `FaberSermo` conversation opened on the route.
    let readResult: (FaberSermo) throws -> String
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
            defer { FaberSermo.reset() }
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
                let actual = try execution.readResult(
                    FaberSermo.open(probeCase.shortRoute, opener: execution.validOpener)
                )
                try expectEqual(actual, execution.expected)
            }

            // 5. Isolated dynamic `FaberAppleHost.dispatch` via canonical `@faberlang/apple:` route name.
            record("\(probeCase.name) :: dynamic-canonical") {
                host.install()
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
        ]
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
