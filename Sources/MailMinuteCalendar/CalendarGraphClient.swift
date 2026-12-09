import Foundation

/// The caller supplies an authenticated transport that throws for unsuccessful HTTP responses.
public struct CalendarGraphClient: Sendable {
    private static let graph = URL(string: "https://graph.microsoft.com/v1.0/me")!
    private let send: @Sendable (URLRequest) async throws -> Data
    private let displayTimeZone: TimeZone

    public init(displayTimeZone: TimeZone = .autoupdatingCurrent, send: @escaping @Sendable (URLRequest) async throws -> Data) {
        self.send = send
        self.displayTimeZone = displayTimeZone
    }

    /// calendarView expands recurring series into occurrences and exceptions for this interval.
    public func events(from start: Date, to end: Date) async throws -> [CalendarEvent] {
        guard start < end else { throw CalendarServiceError.invalidRange }
        let first = Self.graph.appendingPathComponent("calendarView").appending(queryItems: [
            URLQueryItem(name: "startDateTime", value: start.ISO8601Format()),
            URLQueryItem(name: "endDateTime", value: end.ISO8601Format()),
            URLQueryItem(name: "$select", value: "id,subject,start,end,isAllDay,isOrganizer,isCancelled,location,attendees,responseStatus,organizer,bodyPreview"),
            URLQueryItem(name: "$top", value: "100")
        ])
        var next: URL? = first
        var visited = Set<URL>()
        var eventsByID = [String: CalendarEvent]()
        while let url = next {
            guard url.scheme == "https", url.host?.lowercased() == "graph.microsoft.com",
                  url.port == nil || url.port == 443, url.user == nil, url.password == nil,
                  url.path.hasPrefix("/v1.0/"), visited.insert(url).inserted else {
                throw CalendarServiceError.invalidPage
            }
            try Task.checkCancellation()
            let data = try await send(request(for: url))
            let page = try JSONDecoder().decode(EventPage.self, from: data)
            for record in page.value {
                let event = try record.event(in: displayTimeZone)
                if event.isAllDay && (event.end <= start || event.start >= end) { continue }
                eventsByID[record.id] = event
            }
            next = page.nextLink
        }
        return eventsByID.values.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
    }

    public func create(_ draft: MeetingDraft) async throws -> CalendarEvent {
        let payload = try EventCreation(draft)
        let url = Self.graph.appendingPathComponent("events")
        let data = try await send(post(payload, to: url))
        return try JSONDecoder().decode(EventRecord.self, from: data).event(in: displayTimeZone)
    }

    public func respond(to id: String, with response: MeetingResponse) async throws {
        guard !id.isEmpty, id != ".", id != "..",
              let escaped = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              var parts = URLComponents(url: Self.graph, resolvingAgainstBaseURL: false) else {
            throw CalendarServiceError.invalidEventID
        }
        parts.percentEncodedPath += "/events/\(escaped)/\(response.rawValue)"
        guard let url = parts.url else { throw CalendarServiceError.invalidEventID }
        _ = try await send(post(["sendResponse": true], to: url))
    }

    /// Checks the room's schedule. Exchange still decides on the subsequent booking request.
    public func availability(for room: String, from start: Date, to end: Date) async throws -> RoomAvailability {
        guard start < end else { throw CalendarServiceError.invalidRange }
        let email = try mailboxAddress(room)
        let url = Self.graph.appendingPathComponent("calendar/getSchedule")
        let body = ScheduleQuery(schedules: [email], startTime: GraphTime(start), endTime: GraphTime(end))
        let data = try await send(post(body, to: url))
        let result = try JSONDecoder().decode(SchedulePage.self, from: data)
        guard let schedule = result.value.first(where: { $0.scheduleId.caseInsensitiveCompare(email) == .orderedSame }),
              schedule.error == nil, let slots = schedule.availabilityView, !slots.isEmpty else { return .unknown }
        if slots.contains(where: { "123".contains($0) }) { return .busy }
        let expectedSlots = ceil(end.timeIntervalSince(start) / Double(body.availabilityViewInterval * 60))
        guard Double(slots.count) >= expectedSlots, slots.allSatisfy({ $0 == "0" }) else { return .unknown }
        return .free
    }

    private func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("outlook.timezone=\"UTC\"", forHTTPHeaderField: "Prefer")
        return request
    }

    private func post(_ body: some Encodable, to url: URL) throws -> URLRequest {
        var request = request(for: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }
}
