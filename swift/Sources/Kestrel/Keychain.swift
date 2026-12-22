import Foundation
import KestrelCore
import Security

/// API keys, one per provider, live only in the login Keychain (never in UserDefaults, files or logs).
enum Keychain {
    /// Gemini keeps the service name it had before other providers, so saved keys still work.
    private static func service(for provider: LLMProvider) -> String { "app.kestrel.mac.\(provider.rawValue)" }
    static let account = "api-key"

    private static func baseQuery(_ provider: LLMProvider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service(for: provider),
         kSecAttrAccount as String: account]
    }

    static func read(for provider: LLMProvider) -> String? {
        var q = baseQuery(provider)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(_ key: String, for provider: LLMProvider) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return delete(for: provider) }
        let data = Data(trimmed.utf8)
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(baseQuery(provider) as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = baseQuery(provider)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    static func delete(for provider: LLMProvider) -> Bool {
        let s = SecItemDelete(baseQuery(provider) as CFDictionary)
        return s == errSecSuccess || s == errSecItemNotFound
    }
}
