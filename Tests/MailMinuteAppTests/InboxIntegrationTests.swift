import Foundation
import MailMinuteAccount
import MailMinuteMail
import MailMinuteStore
import Testing
@testable import MailMinuteApp

@MainActor
struct InboxIntegrationTests {
    private static let endpoint = "https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages/delta"
    private static let sample = #"{"id":"a","subject":"Meeting","from":{"emailAddress":{"address":"team@example.org"}},"receivedDateTime":"2026-03-01T10:00:00Z","isRead":false,"bodyPreview":"Agenda","changeKey":"v1"}"#

    private func localDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    @Test func warmInboxAndBodySearchWorkOfflineAfterRelaunch() async throws {
        let directory = localDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let namespace = UUID()
        let delta = Self.endpoint + "?$deltatoken=one"
        let first = Data(#"{"value":[\#(Self.sample)],"@odata.deltaLink":"\#(delta)"}"#.utf8)
        let body = Data(#"{"id":"a","subject":"Meeting","from":{"emailAddress":{"address":"team@example.org"}},"receivedDateTime":"2026-03-01T10:00:00Z","isRead":false,"bodyPreview":"Agenda","changeKey":"v1","body":{"contentType":"text","content":"Nordwestpassage"}} "#.utf8)
        do {
            let store = try MailStore(namespace: namespace, baseDirectory: directory)
            let live = Inbox(store: store, client: GraphMailClient { request in
                request.url?.path.hasSuffix("/messages/a") == true ? body : first
            })
            await live.refresh()
            #expect(live.selection == "a")
            try await live.read("a")
            #expect(live.detail?.body == "Nordwestpassage")
        }
        let store = try MailStore(namespace: namespace, baseDirectory: directory)
        let offline = Inbox(store: store, client: GraphMailClient { request in
            #expect(request.url?.absoluteString == delta)
            throw URLError(.notConnectedToInternet)
        })
        await offline.refresh()
        #expect(offline.syncError != nil)
        #expect(offline.messages.map(\.id) == ["a"])
        offline.query = "nordwest"
        await offline.refreshList()
        try await offline.read("a")
        #expect(offline.detail?.body == "Nordwestpassage")
        offline.retire()
        try await offline.purge()
        let empty = try MailStore(namespace: namespace, baseDirectory: directory)
        #expect(try await empty.list().isEmpty)
        #expect(try await empty.cursor() == nil)
    }

    @Test func cachedPagesStayUsableDuringAnOutstandingRequest() async throws {
        let directory = localDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try MailStore(namespace: UUID(), baseDirectory: directory)
        let previous = URL(string: Self.endpoint + "?$deltatoken=previous")!
        let changes: [InboxDeltaChange] = (0..<105).map { index in
            .upsert(MailSummary(id: String(index), subject: "Workshop \(index)", senderName: "", senderAddress: "",
                                receivedAt: Date(timeIntervalSince1970: Double(index)), preview: "", isRead: true))
        }
        try await store.apply(InboxDeltaPage(changes: changes, cursor: .delta(previous)), expected: nil)
        let (arrivals, arrived) = AsyncStream<Void>.makeStream()
        let (replies, reply) = AsyncStream<Void>.makeStream()
        let inbox = Inbox(store: store, client: GraphMailClient { _ in
            arrived.yield()
            arrived.finish()
            for await _ in replies { break }
            throw URLError(.notConnectedToInternet)
        })
        let pending = Task { await inbox.refresh() }
        for await _ in arrivals { break }
        #expect(inbox.syncing && inbox.messages.count == 50)
        #expect(inbox.selection == "104")
        await inbox.showMore()
        await inbox.showMore()
        #expect(inbox.messages.count == 105)
        #expect(Set(inbox.messages.map(\.id)).count == 105)
        #expect(!inbox.hasMore)
        inbox.query = "workshop 104"
        await inbox.refreshList()
        #expect(inbox.messages.map(\.id) == ["104"])
        reply.finish()
        await pending.value
        #expect(inbox.syncError != nil)
        #expect(try await store.cursor() == previous)
    }

    @Test func interruptedResetPreservesOldMailAndResumesAtStoredNextPage() async throws {
        let directory = localDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let namespace = UUID()
        let store = try MailStore(namespace: namespace, baseDirectory: directory)
        let expired = URL(string: Self.endpoint + "?$deltatoken=expired")!
        let next = Self.endpoint + "?$skiptoken=two"
        let final = Self.endpoint + "?$deltatoken=new"
        let old = MailSummary(id: "old", subject: "Previous snapshot", senderName: "", senderAddress: "",
                              receivedAt: Date(), preview: "", isRead: true)
        try await store.apply(InboxDeltaPage(changes: [.upsert(old)], cursor: .delta(expired)), expected: nil)
        let first = Data(#"{"value":[\#(Self.sample)],"@odata.nextLink":"\#(next)"}"#.utf8)
        let client = GraphMailClient { request in
            switch request.url?.absoluteString {
            case expired.absoluteString: throw AccountError.graph(410, "SyncStateNotFound")
            case next: throw URLError(.timedOut)
            default: return first
            }
        }
        let inbox = Inbox(store: store, client: client)
        await inbox.refresh()
        #expect(Set(inbox.messages.map(\.id)) == ["old", "a"])
        #expect(try await store.cursor()?.absoluteString == next)
        let restarted = Inbox(store: try MailStore(namespace: namespace, baseDirectory: directory),
                              client: GraphMailClient { request in
            #expect(request.url?.absoluteString == next)
            return Data(#"{"value":[],"@odata.deltaLink":"\#(final)"}"#.utf8)
        })
        await restarted.refresh()
        #expect(restarted.syncError == nil)
        #expect(restarted.messages.map(\.id) == ["a"])
        #expect(try await store.cursor()?.absoluteString == final)
    }
}
