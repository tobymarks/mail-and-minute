import AppKit
import SwiftUI
import MailMinuteAccount

struct AccountView: View {
    var model: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var ownRegistration = MicrosoftRegistration.clientID == nil
    @State private var clientID = ""
    @State private var tenantID = ""
    @State private var job: Task<Void, Never>?
    @State private var problem: String?
    @State private var consentLink: URL?
    @State private var copied = false

    /// The client ID and tenant used for the next sign-in, or nil while the form is incomplete.
    private var registration: (client: String, tenant: String)? {
        guard ownRegistration else { return MicrosoftRegistration.clientID.map { ($0, "organizations") } }
        let client = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let tenant = tenantID.trimmingCharacters(in: .whitespacesAndNewlines)
        return client.isEmpty ? nil : (client, tenant.isEmpty ? "organizations" : tenant)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Microsoft-365-Konto").font(.title2.bold())
            if model.isConnected {
                connected
            } else if job != nil {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Melde dich im Fenster von Microsoft an.")
                }
            } else {
                signInForm
            }
            if let problem {
                Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if let consentLink {
                VStack(alignment: .leading, spacing: 6) {
                    Button(copied ? "Freigabe-Link kopiert" : "Freigabe-Link für die IT kopieren") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(consentLink.absoluteString, forType: .string)
                        copied = true
                    }
                    Text(consentLink.absoluteString).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                }
            }
            HStack {
                Spacer()
                Button(job == nil ? "Schließen" : "Abbrechen") { job?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                if !model.isConnected {
                    Button("Mit Microsoft anmelden") { connect() }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(registration == nil || job != nil)
                }
            }
        }
        .padding(24).frame(width: 455).interactiveDismissDisabled(job != nil)
        .onDisappear { job?.cancel() }
    }

    private var connected: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text(model.username.map { "Angemeldet als \($0)" } ?? "Microsoft-365-Konto verbunden").textSelection(.enabled)
            } icon: {
                Image(systemName: "checkmark.circle")
            }
            Text("Beim Abmelden werden die Anmeldung, die gespeicherten Nachrichten und der lokale Suchindex von diesem Mac entfernt.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Abmelden") {
                Task {
                    do { try await model.signOut(); dismiss() }
                    catch { problem = error.localizedDescription }
                }
            }
        }
    }

    @ViewBuilder private var signInForm: some View {
        Text("Melde dich mit deinem Geschäfts- oder Schulkonto an. Die Anmeldeseite kommt direkt von Microsoft, dein Passwort erhält Mail & Minute nicht.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if MicrosoftRegistration.clientID == nil {
            Text("Die öffentliche App-Registrierung von Mail & Minute ist noch nicht hinterlegt. Bis dahin meldest du dich mit der Anwendungs-ID einer eigenen Registrierung an.")
                .fixedSize(horizontal: false, vertical: true)
            registrationFields
        } else {
            Toggle("Eigene App-Registrierung verwenden", isOn: $ownRegistration)
            if ownRegistration { registrationFields }
        }
    }

    private var registrationFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Anwendungs-ID (Client-ID)").font(.headline)
                TextField("UUID aus der App-Registrierung", text: $clientID)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("Mandanten-ID").font(.headline)
                TextField("Nur für Registrierungen mit einem einzigen Mandanten", text: $tenantID)
            }
            Text("Umleitungs-URI der Registrierung: \(MicrosoftRegistration.redirectURI)")
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private func connect() {
        guard let registration else { return }
        problem = nil
        consentLink = nil
        copied = false
        let browser = BrowserSignIn()
        job = Task {
            defer { job = nil }
            do {
                try await model.signIn(client: registration.client, tenant: registration.tenant) { url, scheme in
                    try await browser.authenticate(url, callbackScheme: scheme)
                }
                dismiss()
            } catch is CancellationError {
                // Closing Microsoft's window returns to the form without a message.
            } catch {
                guard !Task.isCancelled else { return }
                problem = error.localizedDescription
                if error as? AccountError == .adminApprovalRequired {
                    consentLink = MicrosoftRegistration.adminConsentURL(clientID: registration.client)
                }
            }
        }
    }
}
