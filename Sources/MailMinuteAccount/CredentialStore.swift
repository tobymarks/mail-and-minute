import Foundation
import Security

protocol RefreshTokenStore: Sendable {
    func read() throws -> String?
    func save(_ token: String) throws
    func remove() throws
}

/// Uses the macOS login keychain, available to a locally built SwiftPM executable.
struct KeychainTokenStore: RefreshTokenStore {
    let account: String

    // The original service name also identifies credentials saved before the app was renamed.
    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword,
         kSecAttrService: "Postfach.Microsoft365.RefreshToken",
         kSecAttrAccount: account]
    }

    func read() throws -> String? {
        var attributes = query
        attributes[kSecMatchLimit] = kSecMatchLimitOne
        attributes[kSecReturnData] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw AccountError.keychain(status) }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8), !value.isEmpty else {
            throw AccountError.keychain(errSecDecode)
        }
        return value
    }

    func save(_ token: String) throws {
        let value = Data(token.utf8)
        let updated = SecItemUpdate(query as CFDictionary, [kSecValueData: value] as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw AccountError.keychain(updated) }
        var attributes = query
        attributes[kSecValueData] = value
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw AccountError.keychain(status) }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AccountError.keychain(status) }
    }
}
