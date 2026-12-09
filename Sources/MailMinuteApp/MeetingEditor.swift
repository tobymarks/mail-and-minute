import MailMinuteCalendar
import SwiftUI

struct MeetingEditor: View {
    let model: Workspace

    @Environment(\.dismiss) private var dismiss
    @FocusState private var subjectFocused: Bool
    @State private var fields: MeetingFields
    @State private var session: UUID
    @State private var submittedFields: MeetingFields?
    @State private var transactionID = UUID()
    @State private var saving = false
    @State private var submissionError: String?
    @State private var check: Task<Void, Never>?
    @State private var roomStatus: String?

    init(model: Workspace) {
        self.model = model
        let now = Date()
        let start: Date
        if model.interval.contains(now) {
            start = Date(timeIntervalSince1970: ceil(now.timeIntervalSince1970 / 1800) * 1800)
        } else {
            start = model.calendar.date(bySettingHour: 9, minute: 0, second: 0, of: model.week) ?? model.week
        }
        _fields = State(initialValue: MeetingFields(start: start, end: start.addingTimeInterval(1800)))
        _session = State(initialValue: model.session)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Neuer Termin").font(.title2.weight(.semibold))
                if model.isDemo {
                    Text("Demokonto · Einladungen und Raumantworten werden lokal simuliert.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 22).padding(.vertical, 16)

            Form {
                Section {
                    TextField("Betreff", text: $fields.subject, prompt: Text("Titel des Termins"))
                        .focused($subjectFocused)
                    DatePicker("Beginn", selection: $fields.start)
                    DatePicker("Ende", selection: $fields.end)
                }
                Section("Einladung") {
                    TextField("Gäste", text: $fields.guests, prompt: Text("E-Mail-Adressen, durch Komma getrennt"))
                    TextField("Raum", text: $fields.room, prompt: Text("Adresse des Raumpostfachs"))
                    LabeledContent("Verfügbarkeit") {
                        HStack(spacing: 8) {
                            if check != nil { ProgressView().controlSize(.small).accessibilityLabel("Raum wird geprüft") }
                            if let roomStatus { Text(roomStatus).font(.callout).foregroundStyle(.secondary) }
                            Button("Raum prüfen", action: checkRoom)
                                .disabled(check != nil || fields.roomAddress.isEmpty || fields.start >= fields.end)
                        }
                    }
                }
                Section {
                    TextField("Notizen", text: $fields.notes, prompt: Text("Agenda oder Hinweise"), axis: .vertical)
                        .lineLimit(2...5)
                }
                if let submissionError {
                    Label(submissionError, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red).textSelection(.enabled)
                }
            }
            .formStyle(.grouped)
            .disabled(saving)
            Divider()
            HStack {
                Spacer()
                if saving { ProgressView().controlSize(.small).accessibilityLabel("Termin wird erstellt") }
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button(primaryAction, action: submit)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command).disabled(saving)
            }
            .padding(16)
        }
        .frame(width: 560, height: 525)
        .interactiveDismissDisabled(saving)
        .onAppear { subjectFocused = true }
        .onChange(of: fields.start) { previous, current in
            if fields.end <= current {
                let duration = max(1800, fields.end.timeIntervalSince(previous))
                fields.end = current.addingTimeInterval(duration)
            }
        }
        .onChange(of: fields.slot) { invalidateCheck() }
        .onChange(of: model.session) { invalidateCheck() }
        .onDisappear { check?.cancel() }
    }

    private var primaryAction: String {
        if model.isDemo { return "In Demo anlegen" }
        return fields.addresses.isEmpty && fields.roomAddress.isEmpty ? "Termin anlegen" : "Einladung senden"
    }

    private func invalidateCheck() {
        check?.cancel()
        check = nil
        roomStatus = nil
    }

    private func checkRoom() {
        invalidateCheck()
        let slot = fields.slot
        guard model.session == session else {
            roomStatus = WorkspaceError.sessionChanged.localizedDescription
            return
        }
        guard MeetingFields.validAddress(slot.room) else {
            roomStatus = "Bitte die E-Mail-Adresse des Raums prüfen."
            return
        }
        check = Task {
            guard !Task.isCancelled, model.session == session else { return }
            let status: String
            do {
                switch try await model.availability(room: slot.room, start: slot.start, end: slot.end) {
                case .free: status = "Raum ist frei"
                case .busy: status = "Raum ist belegt"
                case .unknown: status = "Keine Auskunft"
                }
            } catch {
                status = error.localizedDescription
            }
            guard !Task.isCancelled, fields.slot == slot, model.session == session else { return }
            roomStatus = status
            check = nil
        }
    }

    private func submit() {
        guard !saving else { return }
        guard session == model.session else {
            submissionError = WorkspaceError.sessionChanged.localizedDescription
            return
        }
        if let message = fields.validationError {
            submissionError = message
            return
        }
        if submittedFields != fields {
            submittedFields = fields
            transactionID = UUID()
        }
        let draft = MeetingDraft(subject: fields.subject.trimmingCharacters(in: .whitespacesAndNewlines),
                                 start: fields.start, end: fields.end, attendees: fields.addresses,
                                 roomEmail: fields.roomAddress.isEmpty ? nil : fields.roomAddress,
                                 notes: fields.notes, transactionID: transactionID)
        submissionError = nil
        saving = true
        Task {
            defer { saving = false }
            do {
                guard model.session == session else { throw WorkspaceError.sessionChanged }
                try await model.create(draft)
                dismiss()
            } catch {
                submissionError = error.localizedDescription
            }
        }
    }
}

private struct MeetingFields: Equatable {
    var subject = ""
    var start: Date
    var end: Date
    var guests = ""
    var room = ""
    var notes = ""

    var roomAddress: String { room.trimmingCharacters(in: .whitespacesAndNewlines) }
    var slot: RoomSlot { RoomSlot(room: roomAddress, start: start, end: end) }
    var addresses: [String] {
        guests.components(separatedBy: CharacterSet(charactersIn: ",;\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func validAddress(_ value: String) -> Bool {
        let pieces = value.split(separator: "@", omittingEmptySubsequences: false)
        let forbidden = CharacterSet.whitespacesAndNewlines.union(.controlCharacters).union(CharacterSet(charactersIn: ",;<>"))
        return pieces.count == 2 && pieces.allSatisfy { !$0.isEmpty } && value.rangeOfCharacter(from: forbidden) == nil
    }

    var validationError: String? {
        if subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Bitte einen Betreff eingeben." }
        if start >= end { return CalendarServiceError.invalidRange.localizedDescription }
        if !addresses.allSatisfy(Self.validAddress) || (!guests.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && addresses.isEmpty) {
            return "Bitte gültige E-Mail-Adressen für die Gäste eingeben. Mehrere Adressen mit Komma oder Semikolon trennen."
        }
        if !roomAddress.isEmpty && !Self.validAddress(roomAddress) { return "Bitte die E-Mail-Adresse des Raums prüfen." }
        return nil
    }
}

private struct RoomSlot: Equatable {
    let room: String
    let start: Date
    let end: Date
}
