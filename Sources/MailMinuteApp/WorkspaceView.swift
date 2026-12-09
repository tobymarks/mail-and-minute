import SwiftUI
import MailMinuteCalendar
import MailMinuteMail

enum Editor: Identifiable {
    case message(MailDetail?), meeting, account
    var id: String {
        switch self {
        case .message(let detail): "message-" + (detail?.summary.id ?? "new")
        case .meeting: "meeting"
        case .account: "account"
        }
    }
}

private struct ListKey: Equatable {
    let session: UUID
    let section: SectionChoice
    let start: Date
}

struct WorkspaceView: View {
    @Bindable var model: Workspace
    @State private var editor: Editor?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                List(selection: $model.section) {
                    ForEach(SectionChoice.allCases) { section in
                        Label(section.rawValue, systemImage: section.symbol).tag(section)
                    }
                }
                Divider()
                Button { editor = .account } label: {
                    HStack(spacing: 9) {
                        Image(systemName: model.isDemo ? "person.crop.circle.dashed" : "person.crop.circle.fill")
                            .font(.title2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.isDemo ? "Demokonto" : "Microsoft 365").fontWeight(.medium)
                            Text(model.isDemo ? "Konto verbinden" : "Konto verwalten").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle()).padding(14)
                }.buttonStyle(.plain)
            }
            .navigationTitle("Mail & Minute")
            .navigationSplitViewColumnWidth(min: 155, ideal: 182, max: 250)
        } content: {
            if model.section == .inbox {
                InboxList(inbox: model.inbox)
                    .id(model.session)
                    .navigationSplitViewColumnWidth(min: 245, ideal: 300, max: 430)
            } else {
                AgendaList(model: model)
                    .navigationSplitViewColumnWidth(min: 245, ideal: 300, max: 430)
            }
        } detail: {
            Group {
                if model.section == .inbox, let id = model.inbox.selection {
                    MessageReader(inbox: model.inbox, id: id) { editor = .message($0) }
                        .id(id)
                } else if model.section == .calendar, let event = model.selectedEvent {
                    EventReader(model: model, event: event).id(event.id)
                } else {
                    ContentUnavailableView(model.section == .inbox ? "Keine Nachricht ausgewählt" : "Kein Termin ausgewählt",
                                           systemImage: model.section.symbol)
                }
            }
            .frame(minWidth: 310, maxWidth: .infinity, maxHeight: .infinity)
            .background(.background)
            .toolbar {
                ToolbarItemGroup {
                    Button { Task { await model.load(force: true) } } label: { Label("Aktualisieren", systemImage: "arrow.clockwise") }
                        .disabled(model.section == .inbox ? model.inbox.syncing : model.loading).help("Aktualisieren (⌘R)")
                    Button {
                        editor = model.section == .inbox ? .message(nil) : .meeting
                    } label: {
                        Label(model.section == .inbox ? "Neue Nachricht" : "Neuer Termin",
                              systemImage: model.section == .inbox ? "square.and.pencil" : "calendar.badge.plus")
                    }.keyboardShortcut("n").help(model.section == .inbox ? "Neue Nachricht (⌘N)" : "Neuer Termin (⌘N)")
                }
            }
        }
        .frame(minWidth: 780, minHeight: 470)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let feedback = model.feedback {
                HStack {
                    Label(feedback, systemImage: "checkmark.circle")
                    Spacer()
                    Button { model.feedback = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Meldung schließen")
                }.font(.callout).padding(10).background(.bar)
            }
        }
        .task(id: model.feedback) {
            guard model.feedback != nil else { return }
            do { try await Task.sleep(for: .seconds(7)); model.feedback = nil } catch {}
        }
        .sheet(item: $editor) { item in
            switch item {
            case .message(let detail): MessageEditor(model: model, original: detail)
            case .meeting: MeetingEditor(model: model)
            case .account: AccountView(model: model)
            }
        }
        .alert("Mail & Minute", isPresented: Binding(get: { model.notice != nil && editor == nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK") { model.notice = nil }
        } message: { Text(model.notice ?? "") }
        .disabled(model.restoring)
        .overlay {
            if model.restoring { ProgressView("Lokales Postfach öffnen …").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8)) }
        }
        .task { await model.restore() }
        .task(id: "\(model.session)-\(scenePhase == .active)") {
            guard model.isConnected else { return }
            let inbox = model.inbox
            guard scenePhase == .active else { inbox.pause(); return }
            while !Task.isCancelled {
                await inbox.refresh()
                do { try await Task.sleep(for: .seconds(120)) } catch { return }
            }
        }
        .task(id: ListKey(session: model.session, section: model.section, start: model.interval.start)) {
            if model.section == .calendar { await model.load() }
        }
    }
}

private struct InboxList: View {
    @Bindable var inbox: Inbox

    var body: some View {
        List(selection: $inbox.selection) {
            ForEach(inbox.messages) { mail in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(mail.senderName.isEmpty ? mail.senderAddress : mail.senderName)
                            .font(.headline).lineLimit(1)
                        Spacer(minLength: 3)
                        Text(mail.receivedAt, format: .dateTime.day().month(.twoDigits)).font(.caption).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 5) {
                        if !mail.isRead {
                            Circle().fill(Color.accentColor).frame(width: 6, height: 6).accessibilityLabel("Ungelesen")
                        }
                        Text(mail.subject.isEmpty ? "(Ohne Betreff)" : mail.subject).lineLimit(1).fontWeight(.medium)
                    }
                    Text(mail.preview).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }.padding(.vertical, 7).tag(mail.id)
            }
            if inbox.hasMore {
                Button("Weitere Nachrichten anzeigen") { Task { await inbox.showMore() } }
            }
        }
        .searchable(text: $inbox.query, placement: .toolbar, prompt: "Posteingang durchsuchen")
        .task(id: inbox.query) {
            if !inbox.query.isEmpty {
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            }
            await inbox.refreshList()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let error = inbox.searchError ?? inbox.syncError {
                VStack(alignment: .leading, spacing: 4) {
                    Text(error).font(.caption).textSelection(.enabled)
                    Button("Erneut versuchen") { Task { await inbox.refresh(force: true) } }.controlSize(.small)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(8).background(.bar)
            } else if inbox.syncing {
                HStack { ProgressView().controlSize(.small); Text("Posteingang wird abgeglichen …").font(.caption) }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8).background(.bar)
            }
        }
        .overlay {
            if inbox.messages.isEmpty {
                if !inbox.query.isEmpty {
                    ContentUnavailableView("Keine Treffer", systemImage: "magnifyingglass",
                                           description: Text("Durchsucht werden lokal gespeicherte Nachrichten."))
                } else if inbox.syncError != nil || inbox.searchError != nil {
                    ContentUnavailableView("Keine lokalen Nachrichten", systemImage: "tray")
                } else if !inbox.syncing {
                    ContentUnavailableView("Posteingang leer", systemImage: "tray")
                }
            }
        }
        .navigationTitle("Posteingang")
    }
}

private struct FailedList: View {
    let error: String
    let model: Workspace
    var body: some View {
        ContentUnavailableView {
            Label("Laden fehlgeschlagen", systemImage: "exclamationmark.circle")
        } description: { Text(error) } actions: {
            Button("Erneut versuchen") { Task { await model.load(force: true) } }
        }
    }
}

private struct MessageReader: View {
    var inbox: Inbox
    let id: String
    let reply: (MailDetail) -> Void
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        Group {
            if let mail = inbox.detail, mail.summary.id == id {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(mail.summary.subject.isEmpty ? "(Ohne Betreff)" : mail.summary.subject)
                            .font(.system(size: 28, weight: .semibold)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(mail.summary.senderName.isEmpty ? mail.summary.senderAddress : mail.summary.senderName)
                                .font(.headline)
                            if !mail.summary.senderAddress.isEmpty { Text(mail.summary.senderAddress).foregroundStyle(.secondary) }
                            if !mail.recipients.isEmpty { Text("An " + mail.recipients.joined(separator: ", ")).foregroundStyle(.secondary) }
                            Text(mail.summary.receivedAt, format: .dateTime.weekday(.wide).day().month(.wide).year().hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                        }.textSelection(.enabled)
                        Divider().padding(.vertical, 4)
                        Text(mail.body.isEmpty ? "(Leere Nachricht)" : mail.body)
                            .font(.body).lineSpacing(5).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        Button { reply(mail) } label: { Label("Antworten", systemImage: "arrowshape.turn.up.left") }
                            .padding(.top, 6)
                    }.padding(28).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if let error {
                ContentUnavailableView {
                    Label("Nachricht konnte nicht geladen werden", systemImage: "envelope")
                } description: { Text(error) } actions: { Button("Erneut versuchen") { retry += 1 } }
            } else { ProgressView("Nachricht laden …") }
        }
        .task(id: "\(ObjectIdentifier(inbox))-\(id)-\(retry)-\(inbox.readerVersion)") {
            error = nil
            do { try await inbox.read(id) }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

private struct AgendaList: View {
    @Bindable var model: Workspace
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { model.navigateWeek(-1) } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Vorherige Woche")
                Button("Heute") { model.navigateWeek(0) }
                Button { model.navigateWeek(1) } label: { Image(systemName: "chevron.right") }.accessibilityLabel("Nächste Woche")
                Spacer()
            }.padding(.horizontal, 12).padding(.top, 12)
            Text(model.interval.start..<model.interval.end.addingTimeInterval(-1), format: .interval.day().month().year())
                .font(.headline).frame(maxWidth: .infinity, alignment: .leading).padding(12)
            Divider()
            List(selection: $model.eventID) {
                ForEach(model.events) { event in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(event.start, format: .dateTime.weekday(.wide).day().month()).font(.caption).foregroundStyle(.secondary)
                        Text(event.subject).font(.headline).lineLimit(2)
                        Text(event.isCancelled ? "Abgesagt" : event.isAllDay ? "Ganztägig" : event.start.formatted(date: .omitted, time: .shortened))
                            .font(.callout).foregroundStyle(.secondary)
                    }.padding(.vertical, 6).tag(event.id)
                }
            }
            .overlay {
                if model.events.isEmpty {
                    if model.loading { ProgressView("Termine laden …") }
                    else if let error = model.listError { FailedList(error: error, model: model) }
                    else { ContentUnavailableView("Keine Termine", systemImage: "calendar", description: Text("Diese Woche ist frei.")) }
                }
            }
        }.navigationTitle("Kalender")
    }
}

private struct EventReader: View {
    var model: Workspace
    let event: CalendarEvent
    @State private var responding = false

    private var ownStatus: String? {
        switch event.responseStatus {
        case .accepted: "Du hast zugesagt"
        case .tentativelyAccepted: "Du hast vorläufig zugesagt"
        case .declined: "Du hast abgelehnt"
        case .organizer: "Du organisierst diesen Termin"
        case .notResponded, nil: nil
        }
    }

    private var allDayLabel: String {
        let start = model.calendar.startOfDay(for: event.start)
        let last = model.calendar.startOfDay(for: event.end.addingTimeInterval(-1))
        let style = Date.FormatStyle.dateTime.day().month(.wide).year().locale(Locale(identifier: "de"))
        guard last > start else { return "Ganztägig · " + start.formatted(style) }
        return "Ganztägig · " + start.formatted(style) + " – " + last.formatted(style)
    }

    private var roomStatus: String? {
        guard let status = event.roomResponse else { return nil }
        switch status.lowercased() {
        case "accepted": return "Raum hat zugesagt"
        case "declined": return "Raum hat abgelehnt"
        case "tentativelyaccepted": return "Raum hat vorläufig zugesagt"
        default: return "Raumantwort ausstehend"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(event.subject).font(.system(size: 28, weight: .semibold)).textSelection(.enabled)
                if event.isCancelled { Label("Termin abgesagt", systemImage: "xmark.circle") }
                Label {
                    if event.isAllDay {
                        Text(allDayLabel)
                    } else { Text(event.start..<event.end, format: .interval.day().month(.wide).hour().minute()) }
                } icon: { Image(systemName: "clock") }
                if let location = event.location, !location.isEmpty { Label(location, systemImage: "mappin.and.ellipse") }
                if let roomStatus { Label(roomStatus, systemImage: "door.left.hand.closed") }
                if let organizer = event.organizer { Label("Organisiert von " + organizer, systemImage: "person") }
                if !event.guests.isEmpty { Label("Gäste: " + event.guests.joined(separator: ", "), systemImage: "person.2") }
                if !event.notesPreview.isEmpty {
                    Divider()
                    Text(event.notesPreview).lineSpacing(4).textSelection(.enabled)
                }
                if let ownStatus { Label(ownStatus, systemImage: "person.crop.circle.badge.checkmark") }
                if event.canRespond {
                    Divider()
                    Text("Auf Einladung antworten").font(.headline)
                    HStack {
                        Button("Zusagen") { answer(.accept) }.buttonStyle(.borderedProminent)
                        Button("Vorläufig") { answer(.tentative) }
                        Button("Ablehnen") { answer(.decline) }
                    }.disabled(responding)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(28)
        }
    }

    private func answer(_ response: MeetingResponse) {
        responding = true
        Task {
            defer { responding = false }
            do { try await model.respond(event, with: response) }
            catch { model.notice = error.localizedDescription }
        }
    }
}
