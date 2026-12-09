import Foundation
import MailMinuteMail
import MailMinuteStore
import Testing

struct MailStoreTests {
    private let namespace = UUID()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let first = URL(string: "https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages/delta?$deltatoken=first")!
    private let next = URL(string: "https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages/delta?$skiptoken=one%2Btwo%2F")!
    private let last = URL(string: "https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages/delta?$deltatoken=last")!

    private func open(_ alternate: UUID? = nil) throws -> MailStore {
        try MailStore(namespace: alternate ?? namespace, baseDirectory: root)
    }

    private func summary(_ id: String, _ subject: String = "Status", at time: TimeInterval = 100,
                         key: String? = "v1") -> MailSummary {
        MailSummary(id: id, subject: subject, senderName: "Jane Beispiel", senderAddress: "jane@example.org",
                    receivedAt: Date(timeIntervalSinceReferenceDate: time), preview: "Kurzer Überblick",
                    isRead: false, changeKey: key)
    }

    private func saveBody(_ body: String, for message: MailSummary, in store: MailStore) async throws -> MailDetail {
        let detail = MailDetail(summary: message, body: body, recipients: ["list@example.org"],
                                replyRecipients: ["reply@example.org"])
        let state = try await store.detailState(id: message.id)
        let revision = try #require(state?.revision)
        let saved = try await store.save(detail: detail, ifRevision: revision)
        #expect(saved)
        return detail
    }

    @Test func firstPagesAreVisibleAndResumedAfterRelaunch() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let message = summary("b", "Neu")
        let detail: MailDetail
        do {
            let store = try open()
            try await store.apply(InboxDeltaPage(changes: [.upsert(message)], cursor: .next(next)), expected: nil)
            #expect(try await store.list() == [message])
            detail = try await saveBody("Ein\u{0}schönes Ergebnis", for: message, in: store)
        }
        let restored = try open()
        #expect(try await restored.cursor()?.absoluteString == next.absoluteString)
        #expect(try await restored.detailState(id: "b")?.detail == detail)
        try await restored.apply(InboxDeltaPage(changes: [.upsert(summary("a"))], cursor: .delta(last)), expected: next)
        #expect(try await restored.list(limit: 1).map(\.id) == ["a"])
        #expect(try await restored.list(limit: 1, offset: 1).map(\.id) == ["b"])
        #expect(try await restored.cursor() == last)
    }

    @Test func localSearchUsesMetadataAndOnlyAvailableBodies() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try open()
        let mail = summary("f", "Räumliche Planung")
        try await store.apply(InboxDeltaPage(changes: [.upsert(mail)], cursor: .delta(first)), expected: nil)
        for query in ["raum plan", "überb", "jane@example", "beispi"] {
            #expect(try await store.list(query: query) == [mail])
        }
        #expect(try await store.list(query: "ergebnis").isEmpty)
        _ = try await saveBody("Interne Besprechungsergebnisse", for: mail, in: store)
        #expect(try await store.list(query: "plan besprech") == [mail])
        #expect(try await store.list(query: "\" OR 1=1 --").isEmpty)
        #expect(try await store.list(query: "***").isEmpty)
    }

    @Test func fullResyncKeepsExistingSnapshotUntilFinalPage() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let keep = summary("keep")
        let old = summary("removed")
        let fresh = summary("new")
        let detail: MailDetail
        do {
            let store = try open()
            try await store.apply(InboxDeltaPage(changes: [.upsert(old), .upsert(keep)], cursor: .delta(first)), expected: nil)
            detail = try await saveBody("Offline", for: keep, in: store)
            try await store.reset(expected: first)
            try await store.apply(InboxDeltaPage(changes: [.upsert(keep)], cursor: .next(next)), expected: nil)
            #expect(try await store.list() == [keep, old])
        }
        let store = try open()
        #expect(try await store.cursor() == next)
        try await store.apply(InboxDeltaPage(changes: [.upsert(fresh)], cursor: .delta(last)), expected: next)
        #expect(try await store.list() == [keep, fresh])
        #expect(try await store.detailState(id: keep.id)?.detail == detail)
        #expect(try await store.detailState(id: old.id) == nil)
    }

    @Test func changedOrUnversionedMessagesInvalidateBodiesAndIndex() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try open()
        let mail = summary("f")
        let unversioned = summary("unknown", key: nil)
        try await store.apply(InboxDeltaPage(changes: [.upsert(mail), .upsert(unversioned)], cursor: .delta(first)), expected: nil)
        let oldDetail = try await saveBody("Zeitkapsel", for: mail, in: store)
        _ = try await saveBody("Zeitkapsel", for: unversioned, in: store)
        let previous = try await store.detailState(id: mail.id)
        let revision = try #require(previous?.revision)

        let changed = summary("f", "Neu", key: "v2")
        try await store.apply(InboxDeltaPage(changes: [.upsert(changed), .upsert(unversioned)], cursor: .delta(last)), expected: first)
        #expect(try await store.detailState(id: mail.id)?.detail == nil)
        #expect(try await store.detailState(id: unversioned.id)?.detail == nil)
        #expect(try await store.list(query: "Zeitkapsel").isEmpty)
        #expect(try await store.save(detail: oldDetail, ifRevision: revision) == false)
        #expect(try await store.list(query: "neu") == [changed])
    }

    @Test func staleResponsesAndCancelledPagesCannotAdvanceCursorOrReviveMail() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try open()
        let mail = summary("old"), new = summary("new")
        try await store.apply(InboxDeltaPage(changes: [.upsert(mail)], cursor: .delta(first)), expected: nil)
        let detail = try await saveBody("Archivstichwort", for: mail, in: store)
        let state = try await store.detailState(id: mail.id)
        let revision = try #require(state?.revision)
        let patch = InboxDeltaPage(changes: [.remove(mail.id), .upsert(new)], cursor: .delta(last))
        await #expect(throws: MailStoreError.cursorChanged) { try await store.apply(patch, expected: next) }
        await #expect(throws: MailStoreError.cursorChanged) { try await store.reset(expected: next) }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await store.apply(patch, expected: first)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try await store.list() == [mail])
        #expect(try await store.cursor() == first)
        try await store.apply(patch, expected: first)
        #expect(try await store.list(query: "Archivstichwort").isEmpty)
        #expect(try await store.save(detail: detail, ifRevision: revision) == false)
        #expect(try await store.list() == [new])
    }

    @Test func databaseAndNamespaceRejectSymlinksAndUsePrivatePermissions() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let folder = root.appendingPathComponent(namespace.uuidString.lowercased())
        let file = folder.appendingPathComponent("inbox.sqlite")
        let alternate = UUID()
        let otherFolder = root.appendingPathComponent(alternate.uuidString.lowercased())
        let store = try open()
        let folderPermissions = try fm.attributesOfItem(atPath: folder.path)[.posixPermissions] as? NSNumber
        let filePermissions = try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        #expect(folderPermissions?.intValue == 0o700)
        #expect(filePermissions?.intValue == 0o600)
        #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)

        try fm.createSymbolicLink(at: otherFolder, withDestinationURL: folder)
        #expect(throws: (any Error).self) { try open(alternate) }
        try fm.removeItem(at: otherFolder)
        try fm.createDirectory(at: otherFolder, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: otherFolder.appendingPathComponent("inbox.sqlite"), withDestinationURL: file)
        #expect(throws: (any Error).self) { try open(alternate) }
        #expect(try await store.cursor() == nil)
    }

    @Test func signOutPurgesOnlyTheSelectedNamespaceAndClosesItsHandle() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let alternate = UUID()
        let a = try open(), b = try open(alternate)
        let mailA = summary("same", "Konto A"), mailB = summary("same", "Konto B")
        try await a.apply(InboxDeltaPage(changes: [.upsert(mailA)], cursor: .delta(first)), expected: nil)
        try await b.apply(InboxDeltaPage(changes: [.upsert(mailB)], cursor: .delta(last)), expected: nil)
        #expect(try await a.list() == [mailA])
        try await a.purge()
        await #expect(throws: MailStoreError.closed) { try await a.list() }
        try MailStore.purge(namespace: namespace, baseDirectory: root)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(remaining == [alternate.uuidString.lowercased()])
        #expect(try await b.list() == [mailB])
        #expect(try await b.cursor() == last)
    }
}
