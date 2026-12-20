import Foundation
import XCTest
@testable import FaberApple
import FaberRuntime
#if canImport(Security)
import Security
#endif

private final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        storage += 1
        return storage
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private final class ResultRecorder<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []

    func append(_ item: T) {
        lock.lock()
        items.append(item)
        lock.unlock()
    }

    var values: [T] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

private final class ConcurrencyTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var active = 0
    private var peak = 0

    func enter() {
        lock.lock()
        active += 1
        if active > peak {
            peak = active
        }
        lock.unlock()
    }

    func exit() {
        lock.lock()
        active -= 1
        lock.unlock()
    }

    var maxConcurrent: Int {
        lock.lock()
        defer { lock.unlock() }
        return peak
    }
}

final class FaberAppleKeychainTests: XCTestCase {
    #if canImport(Security)
    private static let statusSuccess: Int32 = errSecSuccess
    private static let statusNotFound: Int32 = errSecItemNotFound
    private static let statusParam: Int32 = errSecParam
    private static let statusBadReq: Int32 = errSecBadReq
    private static let statusNotAvailable: Int32 = errSecNotAvailable
    private static let statusNoSuchKeychain: Int32 = errSecNoSuchKeychain
    private static let statusInvalidKeychain: Int32 = errSecInvalidKeychain
    private static let statusUnimplemented: Int32 = errSecUnimplemented
    private static let statusInteractionNotAllowed: Int32 = errSecInteractionNotAllowed
    private static let statusInteractionRequired: Int32 = errSecInteractionRequired
    private static let statusAuthFailed: Int32 = errSecAuthFailed
    private static let statusMissingEntitlement: Int32 = errSecMissingEntitlement
    private static let statusUserCanceled: Int32 = errSecUserCanceled
    private static let statusDecode: Int32 = errSecDecode
    private static let statusIO: Int32 = errSecIO
    #else
    private static let statusSuccess: Int32 = 0
    private static let statusNotFound: Int32 = -25300
    private static let statusParam: Int32 = -50
    private static let statusBadReq: Int32 = -909
    private static let statusNotAvailable: Int32 = -25291
    private static let statusNoSuchKeychain: Int32 = -25294
    private static let statusInvalidKeychain: Int32 = -25295
    private static let statusUnimplemented: Int32 = -4
    private static let statusInteractionNotAllowed: Int32 = -25308
    private static let statusInteractionRequired: Int32 = -25315
    private static let statusAuthFailed: Int32 = -25293
    private static let statusMissingEntitlement: Int32 = -34018
    private static let statusUserCanceled: Int32 = -128
    private static let statusDecode: Int32 = -26275
    private static let statusIO: Int32 = -36
    #endif

    func testOnlyItemNotFoundMeansMissingAndStatusesClassifyDistinctly() async {
        let errorCases: [(String, Int32, FaberAppleKeychainErrorKind)] = [
            ("param", Self.statusParam, .invalidQuery),
            ("badReq", Self.statusBadReq, .invalidQuery),
            ("notAvailable", Self.statusNotAvailable, .unavailable),
            ("noSuchKeychain", Self.statusNoSuchKeychain, .unavailable),
            ("invalidKeychain", Self.statusInvalidKeychain, .unavailable),
            ("unimplemented", Self.statusUnimplemented, .unavailable),
            ("interactionNotAllowed", Self.statusInteractionNotAllowed, .locked),
            ("interactionRequired", Self.statusInteractionRequired, .locked),
            ("authFailed", Self.statusAuthFailed, .denied),
            ("missingEntitlement", Self.statusMissingEntitlement, .denied),
            ("userCanceled", Self.statusUserCanceled, .denied),
            ("decode", Self.statusDecode, .invalidData),
            ("io", Self.statusIO, .status),
            ("unknown", -99999, .status),
        ]

        // Only errSecItemNotFound maps to .missing.
        let readMissing = await FaberAppleKeychain.getChecked(
            service: "org.faberlang.synthetic",
            account: "missing-item"
        ) { _, expectsData in
            XCTAssertTrue(expectsData)
            return FaberAppleKeychainQueryResponse(status: Self.statusNotFound, payload: .none)
        }
        XCTAssertEqual(readMissing, .missing)

        let existsMissing = await FaberAppleKeychain.existsChecked(
            service: "org.faberlang.synthetic",
            account: "missing-item"
        ) { _, expectsData in
            XCTAssertFalse(expectsData)
            return FaberAppleKeychainQueryResponse(status: Self.statusNotFound, payload: .none)
        }
        XCTAssertEqual(existsMissing, .missing)

        // Every other non-success status is an explicit error (never .missing).
        for (label, status, expectedKind) in errorCases {
            let readResult = await FaberAppleKeychain.getChecked(
                service: "org.faberlang.synthetic",
                account: "acct-\(label)"
            ) { _, _ in
                FaberAppleKeychainQueryResponse(status: status, payload: .none)
            }
            guard case .error(let readErr) = readResult else {
                XCTFail("getChecked(\(label)): expected .error, got \(readResult)")
                continue
            }
            #if canImport(Security)
            XCTAssertEqual(readErr.kind, expectedKind, "getChecked(\(label)) kind mismatch")
            #else
            XCTAssertEqual(readErr.kind, .status, "getChecked(\(label)) kind mismatch")
            #endif
            XCTAssertEqual(readErr.status, status, "getChecked(\(label)) status mismatch")
            XCTAssertFalse(readErr.message.isEmpty, "getChecked(\(label)) empty message")

            let existsResult = await FaberAppleKeychain.existsChecked(
                service: "org.faberlang.synthetic",
                account: "acct-\(label)"
            ) { _, _ in
                FaberAppleKeychainQueryResponse(status: status, payload: .none)
            }
            guard case .error(let existsErr) = existsResult else {
                XCTFail("existsChecked(\(label)): expected .error, got \(existsResult)")
                continue
            }
            #if canImport(Security)
            XCTAssertEqual(existsErr.kind, expectedKind, "existsChecked(\(label)) kind mismatch")
            #else
            XCTAssertEqual(existsErr.kind, .status, "existsChecked(\(label)) kind mismatch")
            #endif
            XCTAssertEqual(existsErr.status, status, "existsChecked(\(label)) status mismatch")
            XCTAssertFalse(existsErr.message.isEmpty, "existsChecked(\(label)) empty message")
        }
    }

    func testEmptySecretStrictUTF8AndInvalidPayloads() async {
        let sentinelSecret = "synthetic-secret-\(UUID().uuidString)"

        // Successful empty secret returns .ok(""), distinct from .missing and .invalidData.
        let emptyResult = await FaberAppleKeychain.getChecked(
            service: "org.faberlang.synthetic",
            account: "empty"
        ) { _, _ in
            FaberAppleKeychainQueryResponse(status: Self.statusSuccess, payload: .data(Data()))
        }
        XCTAssertEqual(emptyResult, .ok(""))

        // Valid UTF-8 synthetic secret (including Unicode and newlines) round-trips losslessly.
        let richSecret = "line1\nline2\t\(sentinelSecret) — café 🚀"
        let richResult = await FaberAppleKeychain.getChecked(
            service: "org.faberlang.synthetic",
            account: "rich"
        ) { _, _ in
            FaberAppleKeychainQueryResponse(status: Self.statusSuccess, payload: .data(Data(richSecret.utf8)))
        }
        XCTAssertEqual(richResult, .ok(richSecret))

        // Invalid UTF-8 sequences fail strictly as .invalidData (never lossy replacement or empty string).
        let invalidUTF8Samples: [(String, Data)] = [
            ("bom-like-invalid", Data([0xff, 0xfe, 0xfd])),
            ("lone-continuation", Data([0x80])),
            ("truncated-multibyte", Data([0xc3])),
            ("secret-prefix-plus-invalid", Data(sentinelSecret.utf8) + Data([0xff])),
        ]
        for (label, bytes) in invalidUTF8Samples {
            let result = await FaberAppleKeychain.getChecked(
                service: "org.faberlang.synthetic",
                account: label
            ) { _, _ in
                FaberAppleKeychainQueryResponse(status: Self.statusSuccess, payload: .data(bytes))
            }
            guard case .error(let err) = result else {
                XCTFail("\(label): expected .error(.invalidData), got \(result)")
                continue
            }
            XCTAssertEqual(err.kind, .invalidData, "\(label)")
            XCTAssertEqual(err.status, Self.statusSuccess, "\(label)")
            XCTAssertFalse(err.message.contains(sentinelSecret), "\(label): error leaked secret content")
        }

        // Success with missing or non-Data payload is .invalidData (never .missing or .ok).
        for (label, payload) in [
            ("none", FaberAppleKeychainQueryPayload.none),
            ("nonData", FaberAppleKeychainQueryPayload.nonData),
        ] {
            let result = await FaberAppleKeychain.getChecked(
                service: "org.faberlang.synthetic",
                account: label
            ) { _, _ in
                FaberAppleKeychainQueryResponse(status: Self.statusSuccess, payload: payload)
            }
            guard case .error(let err) = result else {
                XCTFail("\(label): expected .error(.invalidData), got \(result)")
                continue
            }
            XCTAssertEqual(err.kind, .invalidData, "\(label)")
            XCTAssertEqual(err.status, Self.statusSuccess, "\(label)")
        }
    }

    func testInvalidQuerySkipsExecutorAndReturnsInvalidQuery() async {
        for (service, account) in [("", "acct"), ("   ", "acct"), ("svc", ""), ("svc", "\n\t")] {
            let calls = AtomicCounter()
            let readResult = await FaberAppleKeychain.getChecked(
                service: service,
                account: account
            ) { _, _ in
                _ = calls.increment()
                return FaberAppleKeychainQueryResponse(status: Self.statusNotFound, payload: .none)
            }
            XCTAssertEqual(calls.value, 0)
            guard case .error(let readErr) = readResult else {
                XCTFail("expected .error(.invalidQuery) for getChecked")
                continue
            }
            XCTAssertEqual(readErr.kind, .invalidQuery)
            XCTAssertNil(readErr.status)

            let existsResult = await FaberAppleKeychain.existsChecked(
                service: service,
                account: account
            ) { _, _ in
                _ = calls.increment()
                return FaberAppleKeychainQueryResponse(status: Self.statusNotFound, payload: .none)
            }
            XCTAssertEqual(calls.value, 0)
            guard case .error(let existsErr) = existsResult else {
                XCTFail("expected .error(.invalidQuery) for existsChecked")
                continue
            }
            XCTAssertEqual(existsErr.kind, .invalidQuery)
            XCTAssertNil(existsErr.status)
        }
    }

    func testQueryDictionariesAndExistenceNeverFetchesPayload() async {
        let sawReadQuery = AtomicCounter()
        let readResult = await FaberAppleKeychain.getChecked(
            service: "  org.faberlang.synthetic  ",
            account: "  read-acct  "
        ) { query, expectsData in
            _ = sawReadQuery.increment()
            XCTAssertTrue(expectsData)
            XCTAssertFalse(Thread.isMainThread)
            #if canImport(Security)
            XCTAssertEqual(query[kSecClass as String] as? String, kSecClassGenericPassword as String)
            XCTAssertEqual(query[kSecAttrService as String] as? String, "org.faberlang.synthetic")
            XCTAssertEqual(query[kSecAttrAccount as String] as? String, "read-acct")
            XCTAssertEqual(query[kSecMatchLimit as String] as? String, kSecMatchLimitOne as String)
            XCTAssertEqual(query[kSecReturnData as String] as? Bool, true)
            #else
            XCTAssertEqual(query["svce"] as? String, "org.faberlang.synthetic")
            XCTAssertEqual(query["acct"] as? String, "read-acct")
            XCTAssertEqual(query["r_Data"] as? Bool, true)
            #endif
            return FaberAppleKeychainQueryResponse(status: Self.statusSuccess, payload: .data(Data("synthetic-ok".utf8)))
        }
        XCTAssertEqual(sawReadQuery.value, 1)
        XCTAssertEqual(readResult, .ok("synthetic-ok"))

        let sawExistsQuery = AtomicCounter()
        let existsResult = await FaberAppleKeychain.existsChecked(
            service: "  org.faberlang.synthetic  ",
            account: "  exists-acct  "
        ) { query, expectsData in
            _ = sawExistsQuery.increment()
            XCTAssertFalse(expectsData)
            XCTAssertFalse(Thread.isMainThread)
            #if canImport(Security)
            XCTAssertEqual(query[kSecClass as String] as? String, kSecClassGenericPassword as String)
            XCTAssertEqual(query[kSecAttrService as String] as? String, "org.faberlang.synthetic")
            XCTAssertEqual(query[kSecAttrAccount as String] as? String, "exists-acct")
            XCTAssertEqual(query[kSecMatchLimit as String] as? String, kSecMatchLimitOne as String)
            XCTAssertNil(query[kSecReturnData as String], "existsChecked must never request kSecReturnData")
            #else
            XCTAssertEqual(query["svce"] as? String, "org.faberlang.synthetic")
            XCTAssertEqual(query["acct"] as? String, "exists-acct")
            XCTAssertNil(query["r_Data"], "existsChecked must never request payload data")
            #endif
            // Even if a misbehaving executor returns invalid bytes, existsChecked ignores payload.
            return FaberAppleKeychainQueryResponse(status: Self.statusSuccess, payload: .data(Data([0xff, 0xfe])))
        }
        XCTAssertEqual(sawExistsQuery.value, 1)
        XCTAssertEqual(existsResult, .exists)
    }

    @MainActor
    func testDelayedFakeRunsOffMainActorAllowsProgressAndDeliversOnceForBothQueryKinds() {
        // 1. Value lookup (getChecked).
        let readEnteredWorker = expectation(description: "getChecked entered worker")
        let readCompleted = expectation(description: "getChecked completed once")
        let readGate = DispatchSemaphore(value: 0)
        let readExecCalls = AtomicCounter()
        let readCompletionCalls = AtomicCounter()
        let readResults = ResultRecorder<FaberAppleKeychainReadResult>()
        let readProgress = AtomicCounter()

        FaberAppleKeychain.getChecked(
            service: "org.faberlang.synthetic",
            account: "delayed-read",
            executor: { _, expectsData in
                XCTAssertTrue(expectsData)
                XCTAssertFalse(Thread.isMainThread)
                _ = readExecCalls.increment()
                readEnteredWorker.fulfill()
                readGate.wait()
                return FaberAppleKeychainQueryResponse(
                    status: Self.statusSuccess,
                    payload: .data(Data("delayed-value".utf8))
                )
            },
            completion: { result in
                XCTAssertFalse(Thread.isMainThread)
                let count = readCompletionCalls.increment()
                readResults.append(result)
                if count == 1 {
                    readCompleted.fulfill()
                }
            }
        )

        // Main actor continues executing while worker is blocked on readGate.
        let readMainTurn = expectation(description: "main actor turn progresses while getChecked worker blocks")
        DispatchQueue.main.async {
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(readCompletionCalls.value, 0, "getChecked must not finish before gate opens")
            _ = readProgress.increment()
            readMainTurn.fulfill()
        }
        wait(for: [readEnteredWorker, readMainTurn], timeout: 2.0)
        XCTAssertEqual(readCompletionCalls.value, 0, "getChecked must not finish before gate opens")
        XCTAssertEqual(readProgress.value, 1)
        readGate.signal()

        wait(for: [readCompleted], timeout: 2.0)
        XCTAssertEqual(readExecCalls.value, 1)
        XCTAssertEqual(readCompletionCalls.value, 1)
        XCTAssertEqual(readResults.values, [.ok("delayed-value")])

        // 2. Existence lookup (existsChecked).
        let existsEnteredWorker = expectation(description: "existsChecked entered worker")
        let existsCompleted = expectation(description: "existsChecked completed once")
        let existsGate = DispatchSemaphore(value: 0)
        let existsExecCalls = AtomicCounter()
        let existsCompletionCalls = AtomicCounter()
        let existsResults = ResultRecorder<FaberAppleKeychainExistsResult>()
        let existsProgress = AtomicCounter()

        FaberAppleKeychain.existsChecked(
            service: "org.faberlang.synthetic",
            account: "delayed-exists",
            executor: { query, expectsData in
                XCTAssertFalse(expectsData)
                XCTAssertFalse(Thread.isMainThread)
                #if canImport(Security)
                XCTAssertNil(query[kSecReturnData as String])
                #else
                XCTAssertNil(query["r_Data"])
                #endif
                _ = existsExecCalls.increment()
                existsEnteredWorker.fulfill()
                existsGate.wait()
                return FaberAppleKeychainQueryResponse(status: Self.statusSuccess, payload: .none)
            },
            completion: { result in
                XCTAssertFalse(Thread.isMainThread)
                let count = existsCompletionCalls.increment()
                existsResults.append(result)
                if count == 1 {
                    existsCompleted.fulfill()
                }
            }
        )

        // Main actor continues executing while worker is blocked on existsGate.
        let existsMainTurn = expectation(description: "main actor turn progresses while existsChecked worker blocks")
        DispatchQueue.main.async {
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(existsCompletionCalls.value, 0, "existsChecked must not finish before gate opens")
            _ = existsProgress.increment()
            existsMainTurn.fulfill()
        }
        wait(for: [existsEnteredWorker, existsMainTurn], timeout: 2.0)
        XCTAssertEqual(existsCompletionCalls.value, 0, "existsChecked must not finish before gate opens")
        XCTAssertEqual(existsProgress.value, 1)
        existsGate.signal()

        wait(for: [existsCompleted], timeout: 2.0)
        XCTAssertEqual(existsExecCalls.value, 1)
        XCTAssertEqual(existsCompletionCalls.value, 1)
        XCTAssertEqual(existsResults.values, [.exists])
    }

    func testConcurrentLookupsExecuteSafelyWithNoCrossTalk() async {
        let tracker = ConcurrencyTracker()
        let count = 16
        let overlapGroup = DispatchGroup()
        overlapGroup.enter()
        overlapGroup.enter()
        let enteredCount = AtomicCounter()

        let results = await withTaskGroup(of: (Int, FaberAppleKeychainReadResult, FaberAppleKeychainExistsResult).self) { group in
            for i in 0 ..< count {
                group.addTask {
                    let account = "acct-\(i)"
                    let read = await FaberAppleKeychain.getChecked(
                        service: "org.faberlang.synthetic",
                        account: account
                    ) { query, expectsData in
                        XCTAssertTrue(expectsData)
                        XCTAssertFalse(Thread.isMainThread)
                        tracker.enter()
                        defer { tracker.exit() }
                        let seen = enteredCount.increment()
                        if seen <= 2 {
                            overlapGroup.leave()
                        }
                        if i < 2 {
                            _ = overlapGroup.wait(timeout: .now() + .seconds(1))
                        } else {
                            Thread.sleep(forTimeInterval: 0.01)
                        }
                        #if canImport(Security)
                        let key = query[kSecAttrAccount as String] as? String ?? ""
                        #else
                        let key = query["acct"] as? String ?? ""
                        #endif
                        if i % 3 == 0 {
                            return FaberAppleKeychainQueryResponse(status: Self.statusNotFound, payload: .none)
                        }
                        if i % 3 == 1 {
                            return FaberAppleKeychainQueryResponse(status: Self.statusSuccess, payload: .data(Data("val-\(key)".utf8)))
                        }
                        return FaberAppleKeychainQueryResponse(status: Self.statusInteractionNotAllowed, payload: .none)
                    }

                    let exists = await FaberAppleKeychain.existsChecked(
                        service: "org.faberlang.synthetic",
                        account: account
                    ) { query, expectsData in
                        XCTAssertFalse(expectsData)
                        XCTAssertFalse(Thread.isMainThread)
                        #if canImport(Security)
                        XCTAssertNil(query[kSecReturnData as String])
                        #else
                        XCTAssertNil(query["r_Data"])
                        #endif
                        if i % 3 == 0 {
                            return FaberAppleKeychainQueryResponse(status: Self.statusNotFound, payload: .none)
                        }
                        if i % 3 == 1 {
                            return FaberAppleKeychainQueryResponse(status: Self.statusSuccess, payload: .none)
                        }
                        return FaberAppleKeychainQueryResponse(status: Self.statusInteractionNotAllowed, payload: .none)
                    }

                    return (i, read, exists)
                }
            }

            var collected: [(Int, FaberAppleKeychainReadResult, FaberAppleKeychainExistsResult)] = []
            for await item in group {
                collected.append(item)
            }
            return collected.sorted(by: { $0.0 < $1.0 })
        }

        XCTAssertEqual(results.count, count)
        XCTAssertGreaterThanOrEqual(tracker.maxConcurrent, 2, "worker queue should allow overlapping lookups")

        for (i, read, exists) in results {
            let expectedAccount = "acct-\(i)"
            if i % 3 == 0 {
                XCTAssertEqual(read, .missing)
                XCTAssertEqual(exists, .missing)
            } else if i % 3 == 1 {
                XCTAssertEqual(read, .ok("val-\(expectedAccount)"))
                XCTAssertEqual(exists, .exists)
            } else {
                guard case .error(let readErr) = read, case .error(let existsErr) = exists else {
                    XCTFail("index \(i): expected .error for both, got \(read) / \(exists)")
                    continue
                }
                #if canImport(Security)
                XCTAssertEqual(readErr.kind, .locked)
                XCTAssertEqual(existsErr.kind, .locked)
                #else
                XCTAssertEqual(readErr.kind, .status)
                XCTAssertEqual(existsErr.kind, .status)
                #endif
            }
        }
    }

    func testLiveCheckedKeychainRoundTripIfAvailable() async throws {
        let service = "org.faberlang.apple.tests.checked.\(UUID().uuidString)"
        let account = "disposable-token"
        defer { _ = FaberAppleKeychain.delete(service: service, account: account) }

        let initialExists = await FaberAppleKeychain.existsChecked(service: service, account: account)
        let initialRead = await FaberAppleKeychain.getChecked(service: service, account: account)
        if case .error = initialExists {
            throw XCTSkip("Keychain unavailable in this unsigned/headless test environment")
        }
        XCTAssertEqual(initialExists, .missing)
        XCTAssertEqual(initialRead, .missing)

        guard FaberAppleKeychain.set(service: service, account: account, secret: "") else {
            throw XCTSkip("Keychain write unavailable in this unsigned/headless test environment")
        }
        let emptyExists = await FaberAppleKeychain.existsChecked(service: service, account: account)
        let emptyRead = await FaberAppleKeychain.getChecked(service: service, account: account)
        XCTAssertEqual(emptyExists, .exists)
        XCTAssertEqual(emptyRead, .ok(""))

        let synthetic = "synthetic-checked-secret"
        XCTAssertTrue(FaberAppleKeychain.set(service: service, account: account, secret: synthetic))
        let storedExists = await FaberAppleKeychain.existsChecked(service: service, account: account)
        let storedRead = await FaberAppleKeychain.getChecked(service: service, account: account)
        XCTAssertEqual(storedExists, .exists)
        XCTAssertEqual(storedRead, .ok(synthetic))

        XCTAssertTrue(FaberAppleKeychain.delete(service: service, account: account))
        let deletedExists = await FaberAppleKeychain.existsChecked(service: service, account: account)
        let deletedRead = await FaberAppleKeychain.getChecked(service: service, account: account)
        XCTAssertEqual(deletedExists, .missing)
        XCTAssertEqual(deletedRead, .missing)
    }

    func testLookupResponseEncodingIsLosslessAndNeverLeaksSecrets() {
        let sentinel = "synthetic-secret-\(UUID().uuidString)"
        let samples: [String] = [
            "",
            "missing",
            "error",
            "error\nreason",
            "line1\nline2\r\n\ttab",
            "\"quoted\" \\ backslash \0 nul",
            "«§» Café 日本語 🚀 \(sentinel)",
        ]

        for (index, secret) in samples.enumerated() {
            let id = "req-\(index)"
            let response = FaberAppleKeychainLookupResponse.read(id: id, result: .ok(secret))
            let json = FaberAppleKeychain.encodeLookupResponse(response)
            XCTAssertTrue(FaberAppleJSON.has(json: json, path: "value"), "value key must exist for sample \(index)")
            XCTAssertEqual(FaberAppleJSON.get(json: json, path: "id"), id)
            XCTAssertEqual(FaberAppleJSON.get(json: json, path: "operation"), "get")
            XCTAssertEqual(FaberAppleJSON.get(json: json, path: "status"), "ok")
            XCTAssertEqual(FaberAppleJSON.get(json: json, path: "value"), secret)
            XCTAssertEqual(FaberAppleKeychain.decodeLookupResponse(json), response)
        }

        // Missing value omits `value` completely (distinct from empty `""`).
        let missingRead = FaberAppleKeychainLookupResponse.read(id: "req-missing", result: .missing)
        let missingReadJSON = FaberAppleKeychain.encodeLookupResponse(missingRead)
        XCTAssertEqual(missingReadJSON, "{\"id\":\"req-missing\",\"operation\":\"get\",\"status\":\"missing\"}")
        XCTAssertFalse(FaberAppleJSON.has(json: missingReadJSON, path: "value"))
        XCTAssertEqual(FaberAppleKeychain.decodeLookupResponse(missingReadJSON), missingRead)

        // Existence envelopes keep ok/missing/error distinct and never carry `value`.
        let existsTrue = FaberAppleKeychainLookupResponse.exists(id: "ex-1", result: .exists)
        let existsTrueJSON = FaberAppleKeychain.encodeLookupResponse(existsTrue)
        XCTAssertEqual(existsTrueJSON, "{\"exists\":true,\"id\":\"ex-1\",\"operation\":\"exists\",\"status\":\"ok\"}")
        XCTAssertFalse(FaberAppleJSON.has(json: existsTrueJSON, path: "value"))
        XCTAssertEqual(FaberAppleKeychain.decodeLookupResponse(existsTrueJSON), existsTrue)

        let existsMissing = FaberAppleKeychainLookupResponse.exists(id: "ex-2", result: .missing)
        let existsMissingJSON = FaberAppleKeychain.encodeLookupResponse(existsMissing)
        XCTAssertEqual(existsMissingJSON, "{\"exists\":false,\"id\":\"ex-2\",\"operation\":\"exists\",\"status\":\"missing\"}")
        XCTAssertFalse(FaberAppleJSON.has(json: existsMissingJSON, path: "value"))
        XCTAssertEqual(FaberAppleKeychain.decodeLookupResponse(existsMissingJSON), existsMissing)

        // Error envelopes carry classification/status without secret, value, or exists.
        let lockedErr = FaberAppleKeychainLookupResponse.read(
            id: "err-1",
            result: .error(FaberAppleKeychainError(kind: .locked, status: Self.statusInteractionNotAllowed, message: "interaction not allowed"))
        )
        let lockedErrJSON = FaberAppleKeychain.encodeLookupResponse(lockedErr)
        XCTAssertEqual(FaberAppleJSON.get(json: lockedErrJSON, path: "status"), "error")
        XCTAssertEqual(FaberAppleJSON.get(json: lockedErrJSON, path: "error_kind"), "locked")
        XCTAssertEqual(FaberAppleJSON.get(json: lockedErrJSON, path: "os_status"), "\(Self.statusInteractionNotAllowed)")
        XCTAssertFalse(FaberAppleJSON.has(json: lockedErrJSON, path: "value"))
        XCTAssertFalse(FaberAppleJSON.has(json: lockedErrJSON, path: "exists"))
        XCTAssertFalse(lockedErrJSON.contains(sentinel))
        XCTAssertEqual(FaberAppleKeychain.decodeLookupResponse(lockedErrJSON), lockedErr)

        let noStatusErr = FaberAppleKeychainLookupResponse.exists(
            id: "err-2",
            result: .error(FaberAppleKeychainError(kind: .invalidQuery, status: nil, message: "service and account must be non-empty"))
        )
        let noStatusErrJSON = FaberAppleKeychain.encodeLookupResponse(noStatusErr)
        XCTAssertFalse(FaberAppleJSON.has(json: noStatusErrJSON, path: "os_status"))
        XCTAssertFalse(FaberAppleJSON.has(json: noStatusErrJSON, path: "value"))
        XCTAssertFalse(FaberAppleJSON.has(json: noStatusErrJSON, path: "exists"))
        XCTAssertEqual(FaberAppleKeychain.decodeLookupResponse(noStatusErrJSON), noStatusErr)
    }

    func testDispatcherDeterministicFakeDeliveryOverlapTeardownAndLateEvents() {
        final class FakeDeliveryQueue: @unchecked Sendable {
            private let lock = NSLock()
            private var queued: [(route: String, payload: String, shouldDeliver: @Sendable () -> Bool)] = []
            private var deliveredItems: [(route: String, payload: String)] = []
            private var enqueueEvents: [DispatchSemaphore] = []

            func expectEnqueue() -> DispatchSemaphore {
                let sem = DispatchSemaphore(value: 0)
                lock.lock()
                enqueueEvents.append(sem)
                lock.unlock()
                return sem
            }

            func enqueue(route: String, payload: String, shouldDeliver: @escaping @Sendable () -> Bool) {
                lock.lock()
                queued.append((route: route, payload: payload, shouldDeliver: shouldDeliver))
                let waiters = enqueueEvents
                enqueueEvents.removeAll()
                lock.unlock()
                for waiter in waiters {
                    waiter.signal()
                }
            }

            var pendingCount: Int {
                lock.lock()
                defer { lock.unlock() }
                return queued.count
            }

            var delivered: [(route: String, payload: String)] {
                lock.lock()
                defer { lock.unlock() }
                return deliveredItems
            }

            func drainAll(duplicateCheck: Bool = false) {
                while true {
                    lock.lock()
                    guard !queued.isEmpty else {
                        lock.unlock()
                        return
                    }
                    let item = queued.removeFirst()
                    lock.unlock()
                    if item.shouldDeliver() {
                        lock.lock()
                        deliveredItems.append((route: item.route, payload: item.payload))
                        lock.unlock()
                        if duplicateCheck {
                            // A second delivery attempt for the same request token must be denied.
                            XCTAssertFalse(item.shouldDeliver())
                        }
                    }
                }
            }
        }

        let queue = FakeDeliveryQueue()
        let dispatcher = FaberAppleKeychainDispatcher { route, payload, shouldDeliver in
            queue.enqueue(route: route, payload: payload, shouldDeliver: shouldDeliver)
        }

        // Blank id or callbackRoute fails synchronously without touching executor or queue.
        let skippedExecs = AtomicCounter()
        XCTAssertFalse(dispatcher.enqueueRead(id: "", service: "svc", account: "a", callbackRoute: "@test/cb") { _, _ in
            _ = skippedExecs.increment()
            return FaberAppleKeychainQueryResponse(status: Self.statusNotFound, payload: .none)
        })
        XCTAssertFalse(dispatcher.enqueueRead(id: "  \n", service: "svc", account: "a", callbackRoute: "@test/cb") { _, _ in
            _ = skippedExecs.increment()
            return FaberAppleKeychainQueryResponse(status: Self.statusNotFound, payload: .none)
        })
        XCTAssertFalse(dispatcher.enqueueExists(id: "r1", service: "svc", account: "a", callbackRoute: "   ") { _, _ in
            _ = skippedExecs.increment()
            return FaberAppleKeychainQueryResponse(status: Self.statusNotFound, payload: .none)
        })
        XCTAssertEqual(skippedExecs.value, 0)
        XCTAssertEqual(dispatcher.pendingCount, 0)
        XCTAssertEqual(queue.pendingCount, 0)

        // Overlapping requests (including duplicate correlation IDs) complete out-of-order and deliver strictly once each.
        let slowGate = DispatchSemaphore(value: 0)
        let fastDone = queue.expectEnqueue()
        XCTAssertTrue(dispatcher.enqueueRead(id: "same-id", service: "svc", account: "slow", callbackRoute: "@test/slow") { _, _ in
            slowGate.wait()
            return FaberAppleKeychainQueryResponse(status: Self.statusSuccess, payload: .data(Data("slow-val".utf8)))
        })
        XCTAssertTrue(dispatcher.enqueueRead(id: "same-id", service: "svc", account: "fast", callbackRoute: "@test/fast") { _, _ in
            FaberAppleKeychainQueryResponse(status: Self.statusSuccess, payload: .data(Data("".utf8)))
        })
        XCTAssertEqual(fastDone.wait(timeout: .now() + .seconds(2)), .success)
        let slowDone = queue.expectEnqueue()
        slowGate.signal()
        XCTAssertEqual(slowDone.wait(timeout: .now() + .seconds(2)), .success)

        // Drain with duplicate shouldDeliver verification.
        XCTAssertEqual(queue.pendingCount, 2)
        queue.drainAll(duplicateCheck: true)
        XCTAssertEqual(dispatcher.pendingCount, 0)
        XCTAssertEqual(queue.delivered.count, 2)
        let first = FaberAppleKeychain.decodeLookupResponse(queue.delivered[0].payload)
        let second = FaberAppleKeychain.decodeLookupResponse(queue.delivered[1].payload)
        XCTAssertEqual(queue.delivered[0].route, "@test/fast")
        XCTAssertEqual(first, .read(id: "same-id", result: .ok("")))
        XCTAssertEqual(queue.delivered[1].route, "@test/slow")
        XCTAssertEqual(second, .read(id: "same-id", result: .ok("slow-val")))

        // Race B: teardown after enqueue, before delivery drain, drops the late event.
        let enqueuedBeforeReset = queue.expectEnqueue()
        XCTAssertTrue(dispatcher.enqueueExists(id: "queued-late", service: "svc", account: "a", callbackRoute: "@test/late") { _, _ in
            FaberAppleKeychainQueryResponse(status: Self.statusSuccess, payload: .none)
        })
        XCTAssertEqual(enqueuedBeforeReset.wait(timeout: .now() + .seconds(2)), .success)
        XCTAssertEqual(queue.pendingCount, 1)
        dispatcher.reset()
        XCTAssertEqual(dispatcher.pendingCount, 0)
        queue.drainAll()
        XCTAssertEqual(queue.delivered.count, 2, "queued late event must be dropped after reset")

        // Race A: teardown while worker is still in flight prevents even enqueueing.
        let inFlightEntered = DispatchSemaphore(value: 0)
        let inFlightGate = DispatchSemaphore(value: 0)
        let inFlightFinished = DispatchSemaphore(value: 0)
        XCTAssertTrue(dispatcher.enqueueRead(id: "inflight-late", service: "svc", account: "a", callbackRoute: "@test/late2") { _, _ in
            inFlightEntered.signal()
            inFlightGate.wait()
            defer { inFlightFinished.signal() }
            return FaberAppleKeychainQueryResponse(status: Self.statusSuccess, payload: .data(Data("never-deliver".utf8)))
        })
        XCTAssertEqual(inFlightEntered.wait(timeout: .now() + .seconds(2)), .success)
        dispatcher.reset()
        inFlightGate.signal()
        XCTAssertEqual(inFlightFinished.wait(timeout: .now() + .seconds(2)), .success)
        // Give worker closure a brief moment to return past isActive check.
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(queue.pendingCount, 0, "in-flight lookup must not enqueue after reset")
        XCTAssertEqual(dispatcher.pendingCount, 0)
        XCTAssertEqual(queue.delivered.count, 2)
    }

    @MainActor
    func testCheckedRoutesViaHostDispatchMainActorOverlapDelayedAndUnavailable() throws {
        final class FakeHost: FaberAppleHost, @unchecked Sendable {
            let executor: FaberAppleKeychain.QueryExecutor

            init(executor: @escaping FaberAppleKeychain.QueryExecutor) {
                self.executor = executor
                super.init()
            }

            override func apple_keychain_get_checked(_ args: [String]) throws -> Bool {
                guard args.count >= 4 else {
                    throw FaberSermoFault(
                        kind: "invalid_argument",
                        message: "apple:keychain/get_checked expects [id, service, account, callbackRoute]"
                    )
                }
                return FaberAppleKeychain.getChecked(
                    id: args[0],
                    service: args[1],
                    account: args[2],
                    callbackRoute: args[3],
                    executor: executor
                )
            }

            override func apple_keychain_exists_checked(_ args: [String]) throws -> Bool {
                guard args.count >= 4 else {
                    throw FaberSermoFault(
                        kind: "invalid_argument",
                        message: "apple:keychain/exists_checked expects [id, service, account, callbackRoute]"
                    )
                }
                return FaberAppleKeychain.existsChecked(
                    id: args[0],
                    service: args[1],
                    account: args[2],
                    callbackRoute: args[3],
                    executor: executor
                )
            }
        }

        FaberSermo.reset()
        FaberAppleKeychain.resetPendingLookups()
        defer {
            FaberAppleKeychain.resetPendingLookups()
            FaberSermo.reset()
        }

        // Unavailable host fails closed.
        for route in [
            "apple:keychain/get_checked",
            "@faberlang/apple:keychain/get_checked",
            "apple:keychain/exists_checked",
            "@faberlang/apple:keychain/exists_checked",
        ] {
            XCTAssertThrowsError(try FaberSermo.open(route, opener: ["id", "svc", "acct", "@test/cb"]).readBool()) { error in
                let fault = error as? FaberSermoFault
                XCTAssertEqual(fault?.kind, "unavailable")
            }
        }

        let delayedEntered = expectation(description: "delayed worker started")
        let delayedGate = DispatchSemaphore(value: 0)
        let received = ResultRecorder<(payload: String, onMain: Bool)>()
        let delayedDone = expectation(description: "delayed callback delivered on main actor")
        let sentinel = "synthetic-host-secret-\(UUID().uuidString)"

        let fakeHost = FakeHost { query, expectsData in
            #if canImport(Security)
            let acct = (query[kSecAttrAccount as String] as? String) ?? ""
            #else
            let acct = (query["acct"] as? String) ?? ""
            #endif
            if acct == "delayed" {
                delayedEntered.fulfill()
                delayedGate.wait()
                return FaberAppleKeychainQueryResponse(
                    status: Self.statusSuccess,
                    payload: expectsData ? .data(Data("delayed-ok".utf8)) : .none
                )
            }
            if acct == "missing" {
                return FaberAppleKeychainQueryResponse(status: Self.statusNotFound, payload: .none)
            }
            if acct == "locked" {
                return FaberAppleKeychainQueryResponse(status: Self.statusInteractionNotAllowed, payload: .none)
            }
            if acct == "bad-utf8" {
                return FaberAppleKeychainQueryResponse(
                    status: Self.statusSuccess,
                    payload: expectsData ? .data(Data(sentinel.utf8) + Data([0xff])) : .none
                )
            }
            return FaberAppleKeychainQueryResponse(
                status: Self.statusSuccess,
                payload: expectsData ? .data(Data("".utf8)) : .none
            )
        }
        fakeHost.install()
        FaberSermo.registerRoute("@test/kc:cb") { opener in
            let payload = (opener as? String) ?? ""
            received.append((payload: payload, onMain: Thread.isMainThread))
            if payload.contains("\"id\":\"delayed-1\"") {
                delayedDone.fulfill()
            }
            return nil
        }

        // Delayed request must not block the main actor.
        XCTAssertTrue(try FaberSermo.open(
            "apple:keychain/get_checked",
            opener: ["delayed-1", "org.faberlang.test", "delayed", "@test/kc:cb"]
        ).readBool())
        let mainProgressed = expectation(description: "main actor ran while keychain worker blocked")
        DispatchQueue.main.async {
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(received.values.count, 0)
            mainProgressed.fulfill()
        }
        wait(for: [delayedEntered, mainProgressed], timeout: 2.0)
        delayedGate.signal()
        wait(for: [delayedDone], timeout: 2.0)

        // Dispatch short & canonical overlapping requests covering empty, missing, locked, invalid utf-8, and invalid query.
        let batchDone = expectation(description: "all batch callbacks received")
        let batchTarget = 1 + 6 // delayed-1 + 6 below
        FaberSermo.registerRoute("@test/kc:batch") { opener in
            let payload = (opener as? String) ?? ""
            received.append((payload: payload, onMain: Thread.isMainThread))
            if received.values.count == batchTarget {
                batchDone.fulfill()
            }
            return nil
        }

        XCTAssertTrue(try FaberSermo.open("@faberlang/apple:keychain/get_checked", opener: ["empty-1", "svc", "empty", "@test/kc:batch"]).readBool())
        XCTAssertTrue(try FaberSermo.open("apple:keychain/get_checked", opener: ["missing-1", "svc", "missing", "@test/kc:batch"]).readBool())
        XCTAssertTrue(try FaberSermo.open("@faberlang/apple:keychain/get_checked", opener: ["locked-1", "svc", "locked", "@test/kc:batch"]).readBool())
        XCTAssertTrue(try FaberSermo.open("apple:keychain/get_checked", opener: ["badutf8-1", "svc", "bad-utf8", "@test/kc:batch"]).readBool())
        XCTAssertTrue(try FaberSermo.open("@faberlang/apple:keychain/exists_checked", opener: ["exists-locked-1", "svc", "locked", "@test/kc:batch"]).readBool())
        XCTAssertTrue(try FaberSermo.open("apple:keychain/exists_checked", opener: ["exists-badq-1", " ", "acct", "@test/kc:batch"]).readBool())

        wait(for: [batchDone], timeout: 2.0)
        XCTAssertTrue(received.values.allSatisfy(\.onMain))
        var byID: [String: FaberAppleKeychainLookupResponse] = [:]
        for item in received.values {
            XCTAssertFalse(item.payload.contains(sentinel))
            let decoded = try XCTUnwrap(FaberAppleKeychain.decodeLookupResponse(item.payload))
            XCTAssertNil(byID[decoded.id], "duplicate delivery for \(decoded.id)")
            byID[decoded.id] = decoded
        }
        XCTAssertEqual(byID["delayed-1"], .read(id: "delayed-1", result: .ok("delayed-ok")))
        XCTAssertEqual(byID["empty-1"], .read(id: "empty-1", result: .ok("")))
        XCTAssertEqual(byID["missing-1"], .read(id: "missing-1", result: .missing))
        XCTAssertEqual(byID["locked-1"]?.status, "error")
        #if canImport(Security)
        XCTAssertEqual(byID["locked-1"]?.errorKind, "locked")
        XCTAssertEqual(byID["exists-locked-1"]?.errorKind, "locked")
        #endif
        XCTAssertEqual(byID["badutf8-1"]?.status, "error")
        XCTAssertEqual(byID["badutf8-1"]?.errorKind, "invalid_data")
        XCTAssertEqual(byID["exists-badq-1"]?.status, "error")
        XCTAssertEqual(byID["exists-badq-1"]?.errorKind, "invalid_query")

        // Throwing callback route does not crash the host.
        let throwingDone = expectation(description: "throwing callback invoked")
        FaberSermo.registerRoute("@test/kc:throw") { _ in
            throwingDone.fulfill()
            throw FaberSermoFault(kind: "app_error", message: "synthetic handler failure")
        }
        XCTAssertTrue(try FaberSermo.open("apple:keychain/get_checked", opener: ["throw-1", "svc", "empty", "@test/kc:throw"]).readBool())
        wait(for: [throwingDone], timeout: 2.0)

        // Malformed inputs on short and canonical dispatch names.
        for route in [
            "apple:keychain/get_checked",
            "@faberlang/apple:keychain/get_checked",
            "apple:keychain/exists_checked",
            "@faberlang/apple:keychain/exists_checked",
        ] {
            for badArgs in [[], ["a"], ["a", "b"], ["a", "b", "c"]] {
                XCTAssertThrowsError(try FaberSermo.open(route, opener: badArgs).readBool()) { error in
                    XCTAssertEqual((error as? FaberSermoFault)?.kind, "invalid_argument")
                }
            }
            XCTAssertThrowsError(try FaberSermo.open(route, opener: "not-a-list").readBool()) { error in
                XCTAssertEqual((error as? FaberSermoFault)?.kind, "wrong_type")
            }
            XCTAssertFalse(try FaberSermo.open(route, opener: ["", "svc", "acct", "@test/kc:cb"]).readBool())
            XCTAssertFalse(try FaberSermo.open(route, opener: ["id", "svc", "acct", "   "]).readBool())
        }
    }

    @MainActor
    func testLiveCheckedKeychainRoutesRoundTripIfAvailable() throws {
        FaberSermo.reset()
        FaberAppleKeychain.resetPendingLookups()
        let service = "org.faberlang.apple.tests.checked.routes.\(UUID().uuidString)"
        let account = "disposable-route-token"
        defer {
            _ = FaberAppleKeychain.delete(service: service, account: account)
            FaberAppleKeychain.resetPendingLookups()
            FaberSermo.reset()
        }

        let host = FaberAppleHost()
        host.install()

        let results = ResultRecorder<FaberAppleKeychainLookupResponse>()
        var expectedCount = 0
        var waitExp: XCTestExpectation?
        FaberSermo.registerRoute("@test/kc:live") { opener in
            let json = (opener as? String) ?? ""
            if let decoded = FaberAppleKeychain.decodeLookupResponse(json) {
                results.append(decoded)
            }
            if results.values.count == expectedCount {
                waitExp?.fulfill()
            }
            return nil
        }

        func fetchPair(_ prefix: String) throws -> (read: FaberAppleKeychainLookupResponse, exists: FaberAppleKeychainLookupResponse) {
            let start = results.values.count
            expectedCount = start + 2
            let exp = expectation(description: "live pair \(prefix)")
            waitExp = exp
            XCTAssertTrue(try FaberSermo.open("apple:keychain/exists_checked", opener: ["\(prefix)-exists", service, account, "@test/kc:live"]).readBool())
            XCTAssertTrue(try FaberSermo.open("@faberlang/apple:keychain/get_checked", opener: ["\(prefix)-get", service, account, "@test/kc:live"]).readBool())
            wait(for: [exp], timeout: 3.0)
            let batch = results.values.suffix(2)
            let read = try XCTUnwrap(batch.first(where: { $0.id == "\(prefix)-get" }))
            let exists = try XCTUnwrap(batch.first(where: { $0.id == "\(prefix)-exists" }))
            return (read, exists)
        }

        let initial = try fetchPair("initial")
        if initial.exists.status == "error" {
            throw XCTSkip("Keychain unavailable in this unsigned/headless test environment")
        }
        XCTAssertEqual(initial.exists, .exists(id: "initial-exists", result: .missing))
        XCTAssertEqual(initial.read, .read(id: "initial-get", result: .missing))

        guard FaberAppleKeychain.set(service: service, account: account, secret: "") else {
            throw XCTSkip("Keychain write unavailable in this unsigned/headless test environment")
        }
        let empty = try fetchPair("empty")
        XCTAssertEqual(empty.exists, .exists(id: "empty-exists", result: .exists))
        XCTAssertEqual(empty.read, .read(id: "empty-get", result: .ok("")))

        let synthetic = "synthetic-route-secret-café\nline2"
        XCTAssertTrue(FaberAppleKeychain.set(service: service, account: account, secret: synthetic))
        let stored = try fetchPair("stored")
        XCTAssertEqual(stored.exists, .exists(id: "stored-exists", result: .exists))
        XCTAssertEqual(stored.read, .read(id: "stored-get", result: .ok(synthetic)))

        XCTAssertTrue(FaberAppleKeychain.delete(service: service, account: account))
        let deleted = try fetchPair("deleted")
        XCTAssertEqual(deleted.exists, .exists(id: "deleted-exists", result: .missing))
        XCTAssertEqual(deleted.read, .read(id: "deleted-get", result: .missing))
    }
}
