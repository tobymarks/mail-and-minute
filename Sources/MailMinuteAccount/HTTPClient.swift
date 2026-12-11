import Foundation

struct HTTPClient: Sendable {
    var send: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    static let live: HTTPClient = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        return HTTPClient { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw AccountError.invalidResponse }
            return (data, http)
        }
    }()
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    // Even a 307/308 must never forward an OAuth form or a Graph bearer credential.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public enum AccountError: LocalizedError, Equatable {
    case invalidConfiguration
    case signInRequired
    case invalidDestination
    case invalidResponse
    case declined
    case adminApprovalRequired
    case policyBlocked
    case configurationRejected
    case oauth(String)
    case keychain(Int32)
    case graph(Int, String?)
    case throttled(Int?)

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration:
            return "Gib eine gültige Anwendungs-ID und eine gültige Mandanten-ID ein."
        case .signInRequired:
            return "Melde dich erneut mit deinem Microsoft-365-Konto an."
        case .invalidDestination:
            return "Die Zieladresse für Microsoft Graph ist ungültig."
        case .invalidResponse:
            return "Microsoft hat eine unerwartete Antwort geliefert."
        case .declined:
            return "Die Microsoft-Anmeldung wurde abgelehnt."
        case .adminApprovalRequired:
            return "Deine Organisation muss Mail & Minute einmalig freigeben. Ein Administrator kann das über den Freigabe-Link erledigen."
        case .policyBlocked:
            return "Eine Richtlinie deiner Organisation blockiert die Anmeldung. Frage deine IT, ob Mail & Minute auf diesem Mac zugelassen ist."
        case .configurationRejected:
            return "Microsoft lehnt die App-Registrierung ab. Prüfe Anwendungs-ID, Mandant, API-Berechtigungen und die Umleitungs-URI \(MicrosoftRegistration.redirectURI)."
        case .oauth(let code):
            return "Microsoft hat die Anmeldung mit dem Fehler „\(code)“ beendet."
        case .keychain(let status):
            return "Der macOS-Schlüsselbund meldet den Fehler \(status)."
        case .graph(let status, let code):
            let detail = code.map { " (\($0))" } ?? ""
            return "Microsoft Graph meldet HTTP \(status)\(detail)."
        case .throttled(let seconds):
            if let seconds { return "Microsoft Graph ist ausgelastet. Versuche es in \(seconds) Sekunden erneut." }
            return "Microsoft Graph ist ausgelastet. Versuche es später erneut."
        }
    }
}
