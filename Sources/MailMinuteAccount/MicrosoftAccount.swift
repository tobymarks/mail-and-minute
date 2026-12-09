import Foundation

/// A single organizational account in the Microsoft 365 worldwide cloud.
public actor MicrosoftAccount {
    private let identity: MicrosoftIdentity
    private let store: any SessionStore
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var access: (value: String, expiry: Date)?
    private var refresh: Task<String, Error>?
    private var boundNamespace: UUID?
    private var sessionID = UUID()
    private var signInAttempt = UUID()

    public init(clientID: String, tenantID: String = "organizations") throws {
        let identity = try MicrosoftIdentity(clientID: clientID, tenantID: tenantID, http: .live)
        self.init(identity: identity,
                  store: KeychainTokenStore(account: "\(identity.tenantID)/\(identity.clientID)"),
                  sleep: { try await Task.sleep(for: .seconds($0)) })
    }

    init(identity: MicrosoftIdentity, store: any SessionStore,
         sleep: @escaping @Sendable (TimeInterval) async throws -> Void) {
        self.identity = identity
        self.store = store
        self.sleep = sleep
    }

    public func hasStoredSession() throws -> Bool { try cacheNamespace() != nil }

    /// The local cache belongs to one interactive sign-in, across restarts and token rotation.
    /// A signed-out installation has no namespace. Reading it never contacts Microsoft.
    public func cacheNamespace() throws -> UUID? { try currentSession()?.namespace }

    private func currentSession() throws -> StoredSession? {
        guard let stored = try store.read() else { return nil }
        if let boundNamespace, boundNamespace != stored.namespace { throw AccountError.signInRequired }
        boundNamespace = stored.namespace
        return stored
    }

    public func signIn(onChallenge: @Sendable (DeviceChallenge) async -> Void) async throws {
        let attempt = UUID()
        signInAttempt = attempt
        do {
            let device: DeviceAuthorization = try await identity.request("devicecode", ["scope": MicrosoftIdentity.scopes])
            try checkAttempt(attempt)
            let challenge = try device.challenge()
            await onChallenge(challenge)
            var interval = TimeInterval(max(1, device.interval ?? 5))
            while true {
                try checkAttempt(attempt)
                let remaining = challenge.expiresAt.timeIntervalSinceNow
                guard remaining > 0 else { throw AccountError.deviceCodeExpired }
                try await sleep(min(interval, remaining))
                try checkAttempt(attempt)
                guard Date() < challenge.expiresAt else { throw AccountError.deviceCodeExpired }
                do {
                    let token: TokenResponse = try await identity.request("token", [
                        "grant_type": "urn:ietf:params:oauth:grant-type:device_code", "device_code": device.device_code,
                    ])
                    try checkAttempt(attempt)
                    try commit(token, previous: nil)
                    sessionID = UUID()
                    refresh?.cancel()
                    refresh = nil
                    return
                } catch let failure as IdentityFailure where failure.error == "authorization_pending" {
                    continue
                } catch let failure as IdentityFailure where failure.error == "slow_down" {
                    interval += 5
                } catch let error as URLError where error.code == .timedOut {
                    interval *= 2
                }
            }
        } catch let failure as IdentityFailure {
            throw failure.accountError
        }
    }

    /// Ends the local session and removes its keychain item. Browser sessions are managed by Microsoft.
    public func signOut() throws {
        if let stored = try store.read(), boundNamespace == nil || boundNamespace == stored.namespace {
            try store.remove(stored)
        }
        sessionID = UUID()
        signInAttempt = UUID()
        access = nil
        refresh?.cancel()
        refresh = nil
    }

    private func checkAttempt(_ attempt: UUID) throws {
        try Task.checkCancellation()
        guard attempt == signInAttempt else { throw CancellationError() }
    }

    public func send(_ request: URLRequest) async throws -> Data {
        guard let url = request.url, url.scheme?.lowercased() == "https", url.host?.lowercased() == "graph.microsoft.com",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              url.fragment == nil, url.path.hasPrefix("/v1.0/") else { throw AccountError.invalidDestination }
        let session = sessionID
        for attempt in 0...1 {
            let token = try await accessToken()
            try Task.checkCancellation()
            guard session == sessionID else { throw CancellationError() }
            var authenticated = request
            authenticated.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            let (data, response) = try await identity.http.send(authenticated)
            try Task.checkCancellation()
            guard session == sessionID else { throw CancellationError() }
            let status = response.statusCode
            if (200..<300).contains(status) { return data }
            if status == 401 {
                if access?.value == token { access = nil }
                // Automatically replay reads only. Sending mail or invitations is a user action.
                if attempt == 0 && request.httpMethod == "GET" { continue }
                throw AccountError.signInRequired
            }
            if status == 429 {
                let retry = response.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
                throw AccountError.throttled(retry)
            }
            let code = try? JSONDecoder().decode(GraphFailure.self, from: data).error.code
            throw AccountError.graph(status, code)
        }
        throw AccountError.signInRequired
    }

    private struct GraphFailure: Decodable {
        struct Detail: Decodable { let code: String }
        let error: Detail
    }

    private func accessToken() async throws -> String {
        guard let previous = try currentSession() else { throw AccountError.signInRequired }
        if let access, access.expiry.timeIntervalSinceNow > 60 { return access.value }
        if let refresh { return try await refresh.value }
        let session = sessionID
        let task = Task {
            defer { if sessionID == session { refresh = nil } }
            do {
                let token: TokenResponse = try await identity.request("token", [
                    "grant_type": "refresh_token", "refresh_token": previous.refreshToken, "scope": MicrosoftIdentity.scopes,
                ])
                guard sessionID == session else { throw CancellationError() }
                try Task.checkCancellation()
                try commit(token, previous: previous)
                return token.access_token
            } catch let failure as IdentityFailure {
                guard sessionID == session else { throw CancellationError() }
                if failure.error == "invalid_grant" {
                    try store.remove(previous)
                    access = nil
                }
                throw failure.accountError
            }
        }
        refresh = task
        return try await task.value
    }

    private func commit(_ token: TokenResponse, previous: StoredSession?) throws {
        guard token.token_type.lowercased() == "bearer", !token.access_token.isEmpty, token.expires_in > 0,
              let next = token.refresh_token ?? previous?.refreshToken, !next.isEmpty,
              next.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { throw AccountError.invalidResponse }
        let stored = StoredSession(namespace: previous?.namespace ?? UUID(), refreshToken: next)
        if let previous { try store.rotate(stored, replacing: previous) }
        else { try store.start(stored) }
        boundNamespace = stored.namespace
        access = (token.access_token, Date().addingTimeInterval(TimeInterval(token.expires_in)))
    }
}
