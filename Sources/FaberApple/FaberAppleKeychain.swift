import Foundation
#if canImport(Security)
import Security
#endif

/// Structured failure categories for checked Keychain lookup operations.
///
/// Never embeds secret payloads.
public enum FaberAppleKeychainErrorKind: String, Equatable, Sendable {
    /// Service or account was empty/whitespace, or Security rejected the query parameters.
    case invalidQuery = "invalid_query"
    /// `Security.framework` or the Keychain service is unavailable.
    case unavailable = "unavailable"
    /// Item access requires unlocking or user interaction that is currently disallowed.
    case locked = "locked"
    /// Caller lacks permission, authentication, or required entitlements, or canceled auth.
    case denied = "denied"
    /// Query succeeded with a missing, unexpected-type, or invalid UTF-8 payload.
    case invalidData = "invalid_data"
    /// Any other non-success `OSStatus`.
    case status = "status"
}

/// Structured failure details for checked Keychain lookup operations.
///
/// Contains only classification, optional `OSStatus`, and a non-secret diagnostic message.
public struct FaberAppleKeychainError: Error, Equatable, Sendable {
    public let kind: FaberAppleKeychainErrorKind
    public let status: Int32?
    public let message: String

    public init(kind: FaberAppleKeychainErrorKind, status: Int32? = nil, message: String) {
        self.kind = kind
        self.status = status
        self.message = message
    }
}

/// Result of a checked Keychain value lookup (`getChecked`).
///
/// - `.ok(secret)` — item found and strictly decoded as UTF-8 (including empty `""`).
/// - `.missing` — returned **only** for `errSecItemNotFound`.
/// - `.error(error)` — invalid query, unavailable Security/Keychain, locked, denied,
///   invalid data, or any other non-success `OSStatus`.
public enum FaberAppleKeychainReadResult: Equatable, Sendable {
    case ok(String)
    case missing
    case error(FaberAppleKeychainError)
}

/// Result of a checked Keychain existence lookup (`existsChecked`).
///
/// Existence lookups never request or decode the secret payload.
/// - `.exists` — item found (`errSecSuccess`).
/// - `.missing` — returned **only** for `errSecItemNotFound`.
/// - `.error(error)` — invalid query, unavailable Security/Keychain, locked, denied,
///   or any other non-success `OSStatus`.
public enum FaberAppleKeychainExistsResult: Equatable, Sendable {
    case exists
    case missing
    case error(FaberAppleKeychainError)
}

/// `Sendable` representation of the raw payload returned by a Keychain query inside the worker.
///
/// Keeps `CFTypeRef` values strictly confined to the worker closure.
public enum FaberAppleKeychainQueryPayload: Equatable, Sendable {
    case none
    case data(Data)
    case nonData
}

/// `Sendable` response returned by the Keychain query seam inside the worker.
public struct FaberAppleKeychainQueryResponse: Equatable, Sendable {
    public let status: Int32
    public let payload: FaberAppleKeychainQueryPayload

    public init(status: Int32, payload: FaberAppleKeychainQueryPayload = .none) {
        self.status = status
        self.payload = payload
    }
}

/// Structured JSON callback envelope dispatched via `FaberAppleEvents` for
/// `apple:keychain/get_checked` and `apple:keychain/exists_checked`.
///
/// Lossless encoding guarantees:
/// - `get` + `.ok(secret)` sets `status: "ok"` and `value: secret` (including `""`).
/// - `get` + `.missing` sets `status: "missing"` and omits `value`.
/// - `exists` + `.exists` sets `status: "ok"` and `exists: true`.
/// - `exists` + `.missing` sets `status: "missing"` and `exists: false`.
/// - `.error(err)` sets `status: "error"`, `error_kind`, optional `os_status`, and non-secret `error`,
///   and always omits `value` and `exists`.
public struct FaberAppleKeychainLookupResponse: Codable, Sendable, Equatable {
    public let id: String
    public let operation: String
    public let status: String
    public let value: String?
    public let exists: Bool?
    public let errorKind: String?
    public let osStatus: Int32?
    public let error: String?

    enum CodingKeys: String, CodingKey {
        case id
        case operation
        case status
        case value
        case exists
        case errorKind = "error_kind"
        case osStatus = "os_status"
        case error
    }

    public init(
        id: String,
        operation: String,
        status: String,
        value: String? = nil,
        exists: Bool? = nil,
        errorKind: String? = nil,
        osStatus: Int32? = nil,
        error: String? = nil
    ) {
        self.id = id
        self.operation = operation
        self.status = status
        self.value = value
        self.exists = exists
        self.errorKind = errorKind
        self.osStatus = osStatus
        self.error = error
    }

    public static func read(id: String, result: FaberAppleKeychainReadResult) -> FaberAppleKeychainLookupResponse {
        switch result {
        case .ok(let secret):
            return FaberAppleKeychainLookupResponse(
                id: id,
                operation: "get",
                status: "ok",
                value: secret
            )
        case .missing:
            return FaberAppleKeychainLookupResponse(
                id: id,
                operation: "get",
                status: "missing"
            )
        case .error(let err):
            return FaberAppleKeychainLookupResponse(
                id: id,
                operation: "get",
                status: "error",
                errorKind: err.kind.rawValue,
                osStatus: err.status,
                error: err.message
            )
        }
    }

    public static func exists(id: String, result: FaberAppleKeychainExistsResult) -> FaberAppleKeychainLookupResponse {
        switch result {
        case .exists:
            return FaberAppleKeychainLookupResponse(
                id: id,
                operation: "exists",
                status: "ok",
                exists: true
            )
        case .missing:
            return FaberAppleKeychainLookupResponse(
                id: id,
                operation: "exists",
                status: "missing",
                exists: false
            )
        case .error(let err):
            return FaberAppleKeychainLookupResponse(
                id: id,
                operation: "exists",
                status: "error",
                errorKind: err.kind.rawValue,
                osStatus: err.status,
                error: err.message
            )
        }
    }
}

/// Thread-safe coordinator guaranteeing per-request identity, exact-once callback delivery,
/// and teardown/late-event suppression for checked async Keychain lookups.
final class FaberAppleKeychainDispatcher: @unchecked Sendable {
    typealias DeliverySink = @Sendable (
        _ route: String,
        _ payload: String,
        _ shouldDeliver: @escaping @Sendable () -> Bool
    ) -> Void

    private let lock = NSLock()
    private var activeTokens: Set<UUID> = []
    private let deliver: DeliverySink

    init(
        deliver: @escaping DeliverySink = { route, payload, shouldDeliver in
            FaberAppleEvents.dispatch(
                route: route,
                payload: payload,
                logCategory: "keychain",
                shouldDeliver: shouldDeliver
            )
        }
    ) {
        self.deliver = deliver
    }

    var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return activeTokens.count
    }

    func reset() {
        lock.lock()
        activeTokens.removeAll()
        lock.unlock()
    }

    func enqueueRead(
        id rawID: String,
        service: String,
        account: String,
        callbackRoute rawRoute: String,
        executor: FaberAppleKeychain.QueryExecutor? = nil
    ) -> Bool {
        let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        let route = rawRoute.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !route.isEmpty else {
            return false
        }

        let token = registerToken()
        FaberAppleKeychain.getChecked(
            service: service,
            account: account,
            executor: executor
        ) { [weak self] result in
            guard let self, self.isActive(token) else { return }
            let envelope = FaberAppleKeychainLookupResponse.read(id: id, result: result)
            let payload = FaberAppleKeychain.encodeLookupResponse(envelope)
            self.deliver(route, payload) { [weak self] in
                self?.claim(token) ?? false
            }
        }
        return true
    }

    func enqueueExists(
        id rawID: String,
        service: String,
        account: String,
        callbackRoute rawRoute: String,
        executor: FaberAppleKeychain.QueryExecutor? = nil
    ) -> Bool {
        let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        let route = rawRoute.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !route.isEmpty else {
            return false
        }

        let token = registerToken()
        FaberAppleKeychain.existsChecked(
            service: service,
            account: account,
            executor: executor
        ) { [weak self] result in
            guard let self, self.isActive(token) else { return }
            let envelope = FaberAppleKeychainLookupResponse.exists(id: id, result: result)
            let payload = FaberAppleKeychain.encodeLookupResponse(envelope)
            self.deliver(route, payload) { [weak self] in
                self?.claim(token) ?? false
            }
        }
        return true
    }

    private func registerToken() -> UUID {
        let token = UUID()
        lock.lock()
        activeTokens.insert(token)
        lock.unlock()
        return token
    }

    private func isActive(_ token: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeTokens.contains(token)
    }

    private func claim(_ token: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeTokens.remove(token) != nil
    }
}

/// Cross-Apple encrypted Keychain secret storage (`Security.framework`) backing `apple:keychain/*` routes.
///
/// Never logs secret values and never performs destructive recovery on lookup errors.
public enum FaberAppleKeychain {
    /// Injectable query seam invoked strictly inside the background worker.
    ///
    /// Receives the constructed query dictionary and whether a payload (`kSecReturnData`) is expected.
    /// Neither the query dictionary nor any `CFTypeRef` leaves the worker.
    public typealias QueryExecutor = @Sendable (
        _ query: [String: Any],
        _ expectsData: Bool
    ) -> FaberAppleKeychainQueryResponse

    private static let dispatcher = FaberAppleKeychainDispatcher()

    private static let workerQueue = DispatchQueue(
        label: "org.faberlang.apple.keychain.worker",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private static let itemNotFoundStatus: Int32 = {
        #if canImport(Security)
        errSecItemNotFound
        #else
        -25300
        #endif
    }()

    private static let successStatus: Int32 = {
        #if canImport(Security)
        errSecSuccess
        #else
        0
        #endif
    }()

    #if canImport(Security)
    private static let defaultQueryExecutor: QueryExecutor = { query, expectsData in
        if expectsData {
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            guard status == errSecSuccess else {
                return FaberAppleKeychainQueryResponse(status: status, payload: .none)
            }
            guard let result else {
                return FaberAppleKeychainQueryResponse(status: status, payload: .none)
            }
            guard let data = result as? Data else {
                return FaberAppleKeychainQueryResponse(status: status, payload: .nonData)
            }
            return FaberAppleKeychainQueryResponse(status: status, payload: .data(data))
        } else {
            let status = SecItemCopyMatching(query as CFDictionary, nil)
            return FaberAppleKeychainQueryResponse(status: status, payload: .none)
        }
    }
    #endif

    /// Build the canonical `kSecClassGenericPassword` base query dictionary for `(service, account)`.
    /// Returns `nil` when either `service` or `account` is empty.
    public static func baseQuery(service: String, account: String) -> [String: Any]? {
        let trimmedService = service.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedService.isEmpty, !trimmedAccount.isEmpty else {
            return nil
        }
        #if canImport(Security)
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: trimmedService,
            kSecAttrAccount as String: trimmedAccount,
        ]
        #else
        return [
            "class": "genp",
            "svce": trimmedService,
            "acct": trimmedAccount,
        ]
        #endif
    }

    /// Run a checked UTF-8 secret lookup off the main actor.
    ///
    /// Security dictionaries are constructed and queried strictly inside the worker queue.
    /// Guarantees `completion` is called exactly once on the worker queue with a non-secret result.
    public static func getChecked(
        service: String,
        account: String,
        executor: QueryExecutor? = nil,
        completion: @escaping @Sendable (FaberAppleKeychainReadResult) -> Void
    ) {
        workerQueue.async {
            guard var query = baseQuery(service: service, account: account) else {
                completion(.error(invalidQueryError()))
                return
            }
            guard let activeExecutor = resolveExecutor(executor) else {
                completion(.error(unavailableSecurityError()))
                return
            }
            #if canImport(Security)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            #else
            query["r_Data"] = true
            query["m_Limit"] = "m_LimitOne"
            #endif
            let response = activeExecutor(query, true)
            completion(classifyReadResponse(response))
        }
    }

    /// Async wrapper for `getChecked(service:account:executor:completion:)`.
    public static func getChecked(
        service: String,
        account: String,
        executor: QueryExecutor? = nil
    ) async -> FaberAppleKeychainReadResult {
        await withCheckedContinuation { continuation in
            getChecked(service: service, account: account, executor: executor) { result in
                continuation.resume(returning: result)
            }
        }
    }

    /// Run a checked existence lookup off the main actor without requesting the secret payload.
    ///
    /// Security dictionaries are constructed and queried strictly inside the worker queue.
    /// Guarantees `completion` is called exactly once on the worker queue.
    public static func existsChecked(
        service: String,
        account: String,
        executor: QueryExecutor? = nil,
        completion: @escaping @Sendable (FaberAppleKeychainExistsResult) -> Void
    ) {
        workerQueue.async {
            guard var query = baseQuery(service: service, account: account) else {
                completion(.error(invalidQueryError()))
                return
            }
            guard let activeExecutor = resolveExecutor(executor) else {
                completion(.error(unavailableSecurityError()))
                return
            }
            #if canImport(Security)
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            #else
            query["m_Limit"] = "m_LimitOne"
            #endif
            let response = activeExecutor(query, false)
            completion(classifyExistsResponse(response))
        }
    }

    /// Async wrapper for `existsChecked(service:account:executor:completion:)`.
    public static func existsChecked(
        service: String,
        account: String,
        executor: QueryExecutor? = nil
    ) async -> FaberAppleKeychainExistsResult {
        await withCheckedContinuation { continuation in
            existsChecked(service: service, account: account, executor: executor) { result in
                continuation.resume(returning: result)
            }
        }
    }

    /// Encode a `FaberAppleKeychainLookupResponse` as a deterministic, lossless JSON string.
    ///
    /// Never leaks secret payloads when encoding error envelopes.
    public static func encodeLookupResponse(_ response: FaberAppleKeychainLookupResponse) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(response),
           let json = String(data: data, encoding: .utf8)
        {
            return json
        }
        let fallback = FaberAppleKeychainLookupResponse(
            id: response.id,
            operation: response.operation,
            status: "error",
            errorKind: FaberAppleKeychainErrorKind.invalidData.rawValue,
            error: "failed to encode keychain response"
        )
        if let data = try? encoder.encode(fallback),
           let json = String(data: data, encoding: .utf8)
        {
            return json
        }
        return "{\"error\":\"failed to encode keychain response\",\"error_kind\":\"invalid_data\",\"status\":\"error\"}"
    }

    /// Decode a deterministic JSON callback payload produced by `encodeLookupResponse(_:)`.
    public static func decodeLookupResponse(_ json: String) -> FaberAppleKeychainLookupResponse? {
        guard let data = json.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(FaberAppleKeychainLookupResponse.self, from: data)
    }

    /// Enqueue a checked Keychain value lookup on the concurrent worker queue and deliver
    /// its lossless JSON envelope to `callbackRoute` serially on `@MainActor` via `FaberAppleEvents`.
    ///
    /// Returns `false` synchronously without scheduling work if `id` or `callbackRoute` is blank.
    /// Empty or whitespace `service`/`account` values are accepted and delivered asynchronously as
    /// `status: "error"`, `error_kind: "invalid_query"`.
    @discardableResult
    public static func getChecked(
        id: String,
        service: String,
        account: String,
        callbackRoute: String,
        executor: QueryExecutor? = nil
    ) -> Bool {
        dispatcher.enqueueRead(
            id: id,
            service: service,
            account: account,
            callbackRoute: callbackRoute,
            executor: executor
        )
    }

    /// Enqueue a checked Keychain existence lookup on the concurrent worker queue and deliver
    /// its lossless JSON envelope to `callbackRoute` serially on `@MainActor` via `FaberAppleEvents`.
    ///
    /// Never requests or decodes the secret payload.
    /// Returns `false` synchronously without scheduling work if `id` or `callbackRoute` is blank.
    /// Empty or whitespace `service`/`account` values are accepted and delivered asynchronously as
    /// `status: "error"`, `error_kind: "invalid_query"`.
    @discardableResult
    public static func existsChecked(
        id: String,
        service: String,
        account: String,
        callbackRoute: String,
        executor: QueryExecutor? = nil
    ) -> Bool {
        dispatcher.enqueueExists(
            id: id,
            service: service,
            account: account,
            callbackRoute: callbackRoute,
            executor: executor
        )
    }

    /// Drop any in-flight or queued checked Keychain lookup callbacks so late replies cannot fire
    /// after teardown, sign-out, or between tests.
    public static func resetPendingLookups() {
        dispatcher.reset()
    }

    static var pendingLookupCount: Int {
        dispatcher.pendingCount
    }

    private static func resolveExecutor(_ injected: QueryExecutor?) -> QueryExecutor? {
        if let injected {
            return injected
        }
        #if canImport(Security)
        return defaultQueryExecutor
        #else
        return nil
        #endif
    }

    private static func invalidQueryError() -> FaberAppleKeychainError {
        FaberAppleKeychainError(
            kind: .invalidQuery,
            status: nil,
            message: "service and account must be non-empty"
        )
    }

    private static func unavailableSecurityError() -> FaberAppleKeychainError {
        FaberAppleKeychainError(
            kind: .unavailable,
            status: nil,
            message: "Security framework unavailable"
        )
    }

    static func classifyReadResponse(_ response: FaberAppleKeychainQueryResponse) -> FaberAppleKeychainReadResult {
        if response.status == itemNotFoundStatus {
            return .missing
        }
        guard response.status == successStatus else {
            return .error(classifyStatus(response.status))
        }
        switch response.payload {
        case .data(let data):
            guard let secret = String(data: data, encoding: .utf8) else {
                return .error(FaberAppleKeychainError(
                    kind: .invalidData,
                    status: response.status,
                    message: "invalid utf-8"
                ))
            }
            return .ok(secret)
        case .none:
            return .error(FaberAppleKeychainError(
                kind: .invalidData,
                status: response.status,
                message: "missing data payload"
            ))
        case .nonData:
            return .error(FaberAppleKeychainError(
                kind: .invalidData,
                status: response.status,
                message: "unexpected payload type"
            ))
        }
    }

    static func classifyExistsResponse(_ response: FaberAppleKeychainQueryResponse) -> FaberAppleKeychainExistsResult {
        if response.status == itemNotFoundStatus {
            return .missing
        }
        guard response.status == successStatus else {
            return .error(classifyStatus(response.status))
        }
        return .exists
    }

    static func classifyStatus(_ status: Int32) -> FaberAppleKeychainError {
        #if canImport(Security)
        let kind: FaberAppleKeychainErrorKind
        switch status {
        case errSecParam, errSecBadReq:
            kind = .invalidQuery
        case errSecNotAvailable, errSecNoSuchKeychain, errSecInvalidKeychain, errSecUnimplemented:
            kind = .unavailable
        case errSecInteractionNotAllowed, errSecInteractionRequired:
            kind = .locked
        case errSecAuthFailed, errSecMissingEntitlement, errSecUserCanceled:
            kind = .denied
        case errSecDecode:
            kind = .invalidData
        default:
            kind = .status
        }
        return FaberAppleKeychainError(
            kind: kind,
            status: status,
            message: statusMessage(status)
        )
        #else
        return FaberAppleKeychainError(
            kind: .status,
            status: status,
            message: "keychain error \(status)"
        )
        #endif
    }

    #if canImport(Security)
    private static func statusMessage(_ status: Int32) -> String {
        if let message = SecCopyErrorMessageString(status, nil) as String? {
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return "keychain error \(status)"
    }
    #endif

    /// Read a UTF-8 secret synchronously from the Keychain, returning `""` if not found, locked, or unavailable.
    ///
    /// Deprecated for blocking UI / main-actor use: use `getChecked(id:service:account:callbackRoute:)`
    /// or `getChecked(service:account:)` off the main actor instead so empty values, absence, and errors
    /// stay distinct without stalling the UI thread.
    @available(*, deprecated, message: "Blocking and lossy; use getChecked(id:service:account:callbackRoute:) or getChecked(service:account:) off the main actor.")
    public static func get(service: String, account: String) -> String {
        getLegacySync(service: service, account: account)
    }

    static func getLegacySync(service: String, account: String) -> String {
        #if canImport(Security)
        guard var query = baseQuery(service: service, account: account) else {
            return ""
        }
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return ""
        }
        return String(decoding: data, as: UTF8.self)
        #else
        _ = (service, account)
        return ""
        #endif
    }

    /// Store or update a UTF-8 secret in the Keychain (`kSecClassGenericPassword`).
    @discardableResult
    public static func set(service: String, account: String, secret: String) -> Bool {
        #if canImport(Security)
        guard let query = baseQuery(service: service, account: account) else {
            return false
        }
        let data = Data(secret.utf8)
        let updateAttributes: [String: Any] = [
            kSecValueData as String: data,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        if updateStatus != errSecItemNotFound {
            return false
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        return addStatus == errSecSuccess
        #else
        _ = (service, account, secret)
        return false
        #endif
    }

    /// Delete a secret from the Keychain. Returns `true` if the item was deleted.
    @discardableResult
    public static func delete(service: String, account: String) -> Bool {
        #if canImport(Security)
        guard let query = baseQuery(service: service, account: account) else {
            return false
        }
        return SecItemDelete(query as CFDictionary) == errSecSuccess
        #else
        _ = (service, account)
        return false
        #endif
    }

    /// Check synchronously whether a secret exists in the Keychain without reading its payload.
    ///
    /// Deprecated for blocking UI / main-actor use: use `existsChecked(id:service:account:callbackRoute:)`
    /// or `existsChecked(service:account:)` off the main actor instead so absence and errors stay distinct
    /// without stalling the UI thread.
    @available(*, deprecated, message: "Blocking and lossy; use existsChecked(id:service:account:callbackRoute:) or existsChecked(service:account:) off the main actor.")
    public static func exists(service: String, account: String) -> Bool {
        existsLegacySync(service: service, account: account)
    }

    static func existsLegacySync(service: String, account: String) -> Bool {
        #if canImport(Security)
        guard var query = baseQuery(service: service, account: account) else {
            return false
        }
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
        #else
        _ = (service, account)
        return false
        #endif
    }
}
