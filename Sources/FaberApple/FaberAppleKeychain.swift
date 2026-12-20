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

    /// Read a UTF-8 secret from the Keychain, returning `""` if not found or unavailable.
    public static func get(service: String, account: String) -> String {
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

    /// Check whether a secret exists in the Keychain without reading its payload.
    public static func exists(service: String, account: String) -> Bool {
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
