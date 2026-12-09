import Foundation
import Testing
@testable import MailMinuteCalendar

private let start = Date(timeIntervalSince1970: 1_798_790_400) // 2027-01-01 08:00 UTC
private let end = start.addingTimeInterval(3_600)
private let record = """
{"id":"one","subject":"Design","start":{"dateTime":"2027-01-01T08:00:00.0000000","timeZone":"UTC"},
 "end":{"dateTime":"2027-01-01T09:00:00","timeZone":"UTC"},"isOrganizer":false,"isCancelled":false,
 "attendees":[{"type":"resource","emailAddress":{"address":"room@example.org"},"status":{"response":"accepted"}}],
 "location":{"displayName":"Atelier","locationEmailAddress":"ROOM@example.org"}}
"""

private actor Stub {
    private var responses: [Data]
    private(set) var requests = [URLRequest]()

    init(_ responses: [String]) {
        self.responses = responses.map { Data($0.utf8) }
    }

    func send(_ request: URLRequest) throws -> Data {
        guard !responses.isEmpty else { throw URLError(.badServerResponse) }
        requests.append(request)
        return responses.removeFirst()
    }
}

@Test func followsPagingAndPreservesUTCWithGraphFractionalSeconds() async throws {
    let next = "https://graph.microsoft.com/v1.0/me/calendarView?$skiptoken=opaque%2Babc"
    let first = """
    {"value":[\(record)],"@odata.nextLink":"\(next)"}
    """
    let second = record.replacingOccurrences(of: "\"one\"", with: "\"two\"")
    let stub = Stub([first, "{\"value\":[\(second),\(record)]}"])
    let client = CalendarGraphClient { try await stub.send($0) }
    let events = try await client.events(from: start, to: end)
    #expect(events.map(\.id) == ["one", "two"])
    #expect(events[0].start.ISO8601Format() == "2027-01-01T08:00:00Z")
    #expect(events[0].end.timeIntervalSince(events[0].start) == 3_600)
    #expect(events[0].roomResponse == "accepted")
    #expect(events[0].canRespond)
    let requests = await stub.requests
    #expect(requests[0].url?.path == "/v1.0/me/calendarView")
    #expect(requests[1].url?.absoluteString == next)
    #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Prefer") == "outlook.timezone=\"UTC\"" })
}

@Test func rejectsOffOriginAndCyclicContinuationLinks() async throws {
    let invalid = "https://example.org/v1.0/me/calendarView"
    let stub = Stub(["{\"value\":[],\"@odata.nextLink\":\"\(invalid)\"}"])
    await #expect(throws: CalendarServiceError.invalidPage) {
        try await CalendarGraphClient { try await stub.send($0) }.events(from: start, to: end)
    }
    #expect(await stub.requests.count == 1)
    let cycle = CalendarGraphClient { request in
        let url = try #require(request.url?.absoluteString)
        return Data("{\"value\":[],\"@odata.nextLink\":\"\(url)\"}".utf8)
    }
    await #expect(throws: CalendarServiceError.invalidPage) {
        try await cycle.events(from: start, to: end)
    }
}

@Test func createsMeetingWithResourceAndStableTransactionID() async throws {
    let stub = Stub([record, record])
    let client = CalendarGraphClient { try await stub.send($0) }
    let draft = MeetingDraft(subject: " Design ", start: start, end: end,
                             attendees: ["guest@example.org", "GUEST@example.org", "ROOM@example.org"],
                             roomEmail: "room@example.org", notes: "Prototype review")
    for _ in 0..<2 { _ = try await client.create(draft) }
    for request in await stub.requests {
        #expect(request.url?.path == "/v1.0/me/events")
        #expect(request.httpMethod == "POST")
        let data = try #require(request.httpBody)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["transactionId"] as? String == draft.transactionID.uuidString)
        #expect(object["subject"] as? String == "Design")
        #expect((object["location"] as? [String: String])?["locationEmailAddress"] == "room@example.org")
        let attendees = try #require(object["attendees"] as? [[String: Any]])
        #expect(attendees.compactMap { $0["type"] as? String } == ["required", "resource"])
        #expect((attendees[1]["emailAddress"] as? [String: String])?["address"] == "room@example.org")
        #expect((object["body"] as? [String: String])?["contentType"] == "text")
        #expect((object["start"] as? [String: String])?["timeZone"] == "UTC")
    }
}

@Test func invalidMeetingIsRejectedBeforeSending() async throws {
    let stub = Stub([])
    let client = CalendarGraphClient { try await stub.send($0) }
    await #expect(throws: CalendarServiceError.invalidRange) {
        try await client.create(MeetingDraft(subject: "A", start: start, end: start))
    }
    await #expect(throws: CalendarServiceError.invalidEmail) {
        try await client.create(MeetingDraft(subject: "A", start: start, end: end, roomEmail: "Studio"))
    }
    #expect(await stub.requests.isEmpty)
}

@Test func sendsMeetingResponsesWithOpaqueEventIDs() async throws {
    let stub = Stub(["", "", ""])
    let client = CalendarGraphClient { try await stub.send($0) }
    for response in [MeetingResponse.accept, .tentative, .decline] {
        try await client.respond(to: "id/+==", with: response)
    }
    let requests = await stub.requests
    #expect(requests.compactMap { $0.url?.lastPathComponent } == ["accept", "tentativelyAccept", "decline"])
    for request in requests {
        #expect(request.url?.absoluteString.contains("/events/id%2F%2B%3D%3D/") == true)
        let data = try #require(request.httpBody)
        #expect(try JSONDecoder().decode([String: Bool].self, from: data) == ["sendResponse": true])
    }
}

@Test func roomAvailabilityDistinguishesUnknownFromFree() async throws {
    let cases: [(String, RoomAvailability)] = [
        (#"{"availabilityView":"000"}"#, .free),
        (#"{"availabilityView":"001"}"#, .busy),
        (#"{"availabilityView":"002"}"#, .busy),
        (#"{"availabilityView":"033"}"#, .busy),
        (#"{"availabilityView":"0x0"}"#, .unknown),
        (#"{"availabilityView":"00"}"#, .unknown),
        (#"{"availabilityView":"000","error":{"responseCode":"ErrorMailRecipientNotFound"}}"#, .unknown),
        (#"{}"#, .unknown)
    ]
    for (fields, expected) in cases {
        var entry = try #require(JSONSerialization.jsonObject(with: Data(fields.utf8)) as? [String: Any])
        entry["scheduleId"] = "ROOM@example.org"
        let data = try JSONSerialization.data(withJSONObject: ["value": [entry]])
        let client = CalendarGraphClient { request in
            #expect(request.url?.path == "/v1.0/me/calendar/getSchedule")
            let body = try #require(request.httpBody)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["schedules"] as? [String] == ["room@example.org"])
            return data
        }
        let answer = try await client.availability(for: "room@example.org", from: start, to: start.addingTimeInterval(900))
        #expect(answer == expected)
    }
}

@Test func cancelledAndOrganizerEventsHaveNoResponseActions() async throws {
    for entry in [
        record.replacingOccurrences(of: "\"isCancelled\":false", with: "\"isCancelled\":true"),
        record.replacingOccurrences(of: "\"isOrganizer\":false", with: "\"isOrganizer\":true")
    ] {
        let client = CalendarGraphClient { _ in Data("{\"value\":[\(entry)]}".utf8) }
        let events = try await client.events(from: start, to: end)
        #expect(events.first?.canRespond == false)
    }
}

@Test func allDayDatesKeepTheirCivilDayAcrossZonesAndDST() async throws {
    let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    var local = Calendar(identifier: .gregorian)
    local.timeZone = zone
    // Both representations occur: UTC midnights and wall-clock midnights in a named source zone.
    for source in ["UTC", "W. Europe Standard Time"] {
        let payload = """
        {"value":[{"id":"holiday","subject":"Freier Tag","isAllDay":true,
        "start":{"dateTime":"2026-03-08T00:00:00.0000000","timeZone":"\(source)"},
        "end":{"dateTime":"2026-03-09T00:00:00.0000000","timeZone":"\(source)"}}]}
        """
        let client = CalendarGraphClient(displayTimeZone: zone) { _ in Data(payload.utf8) }
        let from = try #require(local.date(from: DateComponents(year: 2026, month: 3, day: 7)))
        let to = try #require(local.date(byAdding: .day, value: 7, to: from))
        let events = try await client.events(from: from, to: to)
        let event = try #require(events.first)
        #expect(local.component(.day, from: event.start) == 8)
        #expect(local.component(.hour, from: event.start) == 0)
        #expect(local.component(.day, from: event.end) == 9)
        #expect(local.component(.hour, from: event.end) == 0)
        #expect(event.end.timeIntervalSince(event.start) == 23 * 3_600)
        // A UTC window may overlap the server representation of the following day's midnight.
        // Keep the all-day item in its civil day when showing the previous interval.
        let previous = try await client.events(from: from, to: event.start)
        #expect(previous.isEmpty)
    }
}

@Test func invitationResponsesUseTheMailboxOwnerStatusSeparatelyFromRoomStatus() async throws {
    for (raw, expected) in [
        ("notResponded", EventResponseStatus.notResponded), ("none", .notResponded),
        ("accepted", .accepted), ("tentativelyAccepted", .tentativelyAccepted), ("declined", .declined)
    ] {
        let entry = record.replacingOccurrences(of: "\"isOrganizer\":false",
                                                with: "\"isOrganizer\":false,\"responseStatus\":{\"response\":\"\(raw)\"}")
        let client = CalendarGraphClient { request in
            let url = try #require(request.url)
            let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
            let selected = try #require(parts.queryItems?.first { $0.name == "$select" }?.value)
            #expect(selected.split(separator: ",").contains("responseStatus"))
            return Data("{\"value\":[\(entry)]}".utf8)
        }
        let events = try await client.events(from: start, to: end)
        let event = try #require(events.first)
        #expect(event.responseStatus == expected)
        #expect(event.roomResponse == "accepted")
        #expect(event.canRespond)
    }
}

@Test func invitationIncludesGuestNamesOrganizerAndTextPreview() async throws {
    let payload = #"""
        {"value":[{
        "id":"briefing","subject":"Briefing","start":{"dateTime":"2027-01-01T08:00:00","timeZone":"UTC"},
        "end":{"dateTime":"2027-01-01T09:00:00","timeZone":"UTC"},
        "organizer":{"emailAddress":{"name":"Robin","address":"robin@example.org"}},
        "bodyPreview":"Wir besprechen die Raumplanung.",
        "attendees":[{"type":"resource","emailAddress":{"name":"Atelier","address":"raum@example.org"}},
                     {"type":"required","emailAddress":{"name":"Mia","address":"mia@example.org"}},
                     {"type":"optional","emailAddress":{"address":"team@example.org"}}]}]}
        """#
    let client = CalendarGraphClient { request in
        let url = try #require(request.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let select = try #require(components.queryItems?.first { $0.name == "$select" }?.value)
        let keys = Set(select.split(separator: ","))
        #expect(keys.contains("organizer") && keys.contains("attendees") && keys.contains("bodyPreview"))
        #expect(!keys.contains("body"))
        return Data(payload.utf8)
    }
    let events = try await client.events(from: start, to: end)
    let event = try #require(events.first)
    #expect(event.organizer == "Robin")
    #expect(event.guests == ["Mia", "team@example.org"])
    #expect(event.notesPreview == "Wir besprechen die Raumplanung.")
}
