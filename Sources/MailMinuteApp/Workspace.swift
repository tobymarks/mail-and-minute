import Foundation
import Observation
import MailMinuteAccount
import MailMinuteCalendar
import MailMinuteMail
import MailMinuteStore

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
    private(set) var inbox: Inbox
    private(set) var restoring: Bool
    private(set) var events: [CalendarEvent] = []
    var eventID: String?
    var notice: String?
    var feedback: String?
    private(set) var listError: String?
    var week: Date
    private(set) var loading = false
    private(set) var session = UUID()
    private(set) var isConnected = false
    /// The sign-in name Microsoft reported for the connected account.
    private(set) var username: String?
    var isDemo: Bool { !isConnected }
    var calendar = Calendar.autoupdatingCurrent
    @ObservationIgnored private var account: MicrosoftAccount?
    @ObservationIgnored private var sampleEvents: [CalendarEvent] = []
    @ObservationIgnored private var loadedWeek: Date?
    @ObservationIgnored private var listRequest = UUID()
    @ObservationIgnored private let defaults: UserDefaults
    static let clientKey = "account.client"
    static let tenantKey = "account.tenant"
    static let usernameKey = "account.username"
    // This hint is only used to erase an orphaned directory. The Keychain authorizes opening it.
    private static let cleanupKey = "account.cacheDirectory"

    init(now: Date = Date(), defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.week = now
        let hasRegistration = defaults.string(forKey: Self.clientKey) != nil
        restoring = hasRegistration
        inbox = Inbox(samples: hasRegistration ? [] : Demo.mail(now: now))
        if !restoring { loadDemoCalendar(now: now) }
    }

    var interval: DateInterval {
        calendar.dateInterval(of: .weekOfYear, for: week)!
    }

    var selectedEvent: CalendarEvent? { events.first { $0.id == eventID } }

    private func loadDemoCalendar(now: Date) {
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
        guard account == nil else { return }
        defer { restoring = false }
        do {
            if let client = defaults.string(forKey: Self.clientKey) {
                let tenant = defaults.string(forKey: Self.tenantKey) ?? "organizations"
                let candidate = try MicrosoftAccount(clientID: client, tenantID: tenant)
                if let namespace = try await candidate.cacheNamespace() {
                    try await connect(candidate, namespace: namespace)
                    username = defaults.string(forKey: Self.usernameKey)
                    return
                }
            }
            try await removeOrphanedCache(except: nil)
            forgetRegistration()
        } catch { notice = error.localizedDescription }
        if restoring { useDemo() }
    }

    /// `present` shows Microsoft's sign-in page and returns its callback URL, as described by `MicrosoftAccount.signIn`.
    func signIn(client: String, tenant: String, present: @Sendable (URL, String) async throws -> URL) async throws {
        let candidate = try MicrosoftAccount(clientID: client, tenantID: tenant)
        let name = try await candidate.signIn(present: present)
        guard let namespace = try await candidate.cacheNamespace() else { throw AccountError.signInRequired }
        do {
            try await connect(candidate, namespace: namespace)
        } catch {
            // Only this fresh interactive session is rolled back; restored caches survive open errors.
            try await candidate.signOut()
            try await Task.detached { try MailStore.purge(namespace: namespace) }.value
            throw error
        }
        defaults.set(client, forKey: Self.clientKey)
        defaults.set(tenant, forKey: Self.tenantKey)
        defaults.set(name, forKey: Self.usernameKey)
        username = name
    }

    private func forgetRegistration() {
        defaults.removeObject(forKey: Self.clientKey)
        defaults.removeObject(forKey: Self.tenantKey)
        defaults.removeObject(forKey: Self.usernameKey)
    }

    private func connect(_ candidate: MicrosoftAccount, namespace: UUID) async throws {
        let original = session
        try Task.checkCancellation()
        try await removeOrphanedCache(except: namespace)
        let store = try await Self.openStore(namespace: namespace)
        try Task.checkCancellation()
        guard session == original else { throw WorkspaceError.sessionChanged }
        defaults.set(namespace.uuidString, forKey: Self.cleanupKey)
        activate(candidate, inbox: Inbox(store: store, client: GraphMailClient(transport: candidate.send)))
    }

    private nonisolated static func openStore(namespace: UUID) async throws -> MailStore {
        try MailStore(namespace: namespace)
    }

    private func removeOrphanedCache(except current: UUID?) async throws {
        guard let raw = defaults.string(forKey: Self.cleanupKey),
              let previous = UUID(uuidString: raw), previous != current else { return }
        try await Task.detached { try MailStore.purge(namespace: previous) }.value
        if defaults.string(forKey: Self.cleanupKey) == raw { defaults.removeObject(forKey: Self.cleanupKey) }
    }

    func signOut() async throws {
        guard let account else { return }
        try await account.signOut()
        let previous = inbox
        let cleanup = defaults.string(forKey: Self.cleanupKey)
        forgetRegistration()
        useDemo()
        try await previous.purge()
        if defaults.string(forKey: Self.cleanupKey) == cleanup { defaults.removeObject(forKey: Self.cleanupKey) }
    }

    private func useDemo() {
        let now = Date()
        week = now
        activate(nil, inbox: Inbox(samples: Demo.mail(now: now)))
        loadDemoCalendar(now: now)
    }

    private func activate(_ next: MicrosoftAccount?, inbox newInbox: Inbox) {
        inbox.retire()
        account = next
        inbox = newInbox
        isConnected = next != nil
        username = nil
        session = UUID()
        listRequest = UUID()
        loadedWeek = nil
        loading = false
        events = []
        sampleEvents = []
        eventID = nil
        feedback = nil
        listError = nil
    }

    func navigateWeek(_ offset: Int) {
        week = offset == 0 ? Date() : calendar.date(byAdding: .weekOfYear, value: offset, to: week) ?? week
    }

    func load(force: Bool = false) async {
        if section == .inbox { await inbox.refresh(force: force); return }
        let request = UUID()
        listRequest = request
        listError = nil
        loading = false
        guard let account else { showSampleWeek(); return }
        let range = interval
        if !force && loadedWeek == range.start { return }
        if loadedWeek != range.start {
            events.removeAll { $0.end <= range.start || $0.start >= range.end }
            reconcileEventSelection()
        }
        loading = true
        defer { if listRequest == request { loading = false } }
        do {
            let client = CalendarGraphClient(send: account.send)
            let result = try await client.events(from: range.start, to: range.end)
            try Task.checkCancellation()
            guard listRequest == request, section == .calendar, interval.start == range.start else { return }
            events = result.sorted { $0.start < $1.start }
            loadedWeek = range.start
            reconcileEventSelection()
        } catch {
            if listRequest == request, !Task.isCancelled {
                listError = error.localizedDescription
                if !events.isEmpty { notice = error.localizedDescription }
            }
        }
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
