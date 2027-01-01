import Foundation
import Security

/// Where the app keeps its tokens. Values are never logged.
protocol SecretStore: Sendable {
    func read(_ key: SecretKey) -> String?
    func write(_ key: SecretKey, value: String?)
}

enum SecretKey: String, Sendable, CaseIterable {
    case meshToken = "mesh-device-token"
    case githubToken = "github-readonly-token"
}

/// Keychain generic passwords, this device only, readable after first unlock
/// (so the App Intent works right after the Action Button wakes the phone).
struct KeychainStore: SecretStore {
    var service = "com.brainbreaking.axon.voice"

    func read(_ key: SecretKey) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let value = String(data: data, encoding: .utf8),
              !value.isEmpty else { return nil }
        return value
    }

    func write(_ key: SecretKey, value: String?) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
        ]
        SecItemDelete(base as CFDictionary)
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// In-memory store for tests and UI-test launches.
final class MemoryStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [SecretKey: String]
    init(_ values: [SecretKey: String] = [:]) { self.values = values }
    func read(_ key: SecretKey) -> String? { lock.withLock { values[key] } }
    func write(_ key: SecretKey, value: String?) { lock.withLock { values[key] = value } }
}
