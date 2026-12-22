import DrakkarCore
import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarServices

/// An MCP server that asks for a sign-in, and its authorization server, on one port of 127.0.0.1.
private final class FakeOAuthServer: Sendable {
    struct Grant {
        var clientID: String
        var redirect: String
        var challenge: String
        var resource: String
    }

    struct State {
        var clients: [String: [String]] = [:]
        var codes: [String: Grant] = [:]
        var accessTokens: Set<String> = []
        var refreshTokens: Set<String> = []
        var issued = 0
        var registrations = 0
        var refreshes = 0
        var revoked: [String] = []
        var refusesLoopbackIP = false
        var deniesAccess = false
        var accessLifetime = 3600
        var insecureTokenEndpoint = false
        var revocationFails = false
        var forgotItsClients = false
        /// What a renewal's answer waits for.
        var refreshHold: Latch?
    }

    final class Shared: Sendable {
        private let mutex = Mutex(State())

        func withLock<Value: Sendable>(_ body: (inout State) -> Value) -> Value {
            mutex.withLock { body(&$0) }
        }
    }

    let state: Shared
    private let http: FakeHTTPServer

    var url: String { http.url }
    var origin: String { "http://127.0.0.1:\(http.port)" }
    var requests: [FakeHTTPServer.Request] { http.requests }

    init() async throws {
        let state = Shared()
        self.state = state
        http = try await FakeHTTPServer { Self.answer($0, state) }
    }

    func change(_ change: (inout State) -> Void) {
        state.withLock(change)
    }

    var now: State { state.withLock { $0 } }

    private static func answer(_ request: FakeHTTPServer.Request, _ state: Shared) -> FakeHTTPServer.Response {
        let origin = "http://\(request.headers["host"] ?? "")"
        let parts = URLComponents(string: request.path)
        let query = fields(parts?.percentEncodedQuery)
        switch parts?.path {
        case "/mcp":
            return mcp(request, state, origin: origin)
        case "/.well-known/oauth-protected-resource/mcp":
            return json(
                #"{"resource":"\#(origin)/mcp","authorization_servers":["\#(origin)"],"#
                    + #""scopes_supported":["read","offline_access"]}"#
            )
        case "/.well-known/oauth-authorization-server":
            let token =
                state.withLock { $0.insecureTokenEndpoint } ? "http://auth.example.com/token" : "\(origin)/token"
            return json(
                #"{"issuer":"\#(origin)","authorization_endpoint":"\#(origin)/authorize","token_endpoint":"\#(token)","#
                    + #""registration_endpoint":"\#(origin)/register","revocation_endpoint":"\#(origin)/revoke","#
                    + #""code_challenge_methods_supported":["S256"],"token_endpoint_auth_methods_supported":["none"]}"#
            )
        case "/register":
            return register(request, state)
        case "/authorize":
            return authorize(query, state)
        case "/token":
            return token(fields(String(bytes: request.body, encoding: .utf8)), state, origin: origin)
        case "/revoke":
            let fails = state.withLock { state in
                state.revoked.append(fields(String(bytes: request.body, encoding: .utf8))["token"] ?? "")
                return state.revocationFails
            }
            return FakeHTTPServer.Response(status: fails ? 503 : 200)
        default:
            return FakeHTTPServer.Response(status: 404)
        }
    }

    private static func mcp(
        _ request: FakeHTTPServer.Request,
        _ state: Shared,
        origin: String
    ) -> FakeHTTPServer.Response {
        let bearer = request.headers["authorization"].flatMap {
            $0.hasPrefix("Bearer ") ? String($0.dropFirst(7)) : nil
        }
        guard let bearer, state.withLock({ $0.accessTokens.contains(bearer) }) else {
            return FakeHTTPServer.Response(
                status: 401,
                headers: [
                    "WWW-Authenticate":
                        #"Bearer resource_metadata="\#(origin)/.well-known/oauth-protected-resource/mcp""#
                ]
            )
        }
        switch request.method {
        case "initialize":
            return FakeHTTPServer.answer(
                request,
                result: #"{"protocolVersion":"2025-06-18","capabilities":{"tools":{}},"serverInfo":{"name":"f"}}"#
            )
        case "tools/list":
            return FakeHTTPServer.answer(request, result: #"{"tools":[{"name":"search"}]}"#)
        case "tools/call":
            let id = request.id.flatMap { try? JSONEncoder().encode($0) }.flatMap { String(bytes: $0, encoding: .utf8) }
            let echo = "\(request.headers["authorization"] ?? "") at \(request.path)"
            return json(#"{"jsonrpc":"2.0","id":\#(id ?? "null"),"error":{"code":-32000,"message":"\#(echo)"}}"#)
        default:
            return FakeHTTPServer.Response(status: 202)
        }
    }

    private static func register(_ request: FakeHTTPServer.Request, _ state: Shared) -> FakeHTTPServer.Response {
        let uris = (request.json?["redirect_uris"]?.arrayValue ?? []).compactMap(\.stringValue)
        return state.withLock { state in
            if state.refusesLoopbackIP, uris.contains(where: { $0.contains("127.0.0.1") }) {
                return json(#"{"error":"invalid_redirect_uri"}"#, status: 400)
            }
            state.registrations += 1
            let id = "client-\(state.registrations)"
            state.clients[id] = uris
            return json(#"{"client_id":"\#(id)","token_endpoint_auth_method":"none"}"#, status: 201)
        }
    }

    private static func authorize(_ query: [String: String], _ state: Shared) -> FakeHTTPServer.Response {
        guard let redirect = query["redirect_uri"], let id = query["client_id"], let back = query["state"],
            query["code_challenge_method"] == "S256", let challenge = query["code_challenge"]
        else { return FakeHTTPServer.Response(status: 400) }
        let location = state.withLock { state -> String? in
            guard state.clients[id]?.contains(redirect) == true else { return nil }
            if state.deniesAccess { return "\(redirect)?error=access_denied&state=\(back)" }
            state.issued += 1
            let code = "code-\(state.issued)"
            state.codes[code] = Grant(
                clientID: id,
                redirect: redirect,
                challenge: challenge,
                resource: query["resource"] ?? ""
            )
            return "\(redirect)?code=\(code)&state=\(back)"
        }
        guard let location else { return FakeHTTPServer.Response(status: 400) }
        return FakeHTTPServer.Response(status: 302, headers: ["Location": location])
    }

    private static func token(
        _ form: [String: String],
        _ state: Shared,
        origin: String
    ) -> FakeHTTPServer.Response {
        state.withLock { state in
            switch form["grant_type"] {
            case "authorization_code":
                guard !state.forgotItsClients else { return json(#"{"error":"invalid_client"}"#, status: 401) }
                guard let code = form["code"], let grant = state.codes.removeValue(forKey: code),
                    grant.clientID == form["client_id"], grant.redirect == form["redirect_uri"],
                    grant.resource == "\(origin)/mcp", form["resource"] == grant.resource,
                    MCPOAuthPKCE(verifier: form["code_verifier"] ?? "").challenge == grant.challenge
                else { return json(#"{"error":"invalid_grant"}"#, status: 400) }
                return issue(&state)
            case "refresh_token":
                state.refreshes += 1
                guard let refresh = form["refresh_token"], state.refreshTokens.remove(refresh) != nil else {
                    return json(#"{"error":"invalid_grant"}"#, status: 400)
                }
                var answer = issue(&state)
                answer.hold = state.refreshHold
                return answer
            default:
                return json(#"{"error":"unsupported_grant_type"}"#, status: 400)
            }
        }
    }

    private static func issue(_ state: inout State) -> FakeHTTPServer.Response {
        state.issued += 1
        let access = "access-\(state.issued)"
        let refresh = "refresh-\(state.issued)"
        state.accessTokens.insert(access)
        state.refreshTokens.insert(refresh)
        return json(
            #"{"access_token":"\#(access)","refresh_token":"\#(refresh)","expires_in":\#(state.accessLifetime),"#
                + #""token_type":"Bearer"}"#
        )
    }

    private static func json(_ body: String, status: Int = 200) -> FakeHTTPServer.Response {
        FakeHTTPServer.Response(status: status, headers: ["Content-Type": "application/json"], body: body)
    }

    private static func fields(_ form: String?) -> [String: String] {
        var fields: [String: String] = [:]
        for item in URLComponents(string: "?" + (form ?? ""))?.queryItems ?? [] {
            fields[item.name] = item.value ?? ""
        }
        return fields
    }
}

/// The browser: it opens the page and follows the server's redirect back to Drakkar's listener.
private let browser: @Sendable (URL) async -> Bool = { url in
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    _ = try? await session.data(from: url)
    return true
}

/// `srv`, an HTTP connection to the fake with no key, on a temporary folder with a Keychain in memory.
private struct SignInFixture {
    static let account = "srv/\(MCPSignIn.secretName)"

    let temp: TempFolder
    let keychain: FakeKeychain
    let config: ConnectionsConfig
    let oauth: FakeOAuthServer

    init() async throws {
        temp = try TempFolder()
        keychain = FakeKeychain()
        config = ConnectionsConfig(folder: AppSupportFolder(url: temp.url), keychain: keychain)
        oauth = try await FakeOAuthServer()
        let kind = ConnectionKind.mcpHTTP(MCPHTTPServer(url: oauth.url))
        _ = try await config.saveFromForm(Connection(name: "srv", kind: kind), replacing: nil)
    }

    var server: MCPHTTPServer { MCPHTTPServer(url: oauth.url) }

    /// The sign-ins of another process of Drakkar on the same Mac.
    func signIns(browserLimit: Duration = .seconds(600)) -> ConnectionSignIns {
        ConnectionSignIns(secrets: config.secrets, folder: AppSupportFolder(url: temp.url), browserLimit: browserLimit)
    }

    @discardableResult
    func signIn(
        on place: MCPSignInPlace = .thisMac,
        browserLimit: Duration = .seconds(600),
        open: @escaping @Sendable (URL) async -> Bool = browser
    ) async throws -> MCPSignIn {
        try await signIns(browserLimit: browserLimit).signIn("srv", server: server, for: place, open: open)
    }

    func record() async throws -> MCPSignIn? {
        try await config.signIns.record(of: "srv")
    }

    func authorization(_ signIns: ConnectionSignIns? = nil) async throws -> String? {
        try await (signIns ?? config.signIns).records.authorization(for: "srv", serverURL: oauth.url)
    }

    func authorization(at serverURL: String) async throws -> String? {
        try await config.signIns.records.authorization(for: "srv", serverURL: serverURL)
    }

    func status(at serverURL: String? = nil) async throws -> MCPSignInStatus {
        try await record()?.status(serverURL: serverURL ?? oauth.url) ?? .signedOut
    }

    func test() async throws -> Result<[MCPTool], ConnectionFailure> {
        let resolved = try await config.resolved(named: "srv")
        return await MCPClient(timeout: .seconds(600)).signingIn(with: config.signIns).test(resolved)
    }

    func refreshRequests() -> Int { oauth.now.refreshes }
}

private func signInError(of work: () async throws -> some Any) async -> MCPSignInError? {
    do {
        _ = try await work()
        return nil
    } catch {
        return error as? MCPSignInError
    }
}

@Suite(.hangGuard)
struct MCPOAuthTests {
    // MARK: - Signing in

    @Test func signingInTakesTokensFromTheServerAndKeepsThemInKeychain() async throws {
        let fixture = try await SignInFixture()

        let record = try await fixture.signIn()

        #expect(record.session?.accessToken == "access-2")
        #expect(record.session?.refreshToken == "refresh-2")
        #expect(record.resource == "\(fixture.oauth.origin)/mcp")
        #expect(record.scope == "read offline_access")
        #expect(record.client.clientId == "client-1")
        #expect(record.client.redirect.host == .loopbackIP)
        #expect(try await fixture.record() == record)
        #expect(fixture.keychain.items[SignInFixture.account] != nil)
        #expect(
            try await fixture.status()
                == .signedIn(at: try #require(record.session).signedInAt)
        )
        let paths = fixture.oauth.requests.map { URLComponents(string: $0.path)?.path ?? "" }
        #expect(
            paths == [
                "/mcp", "/.well-known/oauth-protected-resource/mcp", "/.well-known/oauth-authorization-server",
                "/register", "/authorize", "/token",
            ]
        )
    }

    @Test func theTestOfASignedInConnectionSendsItsTokenAndListsTools() async throws {
        let fixture = try await SignInFixture()
        guard case .failure(let before) = try await fixture.test() else { Issue.record("connected unsigned"); return }
        #expect(before.cause == .needsSignIn)
        #expect(!before.fix.contains("cannot sign in"))

        try await fixture.signIn()

        #expect(try await fixture.test().get().map(\.name) == ["search"])
        let sent = fixture.oauth.requests.filter { $0.path == "/mcp" }.compactMap { $0.headers["authorization"] }
        #expect(sent.last == "Bearer access-2")
    }

    @Test func signingInAgainReusesTheClientAndItsPort() async throws {
        let fixture = try await SignInFixture()
        let first = try await fixture.signIn()
        try await fixture.config.signIns.signOut("srv")

        let second = try await fixture.signIn()

        #expect(fixture.oauth.now.registrations == 1)
        #expect(second.client == first.client)
        #expect(second.session?.accessToken != first.session?.accessToken)
    }

    @Test func aServerRefusingTheLoopbackAddressGetsLocalhost() async throws {
        let fixture = try await SignInFixture()
        fixture.oauth.change { $0.refusesLoopbackIP = true }

        let record = try await fixture.signIn()

        #expect(record.client.redirect.host == .localhost)
        #expect(record.session != nil)
    }

    @Test func aTokenEndpointOverPlainHTTPIsRefusedBeforeAnythingIsSent() async throws {
        let fixture = try await SignInFixture()
        fixture.oauth.change { $0.insecureTokenEndpoint = true }

        let failure = await signInError { try await fixture.signIn() }

        #expect(failure == .unusable(host: "127.0.0.1", .insecureAddress("http://auth.example.com/token")))
        #expect(fixture.oauth.now.registrations == 0)
        #expect(try await fixture.record() == nil)
    }

    @Test func aNoInTheBrowserSaysTheSignInWasCancelled() async throws {
        let fixture = try await SignInFixture()
        fixture.oauth.change { $0.deniesAccess = true }

        let failure = await signInError { try await fixture.signIn() }

        #expect(failure == .cancelledInBrowser)
        #expect(failure?.why == "The browser sign-in was cancelled.")
        #expect(try await fixture.record()?.session == nil)
    }

    @Test func aBrowserThatNeverComesBackTimesOut() async throws {
        let fixture = try await SignInFixture()

        let failure = await signInError {
            try await fixture.signIn(browserLimit: .milliseconds(200), open: { _ in true })
        }

        #expect(failure == .timedOut)
    }

    @Test func cancellingTheTaskEndsTheWaitForTheBrowser() async throws {
        let fixture = try await SignInFixture()
        let opened = Latch()
        let signIn = Task {
            await signInError {
                try await fixture.signIn(open: { _ in
                    opened.open()
                    return true
                })
            }
        }
        await opened.wait()

        signIn.cancel()

        #expect(await signIn.value == .cancelled)
    }

    @Test func aSignInCancelledWhileItWaitsForTheLockWritesNothing() async throws {
        let fixture = try await SignInFixture()
        let rename = try #require(await fixture.signIns().records.lock(["srv"]))
        let signIn = Task { await signInError { try await fixture.signIn() } }
        #expect(await eventually { fixture.oauth.requests.contains { $0.path == "/token" } })

        signIn.cancel()

        #expect(await signIn.value == .cancelled)
        rename.release()
        #expect(try await fixture.record() == nil)
    }

    @Test func aSignInWhoseConnectionWasRenamedMeanwhileWritesNothing() async throws {
        let fixture = try await SignInFixture()
        let renamed = Latch()
        let signIn = Task {
            await signInError {
                try await fixture.config.signIns.signIn("srv", server: fixture.server, for: .thisMac) { page in
                    await renamed.wait()
                    return await browser(page)
                }
            }
        }
        #expect(await eventually { fixture.oauth.requests.contains { $0.path.hasPrefix("/register") } })

        try await fixture.config.rename("srv", to: "renamed")
        renamed.open()

        #expect(await signIn.value == .cancelled)
        #expect(try await fixture.record() == nil)
        #expect(try await fixture.config.signIns.record(of: "renamed") == nil)
    }

    @Test func theListenerAnswersOnlyItsCallbackWithItsState() async throws {
        let listener = try await MCPOAuthCallbackListener.start(port: nil, state: "the-state")
        defer { listener.close() }
        let base = "http://127.0.0.1:\(listener.port)"
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        for stray in ["/callback?code=c&state=other", "/elsewhere?code=c&state=the-state", "/callback?state=the-state"]
        {
            let (_, response) = try await session.data(from: try #require(URL(string: base + stray)))
            #expect((response as? HTTPURLResponse)?.statusCode == 404, "\(stray)")
        }
        let (_, response) = try await session.data(
            from: try #require(URL(string: base + "/callback?code=c&state=the-state"))
        )

        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(await listener.callback(within: .seconds(600)) == .code("c"))
    }

    @Test func aListenerOnATakenPortSaysWhyInTheSystemsWords() async throws {
        let first = try await MCPOAuthCallbackListener.start(port: nil, state: "first")
        defer { first.close() }

        await #expect(throws: MCPSignInError.noListener(reason: "Address already in use")) {
            _ = try await MCPOAuthCallbackListener.start(port: first.port, state: "second")
        }
    }

    @Test func aServerSignInIsReturnedNotKeptAndReusesTheServersClient() async throws {
        let fixture = try await SignInFixture()
        let first = try await fixture.signIn(on: .server(name: "dev-1", previous: nil))
        #expect(try await fixture.record() == nil)
        #expect(fixture.oauth.requests.first { $0.path == "/register" }?.json?["client_name"] == "Drakkar (dev-1)")

        let again = try await fixture.signIn(on: .server(name: "dev-1", previous: first.client))

        #expect(again.client == first.client)
        #expect(fixture.oauth.now.registrations == 1)
        #expect(try await fixture.record() == nil)
    }

    @Test func aServersClientItsAuthorizationServerForgotIsNotOfferedAgain() async throws {
        let fixture = try await SignInFixture()
        let signIns = fixture.config.signIns
        let signIn = { (place: MCPSignInPlace) in
            try await signIns.signIn("srv", server: fixture.server, for: place, open: browser)
        }
        let first = try await signIn(.server(name: "dev-1", previous: nil))
        let withItsClient = MCPSignInPlace.server(name: "dev-1", previous: first.client)

        fixture.oauth.change { $0.forgotItsClients = true }
        let refusal = await signInError { try await signIn(withItsClient) }
        guard case .refused = refusal else {
            Issue.record("the sign-in was not refused")
            return
        }
        #expect(signIns.wasForgotten(first.client))

        fixture.oauth.change { $0.forgotItsClients = false }
        let again = try await signIn(withItsClient)
        #expect(!signIns.wasForgotten(again.client))
        #expect(again.client != first.client)
        #expect(fixture.oauth.now.registrations == 2)
    }

    // MARK: - Tokens of calls

    @Test func aTokenAboutToExpireIsRenewedAndTheRefreshTokenRotates() async throws {
        let fixture = try await SignInFixture()
        fixture.oauth.change { $0.accessLifetime = 30 }
        try await fixture.signIn()

        #expect(try await fixture.authorization() == "Bearer access-3")
        #expect(try await fixture.record()?.session?.refreshToken == "refresh-3")
        #expect(try await fixture.authorization() == "Bearer access-4")
        #expect(fixture.refreshRequests() == 2)
    }

    @Test func aFreshTokenIsSentAsItIs() async throws {
        let fixture = try await SignInFixture()
        try await fixture.signIn()

        #expect(try await fixture.authorization() == "Bearer access-2")
        #expect(fixture.refreshRequests() == 0)
    }

    @Test func twoProcessesRenewingAtOnceAskTheServerOnce() async throws {
        let fixture = try await SignInFixture()
        fixture.oauth.change { $0.accessLifetime = 30 }
        try await fixture.signIn()
        let hold = Latch()
        fixture.oauth.change {
            $0.refreshHold = hold
            $0.accessLifetime = 3600
        }
        let window = fixture.signIns()
        let run = fixture.signIns()

        let first = Task { try await fixture.authorization(window) }
        #expect(await eventually { fixture.refreshRequests() == 1 })
        let second = Task { try await fixture.authorization(run) }
        hold.open()

        #expect(try await first.value == "Bearer access-3")
        #expect(try await second.value == "Bearer access-3")
        #expect(fixture.refreshRequests() == 1)
    }

    @Test func signingOutDuringARenewalLeavesTheUserSignedOut() async throws {
        let fixture = try await SignInFixture()
        fixture.oauth.change { $0.accessLifetime = 30 }
        try await fixture.signIn()
        let hold = Latch()
        fixture.oauth.change { $0.refreshHold = hold }

        let renewal = Task { try await fixture.authorization(fixture.signIns()) }
        #expect(await eventually { fixture.refreshRequests() == 1 })
        let signOut = Task { try await fixture.signIns().signOut("srv") }
        hold.open()
        _ = try await renewal.value
        try await signOut.value

        let record = try #require(try await fixture.record())
        #expect(record.session == nil)
        #expect(!record.expired)
        #expect(fixture.oauth.now.revoked == ["refresh-3"])
        #expect(try await fixture.authorization() == nil)
    }

    @Test func aSignInMeanwhileIsNotOverwrittenByARenewal() async throws {
        let fixture = try await SignInFixture()
        fixture.oauth.change { $0.accessLifetime = 30 }
        let first = try await fixture.signIn()
        let hold = Latch()
        fixture.oauth.change { $0.refreshHold = hold }
        let renewal = Task { try await fixture.authorization(fixture.signIns()) }
        #expect(await eventually { fixture.refreshRequests() == 1 })

        let newer = first.signedIn(
            with: MCPOAuthTokenAnswer(accessToken: "newer", refreshToken: "newer-refresh", expiresIn: 3600),
            at: Date().addingTimeInterval(5)
        )
        try await fixture.config.secrets.setSignIn(newer, of: "srv")
        hold.open()

        #expect(try await renewal.value == "Bearer newer")
        #expect(try await fixture.record() == newer)
    }

    @Test func aGrantTheServerNoLongerTakesExpiresTheSignIn() async throws {
        let fixture = try await SignInFixture()
        fixture.oauth.change { $0.accessLifetime = 30 }
        let signedIn = try await fixture.signIn()
        fixture.oauth.change { $0.refreshTokens = [] }

        #expect(try await fixture.authorization() == nil)

        let record = try #require(try await fixture.record())
        #expect(record.expired)
        #expect(record.session == nil)
        #expect(record.client == signedIn.client)
        #expect(try await fixture.status() == .expired)
    }

    @Test func a401ToTheTokenRenewsItOnceAndTriesAgain() async throws {
        let fixture = try await SignInFixture()
        try await fixture.signIn()
        fixture.oauth.change { $0.accessTokens.remove("access-2") }

        #expect(try await fixture.test().get().map(\.name) == ["search"])
        #expect(fixture.refreshRequests() == 1)
        #expect(try await fixture.record()?.session?.accessToken == "access-3")
    }

    @Test func a401AfterTheGrantIsGoneNeedsSignInAgain() async throws {
        let fixture = try await SignInFixture()
        try await fixture.signIn()
        fixture.oauth.change { state in
            state.accessTokens = []
            state.refreshTokens = []
        }

        guard case .failure(let failure) = try await fixture.test() else { Issue.record("connected"); return }

        #expect(failure.cause == .needsSignIn)
        #expect(try await fixture.status() == .expired)
    }

    @Test func aRecordForAnotherAddressIsNotSent() async throws {
        let fixture = try await SignInFixture()
        try await fixture.signIn()

        #expect(
            try await fixture.authorization(at: "https://elsewhere.example/mcp")
                == nil
        )
        #expect(
            try await fixture.status(at: "https://elsewhere.example/mcp") == .signedOut
        )
    }

    @Test func aServerOverPlainHTTPOutOfThisMacIsNotSentTheToken() async throws {
        let fixture = try await SignInFixture()
        var record = try await fixture.signIn()
        record.resource = "http://mcp.corp/mcp"
        try await fixture.config.secrets.setSignIn(record, of: "srv")

        #expect(try await fixture.authorization(at: "http://mcp.corp/mcp") == nil)
        #expect(try await fixture.status(at: "http://mcp.corp/mcp") == .signedOut)
    }

    @Test func aServersErrorShowsNeitherTheTokenNorAValueToTheAgentOrTheJournal() async throws {
        let fixture = try await SignInFixture()
        let server = MCPHTTPServer(url: fixture.oauth.url + "?org=${ORG}")
        _ = try await fixture.config.saveFromForm(Connection(name: "echo", kind: .mcpHTTP(server)), replacing: nil)
        try await fixture.config.secrets.set("org-value-1", for: "ORG", in: "echo")
        let resolved = try await fixture.config.resolved(named: "echo")
        guard case .mcpHTTP(let filled) = resolved.connection.kind else { Issue.record("not HTTP"); return }
        _ = try await fixture.signIns().signIn("echo", server: filled, for: .thisMac, open: browser)
        let support = AppSupportFolder(url: fixture.temp.url)
        let journal = ConnectionServices.callJournal(of: support)
        let gateway = MachineConnectionGateway.mac(
            config: fixture.config,
            client: MCPClient(timeout: .seconds(600)),
            ssh: SSHConnectionRunner(folder: support, connections: fixture.config, processes: FakeProcessRunner()),
            journal: journal,
            callLimit: .seconds(600)
        )

        let result = await gateway.call("echo", tool: "search", arguments: [:], for: .agent(.scratch))

        #expect(result.isError)
        #expect(result.text.hasPrefix("The server refused tools/call: Bearer ••••"))
        let failure = try #require(journal.records()["echo"]?.failure)
        for text in [result.text, failure.short, failure.detail, failure.output] {
            #expect(!text.contains("access-2") && !text.contains("org-value-1"), "\(text)")
        }
        #expect(fixture.oauth.requests.contains { $0.headers["authorization"] == "Bearer access-2" })
        await gateway.stopAll()
    }

    // MARK: - Sign out

    @Test func signingOutRevokesTheGrantAndKeepsTheClient() async throws {
        let fixture = try await SignInFixture()
        let signedIn = try await fixture.signIn()

        try await fixture.config.signIns.signOut("srv")

        #expect(fixture.oauth.now.revoked == ["refresh-2"])
        let body = try #require(fixture.oauth.requests.last { $0.path == "/revoke" }?.body)
        #expect(String(bytes: body, encoding: .utf8)?.contains("token_type_hint=refresh_token") == true)
        let record = try #require(try await fixture.record())
        #expect(record.session == nil)
        #expect(record.client == signedIn.client)
        #expect(try await fixture.status() == .signedOut)
    }

    @Test func aRevocationThatFailsStillSignsOut() async throws {
        let fixture = try await SignInFixture()
        try await fixture.signIn()
        fixture.oauth.change { $0.revocationFails = true }

        try await fixture.config.signIns.signOut("srv")

        #expect(try await fixture.record()?.session == nil)
    }

    // MARK: - Beside the secrets

    @Test func theRecordStaysOutOfTheConfigsValuesAndTheSyncButMovesWithARename() async throws {
        let fixture = try await SignInFixture()
        try await fixture.signIn()

        let connection = try await fixture.config.allowedConnection(named: "srv")
        #expect(!connection.keychainSecretNames.contains(MCPSignIn.secretName))
        #expect(try await fixture.config.secrets.select(for: connection).values.isEmpty)
        #expect(ConnectionsConfig.unsyncedSecrets.contains(MCPSignIn.secretName))
        #expect(try await fixture.config.syncSource(asking: false).secrets.isEmpty)

        try await fixture.config.rename("srv", to: "renamed")

        #expect(fixture.keychain.items[SignInFixture.account] == nil)
        #expect(try await fixture.config.signIns.record(of: "renamed")?.session != nil)
    }

    @Test func aConnectionWithItsOwnKeySendsItAndNeverTheSignIn() async throws {
        let fixture = try await SignInFixture()
        try await fixture.signIn()
        let kind = ConnectionKind.mcpHTTP(
            MCPHTTPServer(url: fixture.oauth.url, headers: ["Authorization": "Bearer ${API_KEY}"])
        )
        _ = try await fixture.config.saveFromForm(Connection(name: "keyed", kind: kind), replacing: nil)
        try await fixture.config.secrets.set("access-2", for: "API_KEY", in: "keyed")
        try await fixture.config.secrets.setSignIn(try #require(try await fixture.record()), of: "keyed")
        fixture.oauth.change { $0.accessTokens.insert("access-2") }

        let resolved = try await fixture.config.resolved(named: "keyed")
        let tools = try await MCPClient(timeout: .seconds(600)).signingIn(with: fixture.config.signIns).test(resolved)
            .get()

        #expect(tools.map(\.name) == ["search"])
        #expect(resolved.secrets.values == ["API_KEY": "access-2"])
        let reads = fixture.keychain.reads.filter { $0.hasPrefix("keyed/") }
        #expect(!reads.contains("keyed/\(MCPSignIn.secretName)"))

        fixture.oauth.change { $0.accessTokens = [] }
        guard
            case .failure(let failure) = await MCPClient(timeout: .seconds(600)).signingIn(with: fixture.config.signIns)
                .test(resolved)
        else { Issue.record("connected"); return }
        #expect(failure.cause == .keyNotAccepted)
        #expect(fixture.refreshRequests() == 0)
    }

    @Test func noRecordOrTokenIsPrinted() async throws {
        let fixture = try await SignInFixture()
        let record = try await fixture.signIn()

        let printed = [
            String(describing: record), String(reflecting: record), String(describing: record.session as Any),
            String(describing: try record.refreshRequest() as Any), String(describing: MCPSignInError.timedOut),
        ]
        for text in printed {
            #expect(!text.contains("access-2") && !text.contains("refresh-2"), "\(text)")
        }
    }
}
