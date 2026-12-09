import Foundation

public struct MailSummary: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let subject: String
    public let senderName: String
    public let senderAddress: String
    public let receivedAt: Date
    public let preview: String
    public let isRead: Bool

    public init(
        id: String, subject: String, senderName: String, senderAddress: String,
        receivedAt: Date, preview: String, isRead: Bool
    ) {
        self.id = id
        self.subject = subject
        self.senderName = senderName
        self.senderAddress = senderAddress
        self.receivedAt = receivedAt
        self.preview = preview
        self.isRead = isRead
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
