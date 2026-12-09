import Foundation

public struct DeviceChallenge: Sendable {
    public let userCode: String
    public let verificationURL: URL
    public let expiresAt: Date
}

struct DeviceAuthorization: Decodable {
    let device_code: String
    let user_code: String
    let verification_uri: URL
    let expires_in: Int
    let interval: Int?

    func challenge() throws -> DeviceChallenge {
        let trustedHosts = ["microsoft.com", "www.microsoft.com", "login.microsoftonline.com", "aka.ms"]
        guard verification_uri.scheme?.lowercased() == "https",
              trustedHosts.contains(verification_uri.host?.lowercased() ?? ""),
              verification_uri.user == nil, verification_uri.password == nil, verification_uri.port == nil,
              !device_code.isEmpty, !user_code.isEmpty, expires_in > 0 else {
            throw AccountError.invalidResponse
        }
        return DeviceChallenge(userCode: user_code, verificationURL: verification_uri,
                               expiresAt: Date().addingTimeInterval(TimeInterval(expires_in)))
    }
}

struct TokenResponse: Decodable {
    let access_token: String
    let refresh_token: String?
    let expires_in: Int
    let token_type: String
}

struct IdentityFailure: Decodable, Error {
    let error: String
    let error_codes: [Int]?

    var accountError: AccountError {
        if error_codes?.contains(where: { [53003, 530036, 53000, 53001, 53002].contains($0) }) == true {
            return .policyBlocked
        }
        switch error {
        case "expired_token", "bad_verification_code": return .deviceCodeExpired
        case "authorization_declined", "access_denied": return .declined
        case "invalid_grant", "interaction_required", "login_required": return .signInRequired
        case "invalid_client", "unauthorized_client", "invalid_scope": return .configurationRejected
        default: return .oauth(error)
        }
    }
}

struct MicrosoftIdentity: Sendable {
    let clientID: String
    let tenantID: String
    let http: HTTPClient

    static let scopes = [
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

    func request<T: Decodable>(_ path: String, _ fields: [String: String]) async throws -> T {
        let root = URL(string: "https://login.microsoftonline.com")!
        let url = root.appendingPathComponent(tenantID).appendingPathComponent("oauth2/v2.0").appendingPathComponent(path)
        var form = fields
        form["client_id"] = clientID
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let pairs = form.sorted { $0.key < $1.key }.map { key, value in
            let escaped = value.addingPercentEncoding(withAllowedCharacters: unreserved)!
            return "\(key)=\(escaped)"
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(pairs.joined(separator: "&").utf8)
        let (data, response) = try await http.send(request)
        let decoder = JSONDecoder()
        guard (200..<300).contains(response.statusCode) else {
            if let error = try? decoder.decode(IdentityFailure.self, from: data) { throw error }
            throw AccountError.invalidResponse
        }
        guard let result = try? decoder.decode(T.self, from: data) else { throw AccountError.invalidResponse }
        return result
    }
}
