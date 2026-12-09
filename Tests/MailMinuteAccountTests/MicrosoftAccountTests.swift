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
private let challengeReply = Reply(200, """
    {"verification_uri":"https://microsoft.com/devicelogin","user_code":"TEST","device_code":"test+device&code","interval":1,"expires_in":900}
    """)
private let tokenReply = Reply(200, """
    {"access_token":"sample-access","refresh_token":"sample+refresh","expires_in":3600,"token_type":"Bearer"}
    """)

private func makeAccount(_ server: FakeServer, _ store: TestStore,
                         sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { _ in }) throws -> MicrosoftAccount {
    let http = HTTPClient { try await server.handle($0) }
    let identity = try MicrosoftIdentity(clientID: appID, tenantID: "organizations", http: http)
    return MicrosoftAccount(identity: identity, store: store, sleep: sleep)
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

@Test func deviceFlowWaitsForConsentAndRotatesCredentialsOnRefresh() async throws {
    let pending = Reply(400, #"{"error":"authorization_pending"}"#)
    let slow = Reply(400, #"{"error":"slow_down"}"#)
    let server = FakeServer([challengeReply, pending, slow, tokenReply, Reply(200, "mail")])
    let store = TestStore()
    actor Intervals {
        var list: [Double] = []
        func add(_ value: Double) { list.append(value) }
    }
    let intervals = Intervals()
    let account = try makeAccount(server, store, sleep: { await intervals.add($0) })
    try await account.signIn { challenge in
        #expect(challenge.userCode == "TEST")
        #expect(challenge.verificationURL.host == "microsoft.com")
        #expect(challenge.expiresAt > Date())
    }
    #expect(await intervals.list == [1, 1, 6])
    #expect(try await account.hasStoredSession())
    #expect(store.read()?.refreshToken == "sample+refresh")
    let namespace = try #require(try await account.cacheNamespace())
    let data = try await account.send(URLRequest(url: endpoint))
    #expect(String(decoding: data, as: UTF8.self) == "mail")
    let requests = await server.requests
    #expect(requests[0].url?.path == "/organizations/oauth2/v2.0/devicecode")
    let form = String(decoding: requests[1].httpBody!, as: UTF8.self)
    #expect(form.contains("device_code=test%2Bdevice%26code"))
    #expect(requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer sample-access")

    let rotated = Reply(200, """
        {"access_token":"new-access","refresh_token":"new-refresh","expires_in":3600,"token_type":"Bearer"}
        """)
    let restartedServer = FakeServer([rotated, Reply(200)])
    let restartedAccount = try makeAccount(restartedServer, store)
    _ = try await restartedAccount.send(URLRequest(url: endpoint))
    #expect(store.read()?.refreshToken == "new-refresh")
    #expect(try await restartedAccount.cacheNamespace() == namespace)
    #expect(String(decoding: await restartedServer.requests[0].httpBody!, as: UTF8.self)
        .contains("refresh_token=sample%2Brefresh"))
    try await restartedAccount.signOut()
    #expect(try await !restartedAccount.hasStoredSession())
    #expect(try await restartedAccount.cacheNamespace() == nil)
    await #expect(throws: AccountError.signInRequired) { try await restartedAccount.send(URLRequest(url: endpoint)) }
}

@Test func signOutCancelsPendingDeviceChallenge() async throws {
    let server = FakeServer([challengeReply])
    let store = TestStore()
    let account = try makeAccount(server, store)
    await #expect(throws: CancellationError.self) {
        try await account.signIn { _ in try? await account.signOut() }
    }
    #expect(await server.requests.count == 1)
    #expect(store.read() == nil)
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
    let alice = try makeAccount(FakeServer([challengeReply, tokenReply]), store)
    try await alice.signIn { _ in }
    let aliceNamespace = try #require(try await alice.cacheNamespace())
    let offline = try makeAccount(FakeServer([]), store)
    #expect(try await offline.cacheNamespace() == aliceNamespace)
    await #expect(throws: URLError.self) { try await offline.send(URLRequest(url: endpoint)) }
    #expect(try await offline.cacheNamespace() == aliceNamespace)

    let rejected = try makeAccount(FakeServer([challengeReply, Reply(400, #"{"error":"authorization_declined"}"#)]), store)
    await #expect(throws: AccountError.declined) { try await rejected.signIn { _ in } }
    #expect(try await offline.cacheNamespace() == aliceNamespace)
    let bob = try makeAccount(FakeServer([challengeReply, tokenReply]), store)
    try await bob.signIn { _ in }
    let bobNamespace = try #require(try await bob.cacheNamespace())
    #expect(aliceNamespace != bobNamespace)
    await #expect(throws: AccountError.signInRequired) { try await alice.cacheNamespace() }
    await #expect(throws: AccountError.signInRequired) { try await alice.send(URLRequest(url: endpoint)) }
    try await alice.signOut()
    #expect(try await bob.cacheNamespace() == bobNamespace)
}
