import SwiftUI
import MailMinuteMail

struct MessageEditor: View {
    var model: Workspace
    let original: MailDetail?
    @Environment(\.dismiss) private var dismiss
    @State private var originalSession: UUID
    @State private var address = ""
    @State private var subject = ""
    @State private var bodyText = ""
    @State private var sending = false
    @State private var problem: String?
    @FocusState private var focus: Field?
    private enum Field { case to, subject, body }

    init(model: Workspace, original: MailDetail?) {
        self.model = model
        self.original = original
        _originalSession = State(initialValue: model.session)
    }

    private var recipients: [String] {
        address.components(separatedBy: CharacterSet(charactersIn: ",;"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(original == nil ? "Neue Nachricht" : "Antwort schreiben").font(.title2.bold())
                Spacer()
                if model.isDemo { Text("Demokonto").foregroundStyle(.secondary) }
            }
            if let original {
                LabeledContent("Antwort an", value: original.replyRecipients.joined(separator: ", "))
                LabeledContent("Betreff", value: original.summary.subject)
            } else {
                LabeledContent("An") { TextField("name@firma.de", text: $address).focused($focus, equals: .to) }
                LabeledContent("Betreff") { TextField("Betreff", text: $subject).focused($focus, equals: .subject) }
            }
            Divider()
            TextEditor(text: $bodyText)
                .font(.body).focused($focus, equals: .body).accessibilityLabel("Nachrichtentext")
                .frame(minHeight: 180)
            if let problem { Text(problem).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if model.isDemo { Text("Versand wird lokal simuliert.").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(sending ? "Wird übergeben …" : "Senden") { submit() }
                    .keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent)
                    .disabled(bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              (original == nil && (recipients.isEmpty || subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)))
            }
        }
        .padding(24).frame(minWidth: 480, idealWidth: 570, minHeight: 360)
        .disabled(sending).interactiveDismissDisabled(sending)
        .onAppear { focus = original == nil ? .to : .body }
    }

    private func submit() {
        guard !sending else { return }
        guard originalSession == model.session else { problem = WorkspaceError.sessionChanged.localizedDescription; return }
        guard original != nil || recipients.allSatisfy({ address in
            let parts = address.split(separator: "@", omittingEmptySubsequences: false)
            return parts.count == 2 && parts.allSatisfy { !$0.isEmpty } && !address.contains(where: \.isWhitespace)
        }) else { problem = "Bitte gib vollständige E-Mail-Adressen ein, getrennt durch Komma oder Semikolon."; return }
        sending = true
        problem = nil
        Task {
            defer { sending = false }
            do {
                guard originalSession == model.session else { throw WorkspaceError.sessionChanged }
                try await model.send(to: recipients, subject: subject, body: bodyText, replyingTo: original?.summary.id)
                model.feedback = model.isDemo ? "Der Versand wurde im Demokonto simuliert." : "Microsoft 365 hat die Nachricht zum Versand angenommen."
                dismiss()
            } catch { problem = error.localizedDescription }
        }
    }
}
