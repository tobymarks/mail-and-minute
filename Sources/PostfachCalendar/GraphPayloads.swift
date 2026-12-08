import Foundation

struct EventPage: Decodable {
    let value: [EventRecord]
    let nextLink: URL?

    enum CodingKeys: String, CodingKey {
        case value
        case nextLink = "@odata.nextLink"
    }
}

struct GraphTime: Codable {
    let dateTime: String
    let timeZone: String

    init(_ date: Date) {
        // Graph dateTimeTimeZone carries the offset separately from the wall-clock string.
        dateTime = String(date.ISO8601Format().dropLast())
        timeZone = "UTC"
    }

    func instant(allDayIn displayTimeZone: TimeZone? = nil) throws -> Date {
        if let displayTimeZone {
            // Exchange represents an all-day span as calendar dates with an exclusive midnight end.
            // Project each boundary independently: a day at a DST transition can have 23 or 25 hours.
            let date = String(dateTime.prefix(10))
            let day = Date.ISO8601FormatStyle(timeZone: displayTimeZone).year().month().day()
            return try day.parse(date)
        }
        guard ["UTC", "Etc/UTC", "GMT"].contains(timeZone) else { throw CalendarServiceError.unexpectedTimeZone }
        let utc = dateTime.hasSuffix("Z") ? dateTime : dateTime + "Z"
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: utc.contains("."))
        return try style.parse(utc)
    }
}

struct EventRecord: Decodable {
    let id: String
    let subject: String?
    let start: GraphTime
    let end: GraphTime
    let isAllDay: Bool?
    let isOrganizer: Bool?
    let isCancelled: Bool?
    let location: Location?
    let attendees: [AttendeeRecord]?
    let responseStatus: ResponseStatus?
    let organizer: Organizer?
    let bodyPreview: String?

    func event(in displayTimeZone: TimeZone) throws -> CalendarEvent {
        let resources = attendees?.filter { $0.type == "resource" } ?? []
        let room: AttendeeRecord?
        if let roomAddress = location?.locationEmailAddress {
            room = resources.first { $0.emailAddress?.address?.caseInsensitiveCompare(roomAddress) == .orderedSame }
        } else {
            room = resources.count == 1 ? resources.first : nil
        }
        let cancelled = isCancelled ?? false
        let allDayZone = isAllDay == true ? displayTimeZone : nil
        let rawStatus = responseStatus?.response
        let ownStatus = rawStatus == "none" ? EventResponseStatus.notResponded : rawStatus.flatMap(EventResponseStatus.init(rawValue:))
        let isAttendee = isOrganizer == false && ownStatus != .organizer
        let hasInvitation = !(attendees ?? []).isEmpty || (rawStatus != nil && rawStatus != "none" && ownStatus != nil)
        return try CalendarEvent(
            id: id, subject: subject ?? "", start: start.instant(allDayIn: allDayZone), end: end.instant(allDayIn: allDayZone),
            isAllDay: isAllDay ?? false, location: location?.displayName,
            roomResponse: room.map { $0.status?.response ?? "notResponded" },
            canRespond: isAttendee && !cancelled && hasInvitation,
            isCancelled: cancelled, responseStatus: ownStatus,
            organizer: organizer?.emailAddress?.displayName,
            guests: (attendees ?? []).filter { $0.type != "resource" }.compactMap { $0.emailAddress?.displayName },
            notesPreview: bodyPreview ?? ""
        )
    }

    struct Organizer: Decodable {
        let emailAddress: EmailAddress?
    }

    struct AttendeeRecord: Decodable {
        let type: String?
        let emailAddress: EmailAddress?
        let status: ResponseStatus?
    }

    struct ResponseStatus: Decodable {
        let response: String?
    }
}

struct Location: Codable {
    let displayName: String?
    let locationEmailAddress: String?
}

struct EmailAddress: Codable {
    let address: String?
    let name: String?

    init(address: String) {
        self.address = address
        self.name = nil
    }

    var displayName: String? {
        if let name, !name.isEmpty { return name }
        return address
    }
}

func mailboxAddress(_ raw: String) throws -> String {
    let email = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let pieces = email.split(separator: "@", omittingEmptySubsequences: false)
    guard pieces.count == 2, !pieces[0].isEmpty, !pieces[1].isEmpty,
          email.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
          !email.contains(","), !email.contains(";") else { throw CalendarServiceError.invalidEmail }
    return email
}

struct EventCreation: Encodable {
    let subject: String
    let start: GraphTime
    let end: GraphTime
    let attendees: [Attendee]
    let location: Location?
    let body: Body
    let transactionId: String

    init(_ draft: MeetingDraft) throws {
        subject = draft.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !subject.isEmpty else { throw CalendarServiceError.missingSubject }
        guard draft.start < draft.end else { throw CalendarServiceError.invalidRange }
        start = GraphTime(draft.start)
        end = GraphTime(draft.end)
        body = Body(content: draft.notes)
        transactionId = draft.transactionID.uuidString
        let room = try draft.roomEmail.map(mailboxAddress)
        var seen = Set<String>()
        var recipients = [Attendee]()
        for raw in draft.attendees {
            let address = try mailboxAddress(raw)
            let key = address.lowercased()
            if key != room?.lowercased(), seen.insert(key).inserted {
                recipients.append(Attendee(emailAddress: EmailAddress(address: address), type: "required"))
            }
        }
        if let room {
            recipients.append(Attendee(emailAddress: EmailAddress(address: room), type: "resource"))
            location = Location(displayName: room, locationEmailAddress: room)
        } else {
            location = nil
        }
        attendees = recipients
    }

    struct Body: Encodable {
        let contentType = "text"
        let content: String
    }

    struct Attendee: Encodable {
        let emailAddress: EmailAddress
        let type: String
    }
}

struct ScheduleQuery: Encodable {
    let schedules: [String]
    let startTime: GraphTime
    let endTime: GraphTime
    let availabilityViewInterval = 5
}

struct SchedulePage: Decodable {
    let value: [Schedule]

    struct Schedule: Decodable {
        let scheduleId: String
        let availabilityView: String?
        let error: ServiceError?
    }

    struct ServiceError: Decodable {}
}
