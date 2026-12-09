import Foundation
import Security

/// A new namespace is created at interactive sign-in. A new revision is created on token rotation.
struct StoredSession: Sendable {
    let namespace: UUID
    let refreshToken: String
    let revision: UUID

    init(namespace: UUID = UUID(), refreshToken: String, revision: UUID = UUID()) {
        self.namespace = namespace
        self.refreshToken = refreshToken
        self.revision = revision
    }

    static func tag(namespace: UUID, revision: UUID) -> Data {
        Data("\(namespace.uuidString)/\(revision.uuidString)".utf8)
    }

    var tag: Data { Self.tag(namespace: namespace, revision: revision) }
}

protocol SessionStore: Sendable {
    func read() throws -> StoredSession?
    func start(_ session: StoredSession) throws
    func rotate(_ session: StoredSession, replacing previous: StoredSession) throws
    func remove(_ session: StoredSession) throws
}

/// Uses the macOS login keychain, available to a locally built SwiftPM executable.
// The optional keychain handle selects an isolated database in tests. Concurrent SecItem operations
// use local query dictionaries and are synchronized by macOS Keychain Services.
struct KeychainTokenStore: SessionStore, @unchecked Sendable {
    let account: String
    private let keychain: SecKeychain?

    init(account: String, keychain: SecKeychain? = nil) {
        self.account = account
        self.keychain = keychain
    }

    private static let service = "MailMinute.Microsoft365.Session.v1"
    static let legacyService = "Postfach.Microsoft365.RefreshToken"

    private func query(_ service: String, adding: Bool = false) -> [CFString: Any] {
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword,
                                      kSecAttrService: service, kSecAttrAccount: account]
        if let keychain {
            if adding { query[kSecUseKeychain] = keychain }
            else { query[kSecMatchSearchList] = [keychain] }
        }
        return query
    }

    private func readCurrent() throws -> StoredSession? {
        var lookup = query(Self.service)
        lookup[kSecMatchLimit] = kSecMatchLimitOne
        lookup[kSecReturnAttributes] = true
        lookup[kSecReturnData] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw AccountError.keychain(status) }
        guard let fields = item as? [CFString: Any],
              let data = fields[kSecValueData] as? Data, let token = String(data: data, encoding: .utf8),
              !token.isEmpty, token.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let tag = fields[kSecAttrGeneric] as? Data, let label = String(data: tag, encoding: .utf8) else {
            throw AccountError.keychain(errSecDecode)
        }
        let parts = label.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let namespace = UUID(uuidString: String(parts[0])),
              let revision = UUID(uuidString: String(parts[1])) else { throw AccountError.keychain(errSecDecode) }
        return StoredSession(namespace: namespace, refreshToken: token, revision: revision)
    }

    func read() throws -> StoredSession? {
        if let current = try readCurrent() { return current }
        // Move the existing item and add its tag in one update. No token is copied out and back
        // during migration. A competing migration can only win once for this service/account pair.
        let tag = StoredSession.tag(namespace: UUID(), revision: UUID())
        let attributes: [CFString: Any] = [kSecAttrService: Self.service, kSecAttrGeneric: tag]
        let status = SecItemUpdate(query(Self.legacyService) as CFDictionary, attributes as CFDictionary)
        switch status {
        case errSecSuccess, errSecDuplicateItem, errSecItemNotFound: return try readCurrent()
        default: throw AccountError.keychain(status)
        }
    }

    func start(_ session: StoredSession) throws {
        let fields: [CFString: Any] = [kSecValueData: Data(session.refreshToken.utf8), kSecAttrGeneric: session.tag]
        // A successful sign-in can replace a legacy or damaged session without reading its token.
        var migration = fields
        migration[kSecAttrService] = Self.service
        let moved = SecItemUpdate(query(Self.legacyService) as CFDictionary, migration as CFDictionary)
        if moved == errSecSuccess { return }
        if moved == errSecDuplicateItem {
            // An older installation recreated the legacy entry. The current record stays
            // authoritative if clearing the obsolete one fails.
            let removed = SecItemDelete(query(Self.legacyService) as CFDictionary)
            guard removed == errSecSuccess || removed == errSecItemNotFound else { throw AccountError.keychain(removed) }
        } else if moved != errSecItemNotFound {
            throw AccountError.keychain(moved)
        }
        let add = query(Self.service, adding: true).merging(fields) { _, rhs in rhs }
        let status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecSuccess { return }
        guard status == errSecDuplicateItem else { throw AccountError.keychain(status) }
        let updated = SecItemUpdate(query(Self.service) as CFDictionary, fields as CFDictionary)
        guard updated == errSecSuccess else { throw AccountError.keychain(updated) }
    }

    func rotate(_ session: StoredSession, replacing previous: StoredSession) throws {
        var lookup = query(Self.service)
        lookup[kSecAttrGeneric] = previous.tag
        let fields: [CFString: Any] = [kSecValueData: Data(session.refreshToken.utf8), kSecAttrGeneric: session.tag]
        try checkRevision(SecItemUpdate(lookup as CFDictionary, fields as CFDictionary))
    }

    func remove(_ session: StoredSession) throws {
        var lookup = query(Self.service)
        lookup[kSecAttrGeneric] = session.tag
        try checkRevision(SecItemCopyMatching(lookup as CFDictionary, nil))
        // A downgraded build may have written a second, legacy credential. Prevent it
        // from being adopted on the next launch after logout or grant revocation.
        let legacy = SecItemDelete(query(Self.legacyService) as CFDictionary)
        guard legacy == errSecSuccess || legacy == errSecItemNotFound else { throw AccountError.keychain(legacy) }
        try checkRevision(SecItemDelete(lookup as CFDictionary))
    }

    private func checkRevision(_ status: OSStatus) throws {
        if status == errSecItemNotFound { throw AccountError.signInRequired }
        guard status == errSecSuccess else { throw AccountError.keychain(status) }
    }
}
