import Foundation

/// The transport supplies authorization and throws for unsuccessful HTTP responses.
public struct GraphMailClient: Sendable {
    let transport: @Sendable (URLRequest) async throws -> Data
    static let base = URL(string: "https://graph.microsoft.com/v1.0/me")!
    static let summaryFields = "id,subject,from,receivedDateTime,bodyPreview,isRead,changeKey"
    static let immutableID = #"IdType="ImmutableId""#

    public init(transport: @escaping @Sendable (URLRequest) async throws -> Data) {
        self.transport = transport
    }

    public func inbox(nextLink: URL? = nil) async throws -> MailPage {
        let url: URL
        if let nextLink {
            url = try validatedPageURL(nextLink)
        } else {
            url = Self.base.appendingPathComponent("mailFolders/inbox/messages").appending(queryItems: [
                URLQueryItem(name: "$select", value: Self.summaryFields),
                URLQueryItem(name: "$orderby", value: "receivedDateTime desc"),
                URLQueryItem(name: "$top", value: "50")
            ])
        }
        var request = URLRequest(url: url)
        request.setValue(Self.immutableID, forHTTPHeaderField: "Prefer")
        let result = try await Self.decoder().decode(GraphInboxPage.self, from: transport(request))
        let continuation = try result.nextLink.map(validatedPageURL)
        return MailPage(messages: result.value.map(\.summary), nextLink: continuation)
    }

    public func message(id: String) async throws -> MailDetail {
        let url = try messageURL(id).appending(queryItems: [
            URLQueryItem(name: "$select", value: Self.summaryFields + ",body,toRecipients,replyTo")
        ])
        var request = URLRequest(url: url)
        request.setValue(Self.immutableID + #", outlook.body-content-type="text""#, forHTTPHeaderField: "Prefer")
        let result = try await Self.decoder().decode(GraphMessage.self, from: transport(request))
        let replyTo = result.replyTo?.compactMap(\.emailAddress.address) ?? []
        return MailDetail(
            summary: result.summary,
            body: result.body?.content ?? "",
            recipients: result.toRecipients?.compactMap(\.emailAddress.address) ?? [],
            replyRecipients: replyTo.isEmpty ? nil : replyTo
        )
    }

    /// Returns once Microsoft Graph accepts the send request.
    public func send(to addresses: [String], subject: String, body: String) async throws {
        guard !addresses.isEmpty else { throw MailClientError.invalidRecipient }
        let recipients = try addresses.map { raw in
            let address = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = address.split(separator: "@", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }),
                  address.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
                throw MailClientError.invalidRecipient
            }
            return Recipient(emailAddress: EmailAddress(name: nil, address: address))
        }
        let message = OutgoingMessage(
            subject: subject, body: MessageBody(contentType: "Text", content: body), toRecipients: recipients
        )
        try await post(["message": message], to: Self.base.appendingPathComponent("sendMail"))
    }

    public func reply(to id: String, body: String) async throws {
        let url = try messageURL(id).appendingPathComponent("reply")
        try await post(["comment": body], to: url)
    }

    private func post(_ payload: some Encodable, to url: URL) async throws {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.immutableID, forHTTPHeaderField: "Prefer")
        request.httpBody = try JSONEncoder().encode(payload)
        _ = try await transport(request)
    }

    func messageURL(_ id: String, inboxOnly: Bool = false) throws -> URL {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
        guard !id.isEmpty, id != ".", id != "..",
              let encoded = id.addingPercentEncoding(withAllowedCharacters: allowed),
              var parts = URLComponents(url: Self.base, resolvingAgainstBaseURL: false) else {
            throw MailClientError.invalidMessageID
        }
        parts.percentEncodedPath += (inboxOnly ? "/mailFolders/inbox/messages/" : "/messages/") + encoded
        guard let url = parts.url else { throw MailClientError.invalidMessageID }
        return url
    }

    // The paging token is opaque. Preserve its encoding and validate the origin before authorizing a request.
    func validatedPageURL(_ url: URL) throws -> URL {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.host?.lowercased() == "graph.microsoft.com",
              parts.port == nil || parts.port == 443, parts.user == nil, parts.password == nil,
              parts.fragment == nil, parts.percentEncodedPath.hasPrefix("/v1.0/") else {
            throw MailClientError.invalidPage
        }
        return url
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value) {
                return date
            }
            return try Date.ISO8601FormatStyle().parse(value)
        }
        return decoder
    }
}

private enum MailClientError: LocalizedError {
    case invalidPage, invalidMessageID, invalidRecipient

    var errorDescription: String? {
        switch self {
        case .invalidPage: "Die nächste Seite des Posteingangs hat eine ungültige Adresse."
        case .invalidMessageID: "Die Nachrichten-ID ist ungültig."
        case .invalidRecipient: "Gib für jeden Empfänger eine gültige E-Mail-Adresse ein."
        }
    }
}

private struct GraphInboxPage: Decodable {
    let value: [GraphMessage]
    let nextLink: URL?

    enum CodingKeys: String, CodingKey {
        case value
        case nextLink = "@odata.nextLink"
    }
}

struct GraphMessage: Decodable {
    let id: String
    let subject: String?
    fileprivate let from: Recipient?
    let receivedDateTime: Date
    let isRead: Bool
    let bodyPreview: String?
    let changeKey: String?
    fileprivate let body: MessageBody?
    fileprivate let toRecipients: [Recipient]?
    fileprivate let replyTo: [Recipient]?

    var summary: MailSummary {
        let sender = from?.emailAddress
        return MailSummary(
            id: id, subject: subject ?? "", senderName: sender?.name ?? sender?.address ?? "",
            senderAddress: sender?.address ?? "", receivedAt: receivedDateTime,
            preview: bodyPreview ?? "", isRead: isRead, changeKey: changeKey
        )
    }
}

private struct Recipient: Codable {
    let emailAddress: EmailAddress
}

private struct EmailAddress: Codable {
    let name: String?
    let address: String?
}

private struct MessageBody: Codable {
    let contentType: String
    let content: String
}

private struct OutgoingMessage: Encodable {
    let subject: String
    let body: MessageBody
    let toRecipients: [Recipient]
}
