import Foundation
import Security
import Testing
@testable import MailMinuteAccount

@Test func migratesAnIsolatedLegacyKeychainAndGuardsRotationsByRevision() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("fixture.keychain-db").path
    let password = UUID().uuidString
    var handle: SecKeychain?
    let created = SecKeychainCreate(path, UInt32(password.utf8.count), password, false, nil, &handle)
    try #require(created == errSecSuccess)
    let keychain = try #require(handle)
    defer { SecKeychainDelete(keychain) }
    let store = KeychainTokenStore(account: "test/client", keychain: keychain)
    #expect(try store.read() == nil)

    let add: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecUseKeychain: keychain,
                                kSecAttrService: KeychainTokenStore.legacyService, kSecAttrAccount: "test/client",
                                kSecValueData: Data("legacy-fixture".utf8)]
    try #require(SecItemAdd(add as CFDictionary, nil) == errSecSuccess)
    let migrated = try #require(try store.read())
    #expect(migrated.refreshToken == "legacy-fixture")
    #expect(try store.read()?.namespace == migrated.namespace)
    let rotated = StoredSession(namespace: migrated.namespace, refreshToken: "rotated")
    try store.rotate(rotated, replacing: migrated)
    #expect(throws: AccountError.signInRequired) { try store.remove(migrated) }
    #expect(try store.read()?.refreshToken == "rotated")
    let replacement = StoredSession(refreshToken: "replacement")
    try store.start(replacement)
    #expect(throws: AccountError.signInRequired) { try store.rotate(rotated, replacing: rotated) }
    #expect(throws: AccountError.signInRequired) { try store.remove(rotated) }
    #expect(try store.read()?.namespace == replacement.namespace)
    // A previous app version ran again while the modern session was active.
    try #require(SecItemAdd(add as CFDictionary, nil) == errSecSuccess)
    try store.remove(replacement)
    #expect(try store.read() == nil)
    #expect(throws: AccountError.signInRequired) { try store.rotate(replacement, replacing: replacement) }

    try store.start(replacement)
    let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecMatchSearchList: [keychain],
                                  kSecAttrAccount: "test/client"]
    let corrupt: [CFString: Any] = [kSecAttrGeneric: Data("broken-tag".utf8)]
    try #require(SecItemUpdate(query as CFDictionary, corrupt as CFDictionary) == errSecSuccess)
    #expect(throws: AccountError.keychain(errSecDecode)) { try store.read() }
    let recovered = StoredSession(refreshToken: "interactive-recovery")
    try store.start(recovered)
    #expect(try store.read()?.namespace == recovered.namespace)
}
