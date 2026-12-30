import Foundation
import Security

struct KeychainError: Error, Equatable {
    let status: OSStatus
}

/// Keeps a value in the Keychain, on this device only (no iCloud sync, no backup).
/// It stays readable after the first unlock, so a locked phone can still reach the companion.
/// The share sheet reads it too: see `keychain-access-groups` in `project.yml`.
struct KeychainStore<Value: Codable> {
    var service = "co.joombo.t3voice"
    let account: String

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func load() throws -> Value? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw KeychainError(status: status) }
        return try JSONDecoder().decode(Value.self, from: data)
    }

    /// Updates the stored item in place: if the write fails, the old value is still there.
    func save(_ value: Value) throws {
        let changes: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: try JSONEncoder().encode(value),
        ]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(changes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }

    /// The protection class of the stored item, for tests.
    func accessibility() -> String? {
        var search = query
        search[kSecReturnAttributes as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess,
              let attributes = item as? [String: Any]
        else { return nil }
        return attributes[kSecAttrAccessible as String] as? String
    }
}

extension KeychainStore<CompanionConnection> {
    static let connection = Self(account: "companion-connection")
}

extension KeychainStore: ConnectionStore where Value == CompanionConnection {}

extension KeychainStore<ModelChoice> {
    /// The app's `newThreadModel`, for the threads that the share sheet starts.
    static let newThreadModel = Self(account: "new-thread-model")
}
