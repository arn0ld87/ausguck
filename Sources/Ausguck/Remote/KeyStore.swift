import AusguckKit
import Foundation
import Security

/// The pairing key lives in the login keychain, nowhere else.
nonisolated enum KeyStore {
    private static let service = "dev.alexschneider.ausguck.pairing"
    private static let account = "stream-key"

    /// The stored key, or a new one when none exists yet. Nil when the
    /// keychain cannot be read or written: the stored key is then left alone,
    /// so paired receivers are not locked out by a locked keychain.
    /// Tests pass their own key and never touch the keychain.
    static func key() -> Data? {
        var request = query
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        switch SecItemCopyMatching(request as CFDictionary, &result) {
        case errSecSuccess:
            if let data = result as? Data, data.count == Pairing.keyLength { return data }
            return reset()
        case errSecItemNotFound:
            return reset()
        default:
            return nil
        }
    }

    /// A new key. Every receiver paired with the old one is locked out.
    static func reset() -> Data? {
        let fresh = Pairing.makeKey()
        return store(fresh) ? fresh : nil
    }

    private static var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    private static func store(_ key: Data) -> Bool {
        var item = query
        item[kSecValueData] = key
        item[kSecAttrLabel] = "Ausguck Kopplungsschlüssel"
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemDelete(query as CFDictionary)
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
