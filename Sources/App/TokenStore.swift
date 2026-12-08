import Foundation
import Security

enum TokenStoreError: LocalizedError {
    case keychain(OSStatus)
    case deleteFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .keychain(let status):
            let text = SecCopyErrorMessageString(status, nil) as String? ?? "Unbekannter Fehler"
            return "Token konnte nicht im Schlüsselbund gespeichert werden: \(text)"
        case .deleteFailed(let status):
            let text = SecCopyErrorMessageString(status, nil) as String? ?? "Unbekannter Fehler"
            return "Token konnte nicht aus dem Schlüsselbund entfernt werden: \(text)"
        }
    }
}

/// The only place the GitHub token is stored: the login keychain.
///
/// The item is created "this device only" and explicitly not synchronizable, so
/// the token never travels to iCloud Keychain or another Mac, and it is never
/// written to a file, a log or a command line.
enum TokenStore {
    private static let service = "com.repocheck.github"
    private static let account = "token"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    /// Matches every copy, including one an earlier build may have synced.
    private static var deleteQuery: [String: Any] {
        var query = baseQuery
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        return query
    }

    static func save(_ token: String) throws {
        SecItemDelete(deleteQuery as CFDictionary)
        var attributes = baseQuery
        attributes[kSecValueData as String] = Data(token.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        attributes[kSecAttrSynchronizable as String] = false
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw TokenStoreError.keychain(status) }
    }

    static func token() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecAttrSynchronizable as String] = false

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Deletes the keychain item and reports whether it is really gone.
    static func remove() throws {
        let status = SecItemDelete(deleteQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw TokenStoreError.deleteFailed(status)
        }
        guard token() == nil else { throw TokenStoreError.deleteFailed(errSecInternalError) }
    }
}
