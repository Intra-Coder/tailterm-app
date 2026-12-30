import Foundation
import CryptoKit
import Security
import Machines

/// Restricted to the app's local generic-password service. No query requests
/// an authentication UI or any item from another service.
struct AppleVault: Sendable {
    let service: String

    private func attributes(_ account: String? = nil) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: false
        ]
        if let account { query[kSecAttrAccount as String] = account }
        return query
    }

    func read(_ account: String) throws -> Data? {
        var query = attributes(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw VaultFailure(status: status) }
        guard let data = item as? Data, data.count == 32 else { throw StorageFailure.load }
        return data
    }

    func create(_ account: String) throws -> Data {
        let data = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        var query = attributes(account)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        query[kSecValueData as String] = data
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultFailure(status: status) }
        return data
    }

    func remove(_ account: String? = nil) throws {
        let status = SecItemDelete(attributes(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw VaultFailure(status: status) }
    }
}

struct VaultFailure: Error {
    let status: OSStatus
}
