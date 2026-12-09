import AusguckKit
import Foundation
import Security

/// Keeps the pairing (host, port, key) in the iOS Keychain. The key never
/// touches UserDefaults, files, or logs.
struct PairingStore: Sendable {
    struct StoreError: Error, Equatable {
        let status: OSStatus
    }

    var service = "dev.alexschneider.ausguck.empfaenger"
    var account = "pairing"

    private var identity: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
    }

    func load() -> Pairing? {
        var query = identity
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Pairing.self, from: data)
    }

    func save(_ pairing: Pairing) throws {
        let data = try JSONEncoder().encode(pairing)
        let update: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(identity as CFDictionary, update as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else { throw StoreError(status: updateStatus) }

        var add = identity
        add[kSecValueData as String] = data
        // Readable after the first unlock, never leaves this device (no backup, no iCloud).
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw StoreError(status: addStatus) }
    }

    func delete() {
        SecItemDelete(identity as CFDictionary)
    }
}
