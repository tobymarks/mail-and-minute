import Foundation

public struct MailSummary: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let subject: String
    public let senderName: String
    public let senderAddress: String
    public let receivedAt: Date
    public let preview: String
    public let isRead: Bool
    /// Opaque Exchange version. Compare only nonempty keys for the same immutable message ID.
    public let changeKey: String?

    public init(
        id: String, subject: String, senderName: String, senderAddress: String,
        receivedAt: Date, preview: String, isRead: Bool, changeKey: String? = nil
    ) {
        self.id = id
        self.subject = subject
        self.senderName = senderName
        self.senderAddress = senderAddress
        self.receivedAt = receivedAt
        self.preview = preview
        self.isRead = isRead
        self.changeKey = changeKey
    }
}

public enum InboxDeltaChange: Sendable, Equatable {
    case upsert(MailSummary)
    case remove(String)
}

public enum InboxDeltaCursor: Sendable, Equatable {
    case next(URL)
    case delta(URL)

    public var url: URL {
        switch self {
        case .next(let url), .delta(let url): url
        }
    }
}

public struct InboxDeltaPage: Sendable, Equatable {
    /// Apply these in response order together with the cursor in a single transaction.
    public let changes: [InboxDeltaChange]
    public let cursor: InboxDeltaCursor

    public init(changes: [InboxDeltaChange], cursor: InboxDeltaCursor) {
        self.changes = changes
        self.cursor = cursor
    }
}

public enum InboxDeltaError: LocalizedError {
    case invalidCursor
    case invalidPage
    case summaryUnavailable(any Error)

    public var errorDescription: String? {
        switch self {
        case .invalidCursor: "Der gespeicherte Synchronisierungsstand ist ungültig."
        case .invalidPage: "Microsoft hat eine ungültige Synchronisierungsseite geliefert."
        case .summaryUnavailable(let error): error.localizedDescription
        }
    }
}

public struct MailDetail: Hashable, Codable, Sendable {
    public let summary: MailSummary
    public let body: String
    public let recipients: [String]
    public let replyRecipients: [String]

    public init(summary: MailSummary, body: String, recipients: [String], replyRecipients: [String]? = nil) {
        self.summary = summary
        self.body = body
        self.recipients = recipients
        self.replyRecipients = replyRecipients ?? (summary.senderAddress.isEmpty ? [] : [summary.senderAddress])
    }
}

public struct MailPage: Sendable {
    public let messages: [MailSummary]
    public let nextLink: URL?

    public init(messages: [MailSummary], nextLink: URL?) {
        self.messages = messages
        self.nextLink = nextLink
    }
}
