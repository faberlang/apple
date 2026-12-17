import Foundation
#if canImport(Security)
import Security
#endif

/// Cross-Apple encrypted Keychain secret storage (`Security.framework`) backing `apple:keychain/*` routes.
///
/// Never logs secret values.
public enum FaberAppleKeychain {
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
