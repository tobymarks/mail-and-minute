import Foundation
import Observation
import MailMinuteAccount
import MailMinuteCalendar
import MailMinuteMail

enum SectionChoice: String, CaseIterable, Identifiable {
    case inbox = "Posteingang"
    case calendar = "Kalender"
    var id: Self { self }
    var symbol: String { self == .inbox ? "tray" : "calendar" }
}

enum WorkspaceError: LocalizedError {
    case sessionChanged
    var errorDescription: String? { "Das Konto wurde gewechselt. Bitte öffne den Vorgang erneut." }
}

@Observable @MainActor
final class Workspace {
    var section: SectionChoice = .inbox
    private(set) var mails: [MailSummary] = []
    private(set) var details: [String: MailDetail] = [:]
    private(set) var events: [CalendarEvent] = []
    var mailID: String?
    var eventID: String?
    var notice: String?
    var feedback: String?
    private(set) var listError: String?
    var week: Date
    private(set) var nextLink: URL?
    private(set) var loading = false
    private(set) var session = UUID()
    private(set) var isConnected = false
    var isDemo: Bool { !isConnected }
    var calendar = Calendar.autoupdatingCurrent
    @ObservationIgnored private var account: MicrosoftAccount?
    @ObservationIgnored private var sampleEvents: [CalendarEvent] = []
    @ObservationIgnored private var loadedWeek: Date?
    @ObservationIgnored private var loadedMail = false
    @ObservationIgnored private var listRequest = UUID()
    @ObservationIgnored private let defaults: UserDefaults
    static let clientKey = "account.client"
    static let tenantKey = "account.tenant"

    init(now: Date = Date(), defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.week = now
        loadDemo(now: now)
    }

    var interval: DateInterval {
        calendar.dateInterval(of: .weekOfYear, for: week)!
    }

    var selectedEvent: CalendarEvent? { events.first { $0.id == eventID } }

    private func loadDemo(now: Date) {
        let samples = Demo.mail(now: now)
        mails = samples.map(\.summary)
        details = Dictionary(uniqueKeysWithValues: samples.map { ($0.summary.id, $0) })
        mailID = mails.first?.id
        sampleEvents = Demo.events(now: now, calendar: calendar)
        showSampleWeek()
    }

    private func showSampleWeek() {
        let range = interval
        events = sampleEvents.filter { $0.start < range.end && $0.end > range.start }.sorted { $0.start < $1.start }
        reconcileEventSelection()
    }

    private func reconcileEventSelection() {
        if !events.contains(where: { $0.id == eventID }) { eventID = events.first?.id }
    }

    func restore() async {
        guard account == nil, let client = defaults.string(forKey: Self.clientKey) else { return }
        let tenant = defaults.string(forKey: Self.tenantKey) ?? "organizations"
        do {
            let candidate = try MicrosoftAccount(clientID: client, tenantID: tenant)
            let original = session
            if try await candidate.hasStoredSession(), session == original {
                activate(candidate)
            }
        } catch { notice = error.localizedDescription }
    }

    func signIn(client: String, tenant: String, onChallenge: @Sendable @escaping (DeviceChallenge) async -> Void) async throws {
        let candidate = try MicrosoftAccount(clientID: client, tenantID: tenant)
        try await candidate.signIn(onChallenge: onChallenge)
        try Task.checkCancellation()
        defaults.set(client, forKey: Self.clientKey)
        defaults.set(tenant, forKey: Self.tenantKey)
        activate(candidate)
    }

    func signOut() async throws {
        try await account?.signOut()
        defaults.removeObject(forKey: Self.clientKey)
        defaults.removeObject(forKey: Self.tenantKey)
        activate(nil)
        week = Date()
        loadDemo(now: Date())
    }

    private func activate(_ next: MicrosoftAccount?) {
        account = next
        isConnected = next != nil
        session = UUID()
        listRequest = UUID()
        loadedMail = false
        loadedWeek = nil
        nextLink = nil
        loading = false
        mails = []
        details = [:]
        events = []
        sampleEvents = []
        mailID = nil
        eventID = nil
        notice = nil
        feedback = nil
        listError = nil
    }

    func navigateWeek(_ offset: Int) {
        week = offset == 0 ? Date() : calendar.date(byAdding: .weekOfYear, value: offset, to: week) ?? week
    }

    func load(force: Bool = false, more: Bool = false) async {
        let request = UUID()
        listRequest = request
        listError = nil
        loading = false
        guard let account else {
            if section == .calendar { showSampleWeek() }
            return
        }
        let range = interval
        if !force && !more && (section == .inbox ? loadedMail : loadedWeek == range.start) { return }
        if section == .calendar && loadedWeek != range.start {
            events.removeAll { $0.end <= range.start || $0.start >= range.end }
            reconcileEventSelection()
        }
        let link = more ? nextLink : nil
        if more && link == nil { return }
        loading = true
        defer { if listRequest == request { loading = false } }
        do {
            switch section {
            case .inbox:
                let page = try await GraphMailClient(transport: account.send).inbox(nextLink: link)
                try Task.checkCancellation()
                guard listRequest == request, section == .inbox else { return }
                if more {
                    var existing = Set(mails.map(\.id))
                    mails.append(contentsOf: page.messages.filter { existing.insert($0.id).inserted })
                } else {
                    mails = page.messages
                    details.removeAll()
                }
                nextLink = page.nextLink
                loadedMail = true
                if !mails.contains(where: { $0.id == mailID }) { mailID = mails.first?.id }
            case .calendar:
                let result = try await CalendarGraphClient(send: account.send).events(from: range.start, to: range.end)
                try Task.checkCancellation()
                guard listRequest == request, section == .calendar, interval.start == range.start else { return }
                events = result.sorted { $0.start < $1.start }
                loadedWeek = range.start
                reconcileEventSelection()
            }
        } catch {
            if listRequest == request, !Task.isCancelled {
                listError = error.localizedDescription
                if section == .inbox ? !mails.isEmpty : !events.isEmpty { notice = error.localizedDescription }
            }
        }
    }

    func read(_ id: String) async throws {
        guard details[id] == nil, let account else { return }
        let original = session
        let detail = try await GraphMailClient(transport: account.send).message(id: id)
        try Task.checkCancellation()
        if session == original { details[id] = detail }
    }

    func send(to recipients: [String], subject: String, body: String, replyingTo: String?) async throws {
        let original = session
        if let account {
            let client = GraphMailClient(transport: account.send)
            if let replyingTo {
                try await client.reply(to: replyingTo, body: body)
            } else {
                try await client.send(to: recipients, subject: subject, body: body)
            }
        }
        guard session == original else { throw WorkspaceError.sessionChanged }
    }

    func availability(room: String, start: Date, end: Date) async throws -> RoomAvailability {
        if let account {
            return try await CalendarGraphClient(send: account.send).availability(for: room, from: start, to: end)
        }
        let normalizedRoom = room.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let conflict = sampleEvents.contains {
            ($0.location?.lowercased() == normalizedRoom || ($0.id == "sample-event-1" && normalizedRoom == "studio@example.org"))
                && $0.start < end && $0.end > start
        }
        return conflict ? .busy : .free
    }

    func create(_ draft: MeetingDraft) async throws {
        let original = session
        let newEvent: CalendarEvent
        if let account {
            newEvent = try await CalendarGraphClient(send: account.send).create(draft)
        } else {
            newEvent = CalendarEvent(id: UUID().uuidString, subject: draft.subject, start: draft.start,
                                     end: draft.end, location: draft.roomEmail,
                                     roomResponse: draft.roomEmail == nil ? nil : "notResponded", responseStatus: .organizer,
                                     organizer: "Demokonto", guests: draft.attendees, notesPreview: draft.notes)
            sampleEvents.append(newEvent)
        }
        guard original == session else { throw WorkspaceError.sessionChanged }
        section = .calendar
        week = newEvent.start
        // A successful POST is authoritative even when a subsequent calendar read is offline.
        listRequest = UUID()
        loading = false
        events = events.filter { $0.id != newEvent.id && $0.start < interval.end && $0.end > interval.start }
        events.append(newEvent)
        events.sort { $0.start < $1.start }
        eventID = newEvent.id
        if isDemo { showSampleWeek() }
    }

    func respond(_ event: CalendarEvent, with response: MeetingResponse) async throws {
        let original = session
        if let account {
            try await CalendarGraphClient(send: account.send).respond(to: event.id, with: response)
            guard original == session else { throw WorkspaceError.sessionChanged }
            loadedWeek = nil
            if section == .calendar { await load(force: true) }
        } else {
            sampleEvents.removeAll { $0.id == event.id }
            if response != .decline {
                sampleEvents.append(CalendarEvent(id: event.id, subject: event.subject, start: event.start, end: event.end,
                                                  isAllDay: event.isAllDay, location: event.location, roomResponse: event.roomResponse,
                                                  canRespond: true, responseStatus: response == .accept ? .accepted : .tentativelyAccepted,
                                                  organizer: event.organizer, guests: event.guests, notesPreview: event.notesPreview))
            }
            showSampleWeek()
        }
    }
}
