import CryptoKit
import Foundation

/// The Microsoft Entra app registration this build of Mail & Minute signs in with.
public enum MicrosoftRegistration {
    /// The public client ID of the project's multitenant registration. A client ID names the app; it is not a secret.
    /// It stays `nil` until the registration is published. Until then, people sign in with their own registration.
    public static let clientID: String? = nil

    /// Registered under "Mobile and desktop applications". It follows Microsoft's `msauth.<bundle ID>://auth`
    /// convention for the bundle identifier in `Scripts/Info.plist`, so an MSAL or broker integration can reuse it.
    public static let redirectURI = "msauth.org.mailminute.app://auth"

    /// Where an administrator lands after approving the app for an organization. Microsoft shows a blank page there.
    public static let consentReturnURI = "https://login.microsoftonline.com/common/oauth2/nativeclient"

    static let callbackScheme = URLComponents(string: redirectURI)!.scheme!

    /// Lets an administrator of a work or school organization approve the registration's configured permissions
    /// for all of its users.
    public static func adminConsentURL(clientID: String) -> URL? {
        guard let id = UUID(uuidString: clientID.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return MicrosoftIdentity.endpoint("organizations/v2.0/adminconsent", [
            ("client_id", id.uuidString.lowercased()),
            ("scope", "https://graph.microsoft.com/.default"),
            ("redirect_uri", consentReturnURI),
        ])
    }
}

struct TokenResponse: Decodable {
    let access_token: String
    let refresh_token: String?
    let id_token: String?
    let expires_in: Int
    let token_type: String

    /// The sign-in name of the account, for display only. The ID token arrives directly from the token endpoint
    /// over TLS, which OpenID Connect accepts in place of a signature check (Core 1.0, section 3.1.3.7).
    /// Authorization never depends on it.
    var username: String? {
        guard let parts = id_token?.split(separator: ".", omittingEmptySubsequences: false), parts.count == 3,
              let payload = Data(base64URLEncoded: parts[1]) else { return nil }
        struct Claims: Decodable { let preferred_username: String? }
        let name = (try? JSONDecoder().decode(Claims.self, from: payload))?.preferred_username
        return name.flatMap { $0.isEmpty || $0.count > 320 ? nil : $0 }
    }
}

struct IdentityFailure: Decodable, Error {
    let error: String
    let error_codes: [Int]?

    var accountError: AccountError {
        let codes = error_codes ?? []
        if codes.contains(where: [53000, 53001, 53002, 53003, 530036].contains) { return .policyBlocked }
        // Consent is missing and this user may not grant it. 90095 means a request for approval is possible.
        if codes.contains(where: [65001, 90094, 90095].contains) { return .adminApprovalRequired }
        if codes.contains(65004) { return .declined }
        switch error {
        case "access_denied": return .declined
        case "consent_required": return .adminApprovalRequired
        case "invalid_grant", "interaction_required", "login_required": return .signInRequired
        case "invalid_client", "unauthorized_client", "invalid_scope": return .configurationRejected
        default: return .oauth(error)
        }
    }
}

/// One interactive sign-in. The state binds the browser callback to this attempt, and the verifier proves
/// to the token endpoint that the code was requested by this app instance (PKCE, RFC 7636).
struct AuthorizationRequest: Sendable {
    let url: URL
    let state: String
    let verifier: String
}

struct MicrosoftIdentity: Sendable {
    let clientID: String
    let tenantID: String
    let http: HTTPClient

    /// The delegated permissions configured in the app registration. Admin consent through `.default` grants
    /// exactly the registered set, so both lists must change together.
    static let scopes = [
        "openid",
        "profile",
        "offline_access",
        "https://graph.microsoft.com/Mail.Read",
        "https://graph.microsoft.com/Mail.Send",
        "https://graph.microsoft.com/Calendars.ReadWrite",
    ].joined(separator: " ")

    init(clientID: String, tenantID: String, http: HTTPClient) throws {
        guard let app = UUID(uuidString: clientID.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw AccountError.invalidConfiguration
        }
        let tenant = tenantID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard tenant == "organizations" || UUID(uuidString: tenant) != nil else {
            throw AccountError.invalidConfiguration
        }
        self.clientID = app.uuidString.lowercased()
        self.tenantID = tenant
        self.http = http
    }

    func authorization() -> AuthorizationRequest {
        let verifier = Self.randomValue()
        let state = Self.randomValue()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncodedString()
        let url = Self.endpoint("\(tenantID)/oauth2/v2.0/authorize", [
            ("client_id", clientID),
            ("response_type", "code"),
            ("redirect_uri", MicrosoftRegistration.redirectURI),
            ("response_mode", "query"),
            ("scope", Self.scopes),
            ("state", state),
            ("code_challenge", challenge),
            ("code_challenge_method", "S256"),
            ("prompt", "select_account"),
        ])!
        return AuthorizationRequest(url: url, state: state, verifier: verifier)
    }

    /// Returns the authorization code from the browser callback, or throws Microsoft's reason for not issuing one.
    func code(from callback: URL, for request: AuthorizationRequest) throws -> String {
        let expected = URLComponents(string: MicrosoftRegistration.redirectURI)!
        guard let components = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == expected.scheme, components.host?.lowercased() == expected.host,
              components.path.isEmpty || components.path == "/", components.fragment == nil else {
            throw AccountError.invalidResponse
        }
        var fields: [String: String] = [:]
        for item in components.queryItems ?? [] {
            // A repeated parameter makes the response ambiguous.
            guard fields.updateValue(item.value ?? "", forKey: item.name) == nil else { throw AccountError.invalidResponse }
        }
        // Only a response to this attempt can complete it. This includes error responses.
        guard fields["state"] == request.state else { throw AccountError.invalidResponse }
        if let error = fields["error"], !error.isEmpty {
            throw IdentityFailure(error: error, error_codes: Self.errorCodes(in: fields["error_description"] ?? ""))
        }
        guard let code = fields["code"], !code.isEmpty else { throw AccountError.invalidResponse }
        return code
    }

    func request<T: Decodable>(_ path: String, _ fields: [String: String]) async throws -> T {
        var form = fields
        form["client_id"] = clientID
        let root = URL(string: "https://login.microsoftonline.com")!
        var request = URLRequest(url: root.appendingPathComponent(tenantID).appendingPathComponent("oauth2/v2.0").appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Self.encode(form.sorted { $0.key < $1.key }).utf8)
        let (data, response) = try await http.send(request)
        let decoder = JSONDecoder()
        guard (200..<300).contains(response.statusCode) else {
            if let error = try? decoder.decode(IdentityFailure.self, from: data) { throw error }
            throw AccountError.invalidResponse
        }
        guard let result = try? decoder.decode(T.self, from: data) else { throw AccountError.invalidResponse }
        return result
    }

    static func endpoint(_ path: String, _ query: [(String, String)]) -> URL? {
        URL(string: "https://login.microsoftonline.com/\(path)?\(encode(query))")
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func encode(_ fields: [(String, String)]) -> String {
        fields.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: unreserved)!)" }.joined(separator: "&")
    }

    /// 256 random bits as 43 URL-safe characters.
    private static func randomValue() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64URLEncodedString()
    }

    static func errorCodes(in description: String) -> [Int] {
        description.matches(of: /AADSTS(\d+)/).compactMap { Int($0.output.1) }
    }
}

extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?<S: StringProtocol>(base64URLEncoded text: S) {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self.init(base64Encoded: base64)
    }
}
