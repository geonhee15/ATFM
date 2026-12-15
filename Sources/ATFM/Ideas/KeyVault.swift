import Foundation
import Security

/// A secret in the login keychain (a generic password). The Claude API key bills real money, so it does not
/// sit in the preferences file where any program running as the user could read it.
enum KeyVault {
    static let claudeService = "ATFM Claude API key"
    static let account = "ATFM"

    private static func query(_ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static func read(_ service: String) -> String? {
        var query = query(service)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Stores the value (an empty one removes the item). Returns the keychain's status: `errSecSuccess` when it worked.
    @discardableResult
    static func write(_ value: String, to service: String) -> OSStatus {
        let query = query(service)
        guard !value.isEmpty else {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecItemNotFound ? errSecSuccess : status
        }
        let data = Data(value.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = service
        return SecItemAdd(item as CFDictionary, nil)
    }
}
