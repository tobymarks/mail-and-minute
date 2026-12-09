import Foundation
import Testing
import MailMinuteMail

struct GraphInboxDeltaTests {
    private let next = "https://graph.microsoft.com/v1.0/me/mailfolders('folder')/messages/delta?$skiptoken=A%2B%2F%3D"
    private let checkpoint = "https://graph.microsoft.com/v1.0/me/mailfolders/folder/messages/delta?$deltatoken=B%2B%2F%3D"
    private let full = #"""
        {"id":"one","subject":"Neu","from":{"emailAddress":{"name":"Mia","address":"mia@example.com"}},
         "receivedDateTime":"2026-03-29T01:03:00.1234567Z","isRead":false,"bodyPreview":"Ein Text","changeKey":"v1"}
        """#

    @Test func initialAndIncrementalPagesPreserveTheOpaqueLinksAndChangeOrder() async throws {
        let client = GraphMailClient { request in
            let url = try #require(request.url)
            let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
            let prefer = try #require(request.value(forHTTPHeaderField: "Prefer"))
            #expect(prefer.contains(#"IdType="ImmutableId""#))
            #expect(prefer.contains("odata.maxpagesize=50"))
            if url.absoluteString == next {
                return Data(#"{"value":[],"@odata.deltaLink":"\#(checkpoint)"}"#.utf8)
            }
            if url.absoluteString == checkpoint {
                return Data(#"{"value":[{"id":"one","@removed":{"reason":"deleted"}}],"@odata.deltaLink":"\#(checkpoint)"}"#.utf8)
            }
            #expect(parts.path == "/v1.0/me/mailFolders/inbox/messages/delta")
            let select = try #require(parts.queryItems?.first { $0.name == "$select" }?.value)
            #expect(Set(select.split(separator: ",")) == ["id","subject","from","receivedDateTime","isRead","bodyPreview","changeKey"])
            return Data(#"{"value":[\#(full),{"id":"one","@removed":{"reason":"changed"}},\#(full)],"@odata.nextLink":"\#(next)"}"#.utf8)
        }
        let first = try await client.inboxDelta()
        guard case .upsert(let summary) = first.changes.first else {
            Issue.record("Expected an inserted message")
            return
        }
        #expect(summary.changeKey == "v1")
        #expect(first.changes == [.upsert(summary), .remove("one"), .upsert(summary)])
        #expect(first.cursor == .next(try #require(URL(string: next))))
        let last = try await client.inboxDelta(from: first.cursor.url)
        #expect(last.changes.isEmpty)
        #expect(last.cursor == .delta(try #require(URL(string: checkpoint))))
        let incremental = try await client.inboxDelta(from: last.cursor.url)
        #expect(incremental.changes == [.remove("one")])
        #expect(incremental.cursor == last.cursor)
    }

    @Test func sparseUpdatesReadOnlyTheInboxSummaryAndHandleMovesDuringLookup() async throws {
        let client = GraphMailClient { request in
            let url = try #require(request.url)
            if url.path.hasSuffix("/delta") {
                let sparse = #"{"id":"one","subject":"partial","from":null,"receivedDateTime":"2026-01-01T00:00:00Z","isRead":true}"#
                return Data(#"{"value":[\#(sparse),{"id":"moved/+","isRead":true}],"@odata.deltaLink":"\#(checkpoint)"}"#.utf8)
            }
            let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
            #expect(parts.percentEncodedPath.hasPrefix("/v1.0/me/mailFolders/inbox/messages/"))
            let fields = try #require(parts.queryItems?.first { $0.name == "$select" }?.value)
            #expect(!fields.split(separator: ",").contains("body"))
            #expect(request.value(forHTTPHeaderField: "Prefer") == #"IdType="ImmutableId""#)
            if parts.percentEncodedPath.hasSuffix("/moved%2F%2B") { throw TransportError.notFound }
            return Data(full.utf8)
        }
        let page = try await client.inboxDelta(isMissingMessage: { ($0 as? TransportError) == .notFound })
        guard case .upsert(let summary) = page.changes.first else {
            Issue.record("Expected a complete message")
            return
        }
        #expect(summary.subject == "Neu" && summary.preview == "Ein Text" && summary.senderName == "Mia")
        #expect(page.changes.last == .remove("moved/+"))
    }

    @Test func explicitNullNullableFieldsDoNotTriggerAnExtraRead() async throws {
        let row = #"{"id":"one","subject":null,"from":null,"receivedDateTime":"2026-01-01T00:00:00Z","isRead":false,"bodyPreview":null}"#
        let client = GraphMailClient { request in
            #expect(request.url?.path.hasSuffix("/delta") == true)
            return Data(#"{"value":[\#(row)],"@odata.deltaLink":"\#(checkpoint)"}"#.utf8)
        }
        let page = try await client.inboxDelta()
        guard case .upsert(let summary) = page.changes.first else { Issue.record("Missing row"); return }
        #expect(summary.preview.isEmpty && summary.senderAddress.isEmpty && summary.subject.isEmpty)
        #expect(summary.changeKey == nil)
    }

    @Test func staleCursorErrorsReachTheCallerAndHydrationErrorsDoNotAdvanceIt() async throws {
        let stale = GraphMailClient { _ in throw TransportError.stale }
        await #expect(throws: TransportError.stale) {
            try await stale.inboxDelta(from: URL(string: checkpoint))
        }
        #expect(GraphMailClient.requiresInboxDeltaReset(status: 410, code: nil))
        #expect(GraphMailClient.requiresInboxDeltaReset(status: 400, code: "SyncStateNotFound"))
        #expect(!GraphMailClient.requiresInboxDeltaReset(status: 403, code: "ErrorAccessDenied"))
        #expect(!GraphMailClient.requiresInboxDeltaReset(status: 500, code: "SyncStateNotFound"))

        let outage = GraphMailClient { request in
            if request.url?.path.hasSuffix("/delta") == true {
                return Data(#"{"value":[{"id":"one","isRead":true}],"@odata.deltaLink":"\#(checkpoint)"}"#.utf8)
            }
            throw TransportError.stale
        }
        do {
            _ = try await outage.inboxDelta()
            Issue.record("A failed lookup cannot produce a checkpoint")
        } catch InboxDeltaError.summaryUnavailable(let error) {
            #expect((error as? TransportError) == .stale)
        }
    }

    @Test func refusesInvalidAndAmbiguousLinks() async throws {
        let uncalled = GraphMailClient { _ in Issue.record("Unexpected transport call"); return Data() }
        for raw in [checkpoint.replacingOccurrences(of: "graph.microsoft.com", with: "example.com"),
                    "https://graph.microsoft.com/v1.0/me/messages/delta?$deltatoken=x",
                    "https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages/delta"] {
            let url = try #require(URL(string: raw))
            do {
                _ = try await uncalled.inboxDelta(from: url)
                Issue.record("Expected invalid cursor")
            } catch InboxDeltaError.invalidCursor {}
        }
        for links in ["", #","@odata.nextLink":"\#(next)","@odata.deltaLink":"\#(checkpoint)""#,
                      #","@odata.deltaLink":"https://example.org/v1.0/me/messages/delta?$deltatoken=x""#] {
            let client = GraphMailClient { _ in Data(#"{"value":[]\#(links)}"#.utf8) }
            do {
                _ = try await client.inboxDelta()
                Issue.record("Expected invalid page")
            } catch InboxDeltaError.invalidPage {}
        }
    }

    @Test func cancellationBetweenDeltaAndSparseLookupStopsThePage() async throws {
        let client = GraphMailClient { request in
            #expect(request.url?.path.hasSuffix("/delta") == true)
            withUnsafeCurrentTask { $0?.cancel() }
            return Data(#"{"value":[{"id":"one"}],"@odata.deltaLink":"\#(checkpoint)"}"#.utf8)
        }
        let sync = Task { try await client.inboxDelta() }
        await #expect(throws: CancellationError.self) { try await sync.value }
    }

    private enum TransportError: Error, Equatable { case stale, notFound }
}
