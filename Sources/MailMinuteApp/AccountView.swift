import SwiftUI
import MailMinuteAccount

@MainActor @Observable
private final class SignInProgress {
    var challenge: DeviceChallenge?
    func display(_ value: DeviceChallenge) { challenge = value }
}

struct AccountView: View {
    var model: Workspace
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var clientID = ""
    @State private var tenantID = ""
    @State private var progress = SignInProgress()
    @State private var job: Task<Void, Never>?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Microsoft-365-Konto").font(.title2.bold())
            if model.isConnected {
                Label("Microsoft-365-Konto eingerichtet", systemImage: "checkmark.circle")
                Text("Beim Abmelden werden die Anmeldung, die gespeicherten Nachrichten und der lokale Suchindex von diesem Mac entfernt.")
                    .foregroundStyle(.secondary)
                Button("Abmelden") {
                    Task {
                        do { try await model.signOut(); dismiss() }
                        catch { problem = error.localizedDescription }
                    }
                }
            } else if let challenge = progress.challenge {
                Text("Gib diesen Code auf der Microsoft-Anmeldeseite ein.")
                Text(challenge.userCode).font(.system(.title, design: .monospaced).bold()).textSelection(.enabled)
                Text("Gültig bis ") + Text(challenge.expiresAt, style: .time)
                Button("Microsoft-Anmeldung öffnen") { openURL(challenge.verificationURL) }.buttonStyle(.borderedProminent)
                Text(challenge.verificationURL.absoluteString).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                ProgressView("Warte auf Anmeldung …").controlSize(.small)
            } else {
                Text("Für diese Entwicklervorschau brauchst du die Anwendungs-ID einer öffentlichen Client-App aus Microsoft Entra.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Anwendungs-ID (Client-ID)").font(.headline)
                    TextField("UUID aus der App-Registrierung", text: $clientID)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("Mandanten-ID").font(.headline)
                    TextField("Optional für mandantenfähige Apps", text: $tenantID)
                }
            }
            if let problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
            HStack {
                Spacer()
                Button(job == nil ? "Schließen" : "Abbrechen") { job?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                if !model.isConnected && progress.challenge == nil {
                    Button(job == nil ? "Anmelden" : "Code wird angefordert …") { connect() }
                        .buttonStyle(.borderedProminent).disabled(clientID.trimmingCharacters(in: .whitespaces).isEmpty || job != nil)
                }
            }
        }
        .padding(24).frame(width: 455).interactiveDismissDisabled(job != nil)
        .onDisappear { job?.cancel() }
    }

    private func connect() {
        problem = nil
        let progress = self.progress
        let client = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let tenant = tenantID.trimmingCharacters(in: .whitespacesAndNewlines)
        job = Task {
            defer { job = nil; progress.challenge = nil }
            do {
                try await model.signIn(client: client, tenant: tenant.isEmpty ? "organizations" : tenant) { challenge in
                    await progress.display(challenge)
                }
                dismiss()
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }
}
