import Foundation
import Testing
import MailMinuteMail

struct GraphMailClientTests {
    // Both Graph timestamp precisions occur in real mailboxes.
    private static let inbox = #"""
        {
          "@odata.nextLink": "https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages?$skiptoken=A%2B%2F%3D",
          "value": [
            {"id":"one","subject":"Räume","from":{"emailAddress":{"name":"Mia","address":"mia@example.com"}},
             "receivedDateTime":"2026-03-29T01:03:00.1234567Z","isRead":false,"bodyPreview":"Ein freier Raum"},
            {"id":"two","subject":null,"from":null,"receivedDateTime":"2026-03-29T01:03:00Z","isRead":true}
          ]
        }
        """#

    @Test func inboxLoadsOnlySummariesAndPreservesTheGraphContinuation() async throws {
        let client = GraphMailClient { request in
            let url = try #require(request.url)
            let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
            #expect(parts.host == "graph.microsoft.com")
            #expect(parts.path == "/v1.0/me/mailFolders/inbox/messages")
            #expect(request.value(forHTTPHeaderField: "Prefer") == #"IdType="ImmutableId""#)
            if url.absoluteString.contains("$skiptoken") {
                #expect(url.absoluteString.hasSuffix("?$skiptoken=A%2B%2F%3D"))
                return Data(#"{"value":[]}"#.utf8)
            }
            let items = parts.queryItems ?? []
            #expect(items.contains(URLQueryItem(name: "$orderby", value: "receivedDateTime desc")))
            let selected = try #require(items.first { $0.name == "$select" }?.value)
            #expect(!selected.split(separator: ",").contains("body"))
            return Data(Self.inbox.utf8)
        }
        let first = try await client.inbox()
        #expect(first.messages.map(\.id) == ["one", "two"])
        #expect(first.messages[0].senderName == "Mia")
        #expect(first.messages[0].receivedAt > first.messages[1].receivedAt)
        #expect(first.messages[1].senderName.isEmpty)
        let next = try #require(first.nextLink)
        let last = try await client.inbox(nextLink: next)
        #expect(last.messages.isEmpty)
        #expect(last.nextLink == nil)
    }

    @Test func pageAddressIsCheckedBeforeAuthorizingTheRequest() async throws {
        let client = GraphMailClient { _ in
            Issue.record("Unexpected transport call")
            return Data()
        }
        for value in [
            "https://other.example/v1.0/me/messages", "http://graph.microsoft.com/v1.0/me/messages",
            "https://user@graph.microsoft.com/v1.0/me/messages", "https://graph.microsoft.com:9090/v1.0/me/messages"
        ] {
            let url = try #require(URL(string: value))
            await #expect(throws: (any Error).self) { try await client.inbox(nextLink: url) }
        }
    }

    @Test func messageUsesOpaqueIDAndRequestsTextAndReplyRecipients() async throws {
        let client = GraphMailClient { request in
            let url = try #require(request.url)
            let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
            #expect(parts.percentEncodedPath == "/v1.0/me/messages/A%2FB%2BC%3D%23")
            #expect(request.value(forHTTPHeaderField: "Prefer")?.contains(#"outlook.body-content-type="text""#) == true)
            return Data(#"""
                {"id":"A/B+C=#","subject":"Einladung","from":{"emailAddress":{"address":"team@example.com"}},
                 "receivedDateTime":"2026-04-01T10:00:00Z","isRead":true,
                 "body":{"contentType":"text","content":"Hallo\nTeam"},
                 "toRecipients":[{"emailAddress":{"address":"me@example.com"}}],
                 "replyTo":[{"emailAddress":{"address":"list@example.com"}}]}
                """#.utf8)
        }
        let message = try await client.message(id: "A/B+C=#")
        #expect(message.summary.senderName == "team@example.com")
        #expect(message.body == "Hallo\nTeam")
        #expect(message.recipients == ["me@example.com"])
        #expect(message.replyRecipients == ["list@example.com"])
    }

    @Test func sendAndReplyUseSeparateGraphActionsWithAnEmptySuccessResponse() async throws {
        let client = GraphMailClient { request in
            let url = try #require(request.url)
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let body = try #require(request.httpBody)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            if url.path.hasSuffix("/reply") {
                #expect(url.path == "/v1.0/me/messages/original/reply")
                #expect(json as? [String: String] == ["comment": "Meine Antwort"])
            } else {
                #expect(url.path == "/v1.0/me/sendMail")
                let message = try #require(json["message"] as? [String: Any])
                #expect(message["subject"] as? String == "Besprechung")
                #expect(message["body"] as? [String: String] == ["content": "Ein Text", "contentType": "Text"])
                let to = try #require(message["toRecipients"] as? [[String: [String: String]]])
                #expect(to.compactMap { $0["emailAddress"]?["address"] } == ["first@example.com", "second@example.com"])
            }
            return Data()
        }
        try await client.send(to: [" first@example.com ", "second@example.com"], subject: "Besprechung", body: "Ein Text")
        try await client.reply(to: "original", body: "Meine Antwort")
    }

    @Test func malformedRecipientsAndMessageIdentifiersDoNotReachTheTransport() async {
        let client = GraphMailClient { _ in
            Issue.record("Unexpected transport call")
            return Data()
        }
        await #expect(throws: (any Error).self) { try await client.send(to: [], subject: "", body: "") }
        await #expect(throws: (any Error).self) { try await client.send(to: ["a@b@c"], subject: "", body: "") }
        await #expect(throws: (any Error).self) { try await client.reply(to: "..", body: "") }
    }
}
