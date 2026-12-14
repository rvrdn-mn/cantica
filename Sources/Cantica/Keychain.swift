import Foundation
import Security

/// Secrets (sign-in tokens, API keys) live in your login Keychain, never in
/// the preferences file. Readable only while your Mac is unlocked, and only on this Mac.
enum Keychain {
    static func get(_ service: String, _ account: String) -> String? {
        var q = base(service, account)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func set(_ service: String, _ account: String, _ value: String?) {
        SecItemDelete(base(service, account) as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = base(service, account)
        add[kSecValueData as String] = Data(value.utf8)
        // This Mac only: never moved to another Mac by a backup or migration.
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    private static func base(_ service: String, _ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
}
