import Foundation
import Testing
import MailMinuteCalendar
@testable import MailMinuteApp

@MainActor
struct WorkspaceTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func demoIsUsableWithoutCredentials() async throws {
        let model = Workspace(now: now)
        #expect(model.isDemo)
        let first = try #require(model.inbox.selection)
        try await model.inbox.read(first)
        #expect(model.inbox.detail?.body.isEmpty == false)
        #expect(model.selectedEvent != nil)
        #expect(!model.inbox.hasMore)
    }

    @Test func requestingRoomUpdatesTheDemoSchedule() async throws {
        let model = Workspace(now: now)
        let start = now.addingTimeInterval(10 * 86_400)
        let end = start.addingTimeInterval(1_800)
        let room = "test-room@example.org"
        #expect(try await model.availability(room: room, start: start, end: end) == .free)
        try await model.create(MeetingDraft(subject: "Review", start: start, end: end, roomEmail: room))
        #expect(model.selectedEvent?.subject == "Review")
        #expect(model.selectedEvent?.roomResponse == "notResponded")
        #expect(try await model.availability(room: room, start: start, end: end) == .busy)
        #expect(try await model.availability(room: room, start: end, end: end.addingTimeInterval(600)) == .free)
        model.navigateWeek(-1)
        await model.load()
        #expect(!model.events.contains { $0.subject == "Review" })
        model.navigateWeek(1)
        await model.load()
        #expect(model.events.contains { $0.subject == "Review" })
    }

    @Test func declinedDemoInvitationLeavesAgenda() async throws {
        let model = Workspace(now: now)
        let firstInvitation = model.events.first { $0.canRespond }
        let invitation = try #require(firstInvitation)
        try await model.respond(invitation, with: .decline)
        #expect(!model.events.contains { $0.id == invitation.id })
    }
}
