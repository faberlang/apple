import Foundation
import XCTest
import FaberApple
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
}
