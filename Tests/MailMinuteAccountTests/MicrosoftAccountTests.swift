import CryptoKit
import Foundation
import Testing
@testable import MailMinuteAccount

private final class TestStore: SessionStore, @unchecked Sendable {
    private let lock = NSLock()
    private var session: StoredSession?
    init(_ token: String? = nil) { self.session = token.map { StoredSession(refreshToken: $0) } }
    func read() -> StoredSession? { lock.withLock { session } }
    func start(_ session: StoredSession) { lock.withLock { self.session = session } }
    func rotate(_ session: StoredSession, replacing previous: StoredSession) throws {
        try lock.withLock {
            guard self.session?.revision == previous.revision else { throw AccountError.signInRequired }
            self.session = session
        }
    }
    func remove(_ session: StoredSession) throws {
        try lock.withLock {
            guard self.session?.revision == session.revision else { throw AccountError.signInRequired }
            self.session = nil
        }
    }
}

private struct Reply: Sendable {
    let code: Int
    let body: String
    let headers: [String: String]
    init(_ code: Int, _ body: String = "", headers: [String: String] = [:]) {
        self.code = code
        self.body = body
        self.headers = headers
    }
}

private actor FakeServer {
    var replies: [Reply]
    var requests: [URLRequest] = []

    init(_ replies: [Reply]) { self.replies = replies }

    func handle(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        guard !replies.isEmpty else { throw URLError(.badServerResponse) }
        let reply = replies.removeFirst()
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.code,
                                       httpVersion: nil, headerFields: reply.headers)!
        return (Data(reply.body.utf8), response)
    }
}

private let appID = "00000000-0000-0000-0000-000000000001"
private let endpoint = URL(string: "https://graph.microsoft.com/v1.0/me/messages")!
private let idToken = ["{\"alg\":\"none\"}", "{\"preferred_username\":\"alex@contoso.example\",\"tid\":\"t\"}"]
    .map { Data($0.utf8).base64URLEncodedString() }.joined(separator: ".") + ".signature"
private let tokenReply = Reply(200, """
    {"access_token":"sample-access","refresh_token":"sample+refresh","id_token":"\(idToken)","expires_in":3600,"token_type":"Bearer"}
    """)

private func makeAccount(_ server: FakeServer, _ store: TestStore) throws -> MicrosoftAccount {
    let http = HTTPClient { try await server.handle($0) }
    let identity = try MicrosoftIdentity(clientID: appID, tenantID: "organizations", http: http)
    return MicrosoftAccount(identity: identity, store: store)
}

private func query(_ url: URL) -> [String: String] {
    Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
}

private func form(_ request: URLRequest) -> [String: String] {
    var components = URLComponents()
    components.percentEncodedQuery = String(decoding: request.httpBody!, as: UTF8.self)
    return Dictionary(uniqueKeysWithValues: components.queryItems!.map { ($0.name, $0.value!) })
}

/// Plays the person's part on Microsoft's page and returns the callback the browser session would deliver.
private func browser(_ result: String = "code=sample-code", state: String? = nil,
                     seen: Seen? = nil) -> @Sendable (URL, String) async throws -> URL {
    { url, scheme in
        await seen?.record(url)
        #expect(scheme == "msauth.org.mailminute.app")
        let echoed = state ?? query(url)["state"]!
        return URL(string: "msauth.org.mailminute.app://auth?\(result)&state=\(echoed)")!
    }
}

private actor Seen {
    var urls: [URL] = []
    func record(_ url: URL) { urls.append(url) }
}

@Test func validatesRegistrationAndGraphHostBeforeLoadingCredentials() async throws {
    #expect(throws: AccountError.invalidConfiguration) { try MicrosoftAccount(clientID: "example") }
    #expect(throws: AccountError.invalidConfiguration) { try MicrosoftAccount(clientID: appID, tenantID: "x/y") }
    let server = FakeServer([])
    let account = try makeAccount(server, TestStore("sample"))
    for url in ["http://graph.microsoft.com/v1.0/me", "https://graph.microsoft.com.example/v1.0/me",
                "https://graph.microsoft.com:8080/v1.0/me", "https://foo@graph.microsoft.com/v1.0/me",
                "https://example.com/v1.0/me", "https://graph.microsoft.com/beta/me"] {
        await #expect(throws: AccountError.invalidDestination) {
            try await account.send(URLRequest(url: URL(string: url)!))
        }
    }
    #expect(await server.requests.isEmpty)
}

@Test func browserSignInUsesProofKeyAndRotatesCredentialsOnRefresh() async throws {
    let server = FakeServer([tokenReply, Reply(200, "mail")])
    let store = TestStore()
    let seen = Seen()
    let account = try makeAccount(server, store)
    let name = try await account.signIn(present: browser(seen: seen))
    #expect(name == "alex@contoso.example")
    let authorize = try #require(await seen.urls.first)
    #expect(authorize.scheme == "https" && authorize.host == "login.microsoftonline.com")
    #expect(authorize.path == "/organizations/oauth2/v2.0/authorize")
    let request = query(authorize)
    #expect(request["client_id"] == appID)
    #expect(request["response_type"] == "code")
    #expect(request["response_mode"] == "query")
    #expect(request["redirect_uri"] == "msauth.org.mailminute.app://auth")
    #expect(request["prompt"] == "select_account")
    #expect(request["code_challenge_method"] == "S256")
    #expect(request["scope"]?.split(separator: " ").map(String.init) == [
        "openid", "profile", "offline_access", "https://graph.microsoft.com/Mail.Read",
        "https://graph.microsoft.com/Mail.Send", "https://graph.microsoft.com/Calendars.ReadWrite",
    ])
    #expect(request["state"]?.count == 43)
    #expect(try await account.hasStoredSession())
    #expect(store.read()?.refreshToken == "sample+refresh")
    let namespace = try #require(try await account.cacheNamespace())
    let data = try await account.send(URLRequest(url: endpoint))
    #expect(String(decoding: data, as: UTF8.self) == "mail")
    let requests = await server.requests
    #expect(requests[0].url?.path == "/organizations/oauth2/v2.0/token")
    let redeemed = form(requests[0])
    #expect(redeemed["grant_type"] == "authorization_code")
    #expect(redeemed["code"] == "sample-code")
    #expect(redeemed["redirect_uri"] == "msauth.org.mailminute.app://auth")
    #expect(redeemed["client_id"] == appID)
    let verifier = try #require(redeemed["code_verifier"])
    #expect(verifier.count == 43)
    #expect(Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncodedString() == request["code_challenge"])
    #expect(requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer sample-access")

    let rotated = Reply(200, """
        {"access_token":"new-access","refresh_token":"new-refresh","expires_in":3600,"token_type":"Bearer"}
        """)
    let restartedServer = FakeServer([rotated, Reply(200)])
    let restartedAccount = try makeAccount(restartedServer, store)
    _ = try await restartedAccount.send(URLRequest(url: endpoint))
    #expect(store.read()?.refreshToken == "new-refresh")
    #expect(try await restartedAccount.cacheNamespace() == namespace)
    #expect(form(await restartedServer.requests[0])["refresh_token"] == "sample+refresh")
    try await restartedAccount.signOut()
    #expect(try await !restartedAccount.hasStoredSession())
    #expect(try await restartedAccount.cacheNamespace() == nil)
    await #expect(throws: AccountError.signInRequired) { try await restartedAccount.send(URLRequest(url: endpoint)) }
}

@Test func everySignInUsesFreshProofKeyAndState() async throws {
    let seen = Seen()
    let account = try makeAccount(FakeServer([tokenReply, tokenReply]), TestStore())
    _ = try await account.signIn(present: browser(seen: seen))
    _ = try await account.signIn(present: browser(seen: seen))
    let requests = await seen.urls.map(query)
    #expect(requests.count == 2)
    #expect(requests[0]["state"] != requests[1]["state"])
    #expect(requests[0]["code_challenge"] != requests[1]["code_challenge"])
}

@Test func callbacksMustAnswerThisAttempt() async throws {
    let server = FakeServer([])
    let store = TestStore()
    let account = try makeAccount(server, store)
    await #expect(throws: AccountError.invalidResponse) { try await account.signIn(present: browser(state: "forged")) }
    // An error from another attempt is not trusted either.
    await #expect(throws: AccountError.invalidResponse) {
        try await account.signIn(present: browser("error=access_denied", state: "forged"))
    }
    await #expect(throws: AccountError.invalidResponse) { try await account.signIn(present: browser("code=")) }
    await #expect(throws: AccountError.invalidResponse) { try await account.signIn(present: browser("code=a&code=b")) }
    await #expect(throws: AccountError.invalidResponse) {
        try await account.signIn { _, _ in URL(string: "https://example.com/auth?code=sample")! }
    }
    #expect(await server.requests.isEmpty)
    #expect(store.read() == nil)
}

@Test func microsoftRefusalsExplainTheNextStep() async throws {
    let cases: [(String, AccountError)] = [
        ("error=access_denied&error_description=AADSTS90094%3A+The+grant+requires+admin+permission.", .adminApprovalRequired),
        ("error=access_denied&error_description=AADSTS65004:%20User%20declined%20to%20consent.", .declined),
        ("error=access_denied", .declined),
        ("error=interaction_required&error_description=AADSTS53003:%20Blocked%20by%20Conditional%20Access.", .policyBlocked),
        ("error=temporarily_unavailable", .oauth("temporarily_unavailable")),
    ]
    let server = FakeServer([])
    let store = TestStore()
    let account = try makeAccount(server, store)
    for (callback, expected) in cases {
        await #expect(throws: expected) { try await account.signIn(present: browser(callback)) }
    }
    #expect(await server.requests.isEmpty)
    #expect(store.read() == nil)
}

@Test func signOutAbandonsPendingBrowserSignIn() async throws {
    let server = FakeServer([tokenReply])
    let store = TestStore()
    let account = try makeAccount(server, store)
    let answer = browser()
    await #expect(throws: CancellationError.self) {
        try await account.signIn { url, scheme in
            try? await account.signOut()
            return try await answer(url, scheme)
        }
    }
    await #expect(throws: CancellationError.self) {
        try await account.signIn { _, _ in throw CancellationError() }
    }
    #expect(await server.requests.isEmpty)
    #expect(store.read() == nil)
}

@Test func adminConsentLinkApprovesTheRegisteredPermissions() throws {
    #expect(MicrosoftRegistration.adminConsentURL(clientID: "example") == nil)
    let link = try #require(MicrosoftRegistration.adminConsentURL(clientID: " \(appID.uppercased()) "))
    #expect(link.host == "login.microsoftonline.com")
    #expect(link.path == "/organizations/v2.0/adminconsent")
    #expect(query(link) == [
        "client_id": appID,
        "scope": "https://graph.microsoft.com/.default",
        "redirect_uri": "https://login.microsoftonline.com/common/oauth2/nativeclient",
    ])
}

@Test func policyBlockOnRefreshRemovesInvalidGrant() async throws {
    let server = FakeServer([Reply(400, #"{"error":"invalid_grant","error_codes":[530036]}"#)])
    let store = TestStore("old")
    let account = try makeAccount(server, store)
    await #expect(throws: AccountError.policyBlocked) { try await account.send(URLRequest(url: endpoint)) }
    #expect(store.read() == nil)
}

@Test func concurrentReadsShareOneRefresh() async throws {
    let server = FakeServer([tokenReply, Reply(200), Reply(200)])
    let account = try makeAccount(server, TestStore("existing"))
    async let one = account.send(URLRequest(url: endpoint))
    async let two = account.send(URLRequest(url: endpoint))
    _ = try await (one, two)
    let requests = await server.requests
    #expect(requests.filter { $0.url?.path.hasSuffix("/token") == true }.count == 1)
    #expect(requests.filter { $0.value(forHTTPHeaderField: "Authorization") == "Bearer sample-access" }.count == 2)
}

@Test func unauthorizedReadsRetryOnceAndWritesNeverReplay() async throws {
    let server = FakeServer([tokenReply, Reply(401), tokenReply, Reply(200), Reply(401)])
    let account = try makeAccount(server, TestStore("existing"))
    _ = try await account.send(URLRequest(url: endpoint))
    var compose = URLRequest(url: URL(string: "https://graph.microsoft.com/v1.0/me/sendMail")!)
    compose.httpMethod = "POST"
    await #expect(throws: AccountError.signInRequired) { try await account.send(compose) }
    #expect(await server.requests.count == 5)
}

@Test func throttlingShowsRetryDelay() async throws {
    let server = FakeServer([tokenReply, Reply(429, headers: ["Retry-After": "11"])])
    let account = try makeAccount(server, TestStore("existing"))
    await #expect(throws: AccountError.throttled(11)) { try await account.send(URLRequest(url: endpoint)) }
}

@Test func sameRegistrationIsolatesInteractiveSignInsAndNetworkFailuresKeepTheNamespace() async throws {
    let store = TestStore()
    let alice = try makeAccount(FakeServer([tokenReply]), store)
    _ = try await alice.signIn(present: browser())
    let aliceNamespace = try #require(try await alice.cacheNamespace())
    let offline = try makeAccount(FakeServer([]), store)
    #expect(try await offline.cacheNamespace() == aliceNamespace)
    await #expect(throws: URLError.self) { try await offline.send(URLRequest(url: endpoint)) }
    #expect(try await offline.cacheNamespace() == aliceNamespace)

    let rejected = try makeAccount(FakeServer([]), store)
    await #expect(throws: AccountError.declined) { try await rejected.signIn(present: browser("error=access_denied")) }
    #expect(try await offline.cacheNamespace() == aliceNamespace)
    let bob = try makeAccount(FakeServer([tokenReply]), store)
    _ = try await bob.signIn(present: browser())
    let bobNamespace = try #require(try await bob.cacheNamespace())
    #expect(aliceNamespace != bobNamespace)
    await #expect(throws: AccountError.signInRequired) { try await alice.cacheNamespace() }
    await #expect(throws: AccountError.signInRequired) { try await alice.send(URLRequest(url: endpoint)) }
    try await alice.signOut()
    #expect(try await bob.cacheNamespace() == bobNamespace)
}
