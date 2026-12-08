import Foundation

public struct CalendarEvent: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let subject: String
    public let start: Date
    public let end: Date
    public let isAllDay: Bool
    public let location: String?
    /// Exchange attendee response for the room, e.g. "notResponded", "accepted" or "declined".
    public let roomResponse: String?
    public let canRespond: Bool
    public let isCancelled: Bool
    /// The mailbox owner's response to the invitation.
    public let responseStatus: EventResponseStatus?
    public let organizer: String?
    public let guests: [String]
    public let notesPreview: String

    public init(id: String, subject: String, start: Date, end: Date, isAllDay: Bool = false,
                location: String? = nil, roomResponse: String? = nil, canRespond: Bool = false,
                isCancelled: Bool = false, responseStatus: EventResponseStatus? = nil,
                organizer: String? = nil, guests: [String] = [], notesPreview: String = "") {
        self.id = id
        self.subject = subject
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.location = location
        self.roomResponse = roomResponse
        self.canRespond = canRespond
        self.isCancelled = isCancelled
        self.responseStatus = responseStatus
        self.organizer = organizer
        self.guests = guests
        self.notesPreview = notesPreview
    }
}

public enum EventResponseStatus: String, Codable, Hashable, Sendable {
    case accepted, tentativelyAccepted, declined, notResponded, organizer
}

public struct MeetingDraft: Sendable {
    public let subject: String
    public let start: Date
    public let end: Date
    public let attendees: [String]
    public let roomEmail: String?
    public let notes: String
    /// Retain the same draft when retrying a create after an ambiguous network failure.
    public let transactionID: UUID

    public init(subject: String, start: Date, end: Date, attendees: [String] = [],
                roomEmail: String? = nil, notes: String = "", transactionID: UUID = UUID()) {
        self.subject = subject
        self.start = start
        self.end = end
        self.attendees = attendees
        self.roomEmail = roomEmail
        self.notes = notes
        self.transactionID = transactionID
    }
}

public enum MeetingResponse: String, Sendable {
    case accept
    case tentative = "tentativelyAccept"
    case decline
}

public enum RoomAvailability: Sendable, Equatable {
    case free, busy, unknown
}

public enum CalendarServiceError: Error, Equatable, LocalizedError {
    case invalidRange, missingSubject, invalidEmail, invalidEventID, invalidPage, unexpectedTimeZone

    public var errorDescription: String? {
        switch self {
        case .invalidRange: "Das Ende muss nach dem Beginn liegen."
        case .missingSubject: "Bitte einen Betreff für den Termin eingeben."
        case .invalidEmail: "Bitte gültige E-Mail-Adressen für Gäste und Raum eingeben."
        case .invalidEventID: "Die Terminkennung ist ungültig."
        case .invalidPage: "Die nächste Kalenderseite konnte nicht geladen werden."
        case .unexpectedTimeZone: "Der Kalender hat eine unerwartete Zeitzone geliefert."
        }
    }
}
