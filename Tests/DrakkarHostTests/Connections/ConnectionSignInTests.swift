import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// A server's own sign-ins: kept apart from what the Mac syncs, renewed by whichever process calls, one change at a
/// time, and told to the clients in the `connectionSignIns` topic.
@Suite(.hangGuard)
struct ConnectionSignInTests {
    private static let url = "https://mcp.example.test/v2/mcp"
    private static let tokenEndpoint = "https://auth.example.test/oauth/token"
    private static let revocationEndpoint = "https://auth.example.test/oauth/revoke"
    private static let now = Date(timeIntervalSince1970: 1_763_560_920)
    private static let atlassian = SyncedConnection(
        name: "atlassian",
        definition: ["name": "atlassian", "kind": "mcp", "server": ["url": .string(url)]],
        binding: .none
    )

    /// A sign-in to ``url`` with `access`, its access token good for an hour from `signedInAt` unless `expiresAt`.
    private static func record(
        access: String = "access-1",
        refresh: String = "refresh-1",
        signedInAt: Date = now,
        expiresAt: Date? = nil,
        revokes: Bool = true
    ) -> MCPSignIn {
        MCPSignIn(
            client: MCPOAuthClient(
                issuer: "https://auth.example.test",
                clientId: "client-1",
                redirect: MCPOAuthRedirect(port: 50_123)
            ),
            resource: url,
            scope: "read:me offline_access",
            tokenEndpoint: tokenEndpoint,
            revocationEndpoint: revokes ? revocationEndpoint : nil,
            session: MCPOAuthSession(
                accessToken: access,
                refreshToken: refresh,
                expiresAt: expiresAt ?? signedInAt.addingTimeInterval(3600),
                signedInAt: signedInAt
            )
        )
    }

    private static let tokens = FakeCurl.Answer(
        status: 200,
        body: #"{"access_token":"fresh","token_type":"Bearer","expires_in":3600,"refresh_token":"refresh-2"}"#
    )

    private static func client(of host: InProcessHost) async throws -> HostClient {
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: "sign-in-tests-\(UUID())", name: "Sign-in tests"),
                requiresExactBuild: true
            ),
            configuration: .linuxTests
        )
        try await client.connect(over: await host.connect())
        return client
    }

    // MARK: - What the Mac asks

    @Test("A client its authorization server forgot is offered no more, after a restart of the host too")
    func clientUnknown() async throws {
        let temp = try TempFolder()
        let folder = temp.url.appending(path: ConnectionStore.folderName)
        let first = InProcessHost(role: .server, connections: ConnectionStore(folder: folder, log: .silent))
        let connections = HostConnections(client: try await Self.client(of: first))
        try await connections.put(Self.atlassian)
        try await connections.putSignIn(Self.record(), of: "atlassian")

        try await connections.noteClientUnknown("client-of-another-sign-in", of: "atlassian")
        #expect(try await connections.signIns().first?.client?.clientId == "client-1")

        try await connections.noteClientUnknown("client-1", of: "atlassian")
        let restarted = InProcessHost(role: .server, connections: ConnectionStore(folder: folder, log: .silent))
        for host in [first, restarted] {
            let kept = try #require(try await HostConnections(client: Self.client(of: host)).signIns().first)
            #expect(kept.client == nil)
            #expect(kept.status == .signedIn(at: Self.now))
        }

        try await connections.noteClientUnknown("client-1", of: "none-kept")
        await #expect(throws: HostError.refused(.invalidName)) {
            try await connections.noteClientUnknown("client-1", of: "../atlassian")
        }
    }

    @Test("A sync leaves the sign-in be; rename moves it; Sign out and delete revoke it and keep the client")
    func keptApart() async throws {
        let temp = try TempFolder()
        let folder = temp.url.appending(path: ConnectionStore.folderName)
        let curl = FakeCurl { request in
            request.url == Self.revocationEndpoint ? FakeCurl.Answer(status: 200) : FakeCurl.Answer(status: 500)
        }
        let store = ConnectionStore(folder: folder, log: .silent)
        let host = InProcessHost(role: .server, platform: InProcessHost.platform(processes: curl), connections: store)
        let client = try await Self.client(of: host)
        let connections = HostConnections(client: client)
        let other = SyncedConnection(
            name: "logs",
            definition: ["name": "logs", "kind": "mcp", "server": ["url": "https://logs.example.test/mcp?key=${KEY}"]],
            binding: .none
        )
        try await ConnectionsSync.bring(connections, to: ConnectionsSource(connections: [Self.atlassian], secrets: [:]))
        try await connections.putSignIn(Self.record(), of: "atlassian")

        let report = try await ConnectionsSync.bring(
            connections,
            to: ConnectionsSource(
                connections: [Self.atlassian, other],
                secrets: [SecretKey(connection: "logs", name: "KEY"): "k"]
            )
        )
        #expect(report.put == ["logs"])
        let signedIn = ConnectionSignInState(connection: "atlassian", record: Self.record(), serverURL: Self.url)
        #expect(try await connections.signIns() == [signedIn])
        let file = folder.appending(path: "sign-ins/atlassian.json")
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try await connections.secrets().map(\.key) == [SecretKey(connection: "logs", name: "KEY")])

        // The Mac renames it before the sync, which would remove the old name with what it holds.
        var renamed = Self.atlassian
        renamed.name = "work.atlassian"
        try await connections.renameSignIn(from: "atlassian", to: "work.atlassian")
        try await ConnectionsSync.bring(
            connections,
            to: ConnectionsSource(connections: [renamed, other], secrets: [:])
        )
        #expect(try await connections.signIns().map(\.connection) == ["work.atlassian"])
        #expect(!FileManager.default.fileExists(atPath: file.path))

        try await connections.deleteSignIn(of: "work.atlassian")
        let revocation = try #require(curl.requests.last)
        #expect(revocation.url == Self.revocationEndpoint)
        #expect(revocation.body.contains("token=refresh-1"))
        #expect(!revocation.arguments.contains { $0.contains("refresh-1") })
        let signedOut = try #require(try await connections.signIns().first)
        #expect(signedOut.status == .signedOut)
        #expect(signedOut.client?.clientId == "client-1")

        try await connections.putSignIn(Self.record(access: "access-2", refresh: "refresh-2"), of: "work.atlassian")
        try await ConnectionsSync.bring(connections, to: ConnectionsSource(connections: [other], secrets: [:]))
        #expect(await eventually { curl.requests.contains { $0.body.contains("token=refresh-2") } })
        let deleted = try #require(await store.signIns.signIn(of: "work.atlassian"))
        #expect(deleted.session == nil && !deleted.expired)
        #expect(deleted.client == Self.record().client)
        let kept = try String(contentsOf: folder.appending(path: "sign-ins/work.atlassian.json"), encoding: .utf8)
        #expect(!kept.contains("access-2") && !kept.contains("refresh-2"))
        let gone = ConnectionSignInState(connection: "work.atlassian", status: .signedOut, client: deleted.client)
        #expect(try await connections.signIns() == [gone])
        await client.disconnect()
    }

    @Test("A connection that comes back signs in with the client it had; a slow revocation holds up no deletion")
    func clientOutlivesDeletion() async throws {
        let temp = try TempFolder()
        let store = ConnectionStore(folder: temp.url.appending(path: ConnectionStore.folderName), log: .silent)
        try await store.put(Self.atlassian)
        try await store.signIns.setSignIn(Self.record(), of: "atlassian")

        let held = HeldPoster(answer: FakeCurl.Answer(status: 200))
        let background = TaskBag()
        try await store.delete(["atlassian"])
        try await store.machineSignIns(poster: held).signOutDeleted(["atlassian"], revoking: background)
        await held.started()
        #expect(!background.isEmpty)
        #expect(try await store.list().isEmpty)
        #expect(await store.signIns.signIn(of: "atlassian")?.session == nil)

        try await store.put(Self.atlassian)
        let client = Self.record().client
        let back = ConnectionSignInState(connection: "atlassian", status: .signedOut, client: client)
        #expect(await store.signInStates() == [back])
        let record = try #require(await store.signIns.signIn(of: "atlassian"))
        #expect(record.reusableClient(issuer: client.issuer) == client)
        held.release()
        await background.ended()
    }

    @Test("A broken or older sign-in is set aside under a hidden name, never read as a connection's; a newer stays")
    func keptBesideHidden() async throws {
        let temp = try TempFolder()
        let folder = temp.url.appending(path: "connections/sign-ins")
        let signIns = SignInFiles(folder: folder, log: .silent)
        try await signIns.setSignIn(Self.record(access: "dotted"), of: "api.v1")
        let api = folder.appending(path: "api.json")
        try Data("not json".utf8).write(to: api)
        try await signIns.setSignIn(Self.record(), of: "api")
        try Data(#"{"version":0}"#.utf8).write(to: api)
        #expect(await signIns.signIn(of: "api") == nil)
        try await signIns.setSignIn(Self.record(), of: "api")

        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        let files = Set(names.filter { $0.hasSuffix(".json") })
        #expect(files == [".api.broken.json", ".api.v0.old.json", "api.json", "api.v1.json"])
        #expect(try Data(contentsOf: folder.appending(path: ".api.broken.json")) == Data("not json".utf8))
        let records = await signIns.records()
        #expect(records == ["api": Self.record(), "api.v1": Self.record(access: "dotted")])

        let newer = Data(#"{"version":2}"#.utf8)
        try newer.write(to: api)
        await #expect(throws: HostError.internal) { try await signIns.setSignIn(Self.record(), of: "api") }
        await #expect(throws: HostError.internal) { try await signIns.moveSignIn(from: "api.v1", to: "api") }
        #expect(try Data(contentsOf: api) == newer)
        #expect(await signIns.signIn(of: "api.v1") == Self.record(access: "dotted"))
    }

    private static func process(in folder: URL, at now: Date, poster: any SignInPoster) -> ServerSignIns {
        MachineSignIns(
            store: SignInFiles(folder: folder, log: .silent),
            locks: SignInLocks(folder: folder) { try? SignInFiles.makePrivateFolder($0) },
            poster: poster,
            log: .silent,
            now: { now }
        )
    }

    // MARK: - One change at a time

    @Test("A sign-in put while another process renews is not written over; a Sign out then is not undone")
    func changesDuringRenewal() async throws {
        let temp = try TempFolder()
        let folder = temp.url.appending(path: "connections/sign-ins")
        let later = Self.now.addingTimeInterval(7200)
        let held = HeldPoster(answer: Self.tokens)
        let revocations = FakePoster(answer: FakeCurl.Answer(status: 200))
        let renewing = Self.process(in: folder, at: later, poster: held)
        let other = Self.process(in: folder, at: later, poster: revocations)
        _ = try await renewing.keep(Self.record(), of: "atlassian")

        let renewal = Task { try await renewing.authorization(for: "atlassian", serverURL: Self.url) }
        await held.started()
        let again = Self.record(access: "access-9", signedInAt: later)
        let put = Task { try await other.keep(again, of: "atlassian") }
        held.release()
        #expect(try await renewal.value == "Bearer fresh")
        _ = try await put.value
        #expect(try await renewing.record(of: "atlassian") == again)

        _ = try await renewing.keep(Self.record(), of: "atlassian")
        let heldAgain = HeldPoster(answer: Self.tokens)
        let renewingAgain = Self.process(in: folder, at: later, poster: heldAgain)
        let second = Task { try await renewingAgain.authorization(for: "atlassian", serverURL: Self.url) }
        await heldAgain.started()
        let signOut = Task { try await other.signOut("atlassian") }
        heldAgain.release()
        _ = try await second.value
        try await signOut.value
        let record = try #require(try await renewing.record(of: "atlassian"))
        #expect(record.session == nil && !record.expired)
        #expect(revocations.bodies == ["token=refresh-2&token_type_hint=refresh_token&client_id=client-1"])
    }

    @Test("Two processes due to renew at once ask the server once")
    func oneRenewal() async throws {
        let temp = try TempFolder()
        let folder = temp.url.appending(path: "connections/sign-ins")
        let later = Self.now.addingTimeInterval(7200)
        let poster = FakePoster(answer: Self.tokens, delay: .milliseconds(200))
        let first = Self.process(in: folder, at: later, poster: poster)
        let second = Self.process(in: folder, at: later, poster: poster)
        _ = try await first.keep(Self.record(), of: "atlassian")
        async let one = first.authorization(for: "atlassian", serverURL: Self.url)
        async let two = second.authorization(for: "atlassian", serverURL: Self.url)
        #expect(try await [one, two] == ["Bearer fresh", "Bearer fresh"])
        #expect(poster.bodies.count == 1)
        #expect(try await second.record(of: "atlassian")?.session?.refreshToken == "refresh-2")
    }

    // MARK: - Calls

    private struct Server {
        var gateway: MachineConnectionGateway
        var store: ConnectionStore
        var journal: ConnectionCallJournal
    }

    /// A gateway of a server that keeps `connection` and its sign-in `record`, its `curl` answered by `curl`.
    private static func gateway(
        _ record: MCPSignIn,
        curl: FakeCurl,
        in temp: TempFolder,
        now: Date = now,
        connection: SyncedConnection = atlassian
    ) async throws -> Server {
        let store = ConnectionStore(folder: temp.url.appending(path: "connections"), log: .silent, now: { now })
        try await store.put(connection)
        try await store.signIns.setSignIn(record, of: "atlassian")
        let journal = ConnectionCallJournal(inMachineFolder: temp.url.appending(path: "machine"), log: .silent)
        let gateway = MachineConnectionGateway.server(
            connections: ServerAutomationConnections(store: store, program: "/bin/false", log: .silent),
            processes: curl,
            environment: [:],
            folder: temp.url,
            home: temp.url.path(percentEncoded: false),
            journal: journal,
            callLimit: .seconds(30)
        )
        return Server(gateway: gateway, store: store, journal: journal)
    }

    private static let caller = ConnectionCaller.automation(tools: ["atlassian.search"])

    @Test("A 401 renews the sign-in once and the call goes on; the token's body goes through stdin, not argv")
    func renewedOn401() async throws {
        let temp = try TempFolder()
        let curl = FakeCurl { request in
            if request.url == Self.tokenEndpoint { return Self.tokens }
            return request.headers["Authorization"] == "Bearer fresh" ? FakeMCP.answer(request) : .init(status: 401)
        }
        let server = try await Self.gateway(Self.record(access: "stale"), curl: curl, in: temp)
        let (gateway, store, journal) = (server.gateway, server.store, server.journal)

        let result = await gateway.call("atlassian", tool: "search", arguments: [:], for: Self.caller)
        #expect(!result.isError)
        #expect(result.text == "found")
        let renewals = curl.requests.filter { $0.url == Self.tokenEndpoint }
        #expect(renewals.count == 1)
        #expect(renewals.first?.body.contains("refresh_token=refresh-1") == true)
        #expect(!curl.requests.flatMap(\.arguments).contains { $0.contains("refresh-1") || $0.contains("fresh") })
        let record = try #require(await store.signIns.signIn(of: "atlassian"))
        #expect(record.session?.accessToken == "fresh")
        #expect(record.session?.refreshToken == "refresh-2")
        #expect(journal.records()["atlassian"]?.failure == nil)
        await gateway.stopAll()
    }

    @Test("An access token due to expire is renewed before the call")
    func renewedWhenDue() async throws {
        let temp = try TempFolder()
        let curl = FakeCurl { request in
            if request.url == Self.tokenEndpoint { return Self.tokens }
            return request.headers["Authorization"] == "Bearer fresh" ? FakeMCP.answer(request) : .init(status: 401)
        }
        let due = Self.record(expiresAt: Self.now.addingTimeInterval(30))
        let gateway = try await Self.gateway(due, curl: curl, in: temp).gateway
        let result = await gateway.call("atlassian", tool: "search", arguments: [:], for: Self.caller)
        #expect(result.text == "found")
        #expect(curl.requests.first?.url == Self.tokenEndpoint)
        #expect(!curl.requests.contains { $0.url == Self.url && $0.headers["Authorization"] != "Bearer fresh" })
        await gateway.stopAll()
    }

    @Test("A server that keeps refusing needs sign-in, not a key; a grant gone leaves it expired; no token shows")
    func needsSignIn() async throws {
        let temp = try TempFolder()
        let curl = FakeCurl { request in
            if request.url == Self.tokenEndpoint { return Self.tokens }
            return FakeCurl.Answer(status: 401, body: "no entry for \(request.headers["Authorization"] ?? "")")
        }
        let server = try await Self.gateway(Self.record(access: "stale"), curl: curl, in: temp)
        let (gateway, journal) = (server.gateway, server.journal)
        let result = await gateway.call("atlassian", tool: "search", arguments: [:], for: Self.caller)
        #expect(result.isError)
        #expect(result.text == "The server needs sign-in: ask the user to sign in in Settings › Connections.")
        #expect(journal.records()["atlassian"]?.failure?.cause == .needsSignIn)
        #expect(curl.requests.filter { $0.url == Self.tokenEndpoint }.count == 1)

        let refusing = FakeCurl { request in
            if request.url == Self.tokenEndpoint {
                return FakeCurl.Answer(status: 400, body: #"{"error":"invalid_grant"}"#)
            }
            return FakeCurl.Answer(status: 401)
        }
        let other = try TempFolder()
        let refusingServer = try await Self.gateway(Self.record(access: "stale"), curl: refusing, in: other)
        let (expiring, store) = (refusingServer.gateway, refusingServer.store)
        let refused = await expiring.call("atlassian", tool: "search", arguments: [:], for: Self.caller)
        #expect(refused.isError)
        let record = try #require(await store.signIns.signIn(of: "atlassian"))
        #expect(record.expired && record.session == nil)
        #expect(await store.signInStates().first?.status == .expired)
        await gateway.stopAll()
        await expiring.stopAll()
    }

    @Test("A server over plain http out of this machine is never sent the token")
    func noTokenInTheClear() async throws {
        let temp = try TempFolder()
        let url = "http://mcp.corp/mcp"
        let curl = FakeCurl { request in
            request.headers["Authorization"] == nil ? .init(status: 401) : FakeMCP.answer(request)
        }
        var record = Self.record()
        record.resource = url
        let plain = SyncedConnection(
            name: "atlassian",
            definition: ["name": "atlassian", "kind": "mcp", "server": ["url": .string(url)]],
            binding: .none
        )
        let gateway = try await Self.gateway(record, curl: curl, in: temp, connection: plain).gateway
        let result = await gateway.call("atlassian", tool: "search", arguments: [:], for: Self.caller)
        #expect(result.isError)
        #expect(!curl.requests.isEmpty)
        #expect(curl.requests.allSatisfy { $0.headers["Authorization"] == nil })
        await gateway.stopAll()
    }

    @Test("A 401 refused the key only when a header names one; a name in the address still asks for a sign-in")
    func keyIsAHeader() async throws {
        let curl = FakeCurl { request in
            request.url == Self.tokenEndpoint ? Self.tokens : FakeCurl.Answer(status: 401)
        }
        let address = "https://mcp.example.test/${ORG}/mcp"
        var record = Self.record()
        record.resource = "https://mcp.example.test/acme/mcp"
        let inAddress = SyncedConnection(
            name: "atlassian",
            definition: ["name": "atlassian", "kind": "mcp", "server": ["url": .string(address)]],
            binding: .none
        )
        let temp = try TempFolder()
        let signedIn = try await Self.gateway(record, curl: curl, in: temp, connection: inAddress)
        try await signedIn.store.putSecret(SecretKey(connection: "atlassian", name: "ORG"), value: "acme", stamp: "1")
        _ = await signedIn.gateway.call("atlassian", tool: "search", arguments: [:], for: Self.caller)
        #expect(signedIn.journal.records()["atlassian"]?.failure?.cause == .needsSignIn)
        #expect(curl.requests.contains { $0.headers["Authorization"] == "Bearer access-1" })
        await signedIn.gateway.stopAll()

        let keyCurl = FakeCurl { _ in FakeCurl.Answer(status: 401) }
        let inHeader = SyncedConnection(
            name: "atlassian",
            definition: [
                "name": "atlassian", "kind": "mcp",
                "server": ["url": .string(Self.url), "headers": ["X-Api-Key": "${API_KEY}"]],
            ],
            binding: .none
        )
        let other = try TempFolder()
        let keyed = try await Self.gateway(Self.record(), curl: keyCurl, in: other, connection: inHeader)
        try await keyed.store.putSecret(SecretKey(connection: "atlassian", name: "API_KEY"), value: "k", stamp: "1")
        _ = await keyed.gateway.call("atlassian", tool: "search", arguments: [:], for: Self.caller)
        #expect(keyed.journal.records()["atlassian"]?.failure?.cause == .keyNotAccepted)
        #expect(keyCurl.requests.allSatisfy { $0.headers["Authorization"] == nil })
        await keyed.gateway.stopAll()
    }

    // MARK: - The topic

    @Test("The sign-ins have a topic of their own beside the last calls; a run's renewal is told as it lands")
    func topic() async throws {
        let temp = try TempFolder()
        let machine = try temp.folder("machine")
        let journal = ConnectionCallJournal(inMachineFolder: machine, log: .silent)
        await journal.note("atlassian", failure: nil, caller: "claude in shop", at: Self.now)
        let folder = temp.url.appending(path: ConnectionStore.folderName)
        let host = InProcessHost(
            role: .server,
            connections: ConnectionStore(folder: folder, log: .silent),
            automations: AutomationMoveTests.Machine.parts(folder: machine, trash: try temp.folder("trash"))
        )
        let mac = try await Self.client(of: host)
        let connections = HostConnections(client: mac)
        var changes = connections.signInChanges().makeAsyncIterator()
        #expect(await changes.next() == .all([]))

        try await connections.put(Self.atlassian)
        try await connections.putSignIn(Self.record(), of: "atlassian")
        let signedIn = ConnectionSignInState(connection: "atlassian", record: Self.record(), serverURL: Self.url)
        #expect(await changes.next() == .changed(signedIn))

        // A run's own process renews it, and the server says the grant is gone.
        let refusal = FakePoster(answer: FakeCurl.Answer(status: 400, body: #"{"error":"invalid_grant"}"#))
        let run = Self.process(
            in: folder.appending(path: SignInFiles.folderName),
            at: Self.now.addingTimeInterval(7200),
            poster: refusal
        )
        #expect(try await run.authorization(for: "atlassian", serverURL: Self.url) == nil)
        let expired = ConnectionSignInState(connection: "atlassian", status: .expired, client: signedIn.client)
        #expect(await changes.next() == .changed(expired))

        // A Mac that was away hears of it when it subscribes, and of the last call as it was.
        let away = try await Self.client(of: host)
        var calls = HostConnections(client: away).calls().makeAsyncIterator()
        let call = ConnectionCallNews(
            connection: "atlassian",
            at: Timestamp(Self.now),
            failure: nil,
            caller: "claude in shop"
        )
        #expect(await calls.next() == [call])
        var signIns = HostConnections(client: away).signInChanges().makeAsyncIterator()
        #expect(await signIns.next() == .all([expired]))
        await mac.disconnect()
        await away.disconnect()
    }
}

/// The host's `curl`, answered without a network.
///
/// It reads the request's file and stdin as `curl` does and writes the head where `curl` dumps it. Any other program
/// runs as the tests run it.
final class FakeCurl: ProcessRunner {
    struct Request: Sendable {
        var url: String
        var headers: [String: String]
        var body: String
        var arguments: [String]
    }

    struct Answer: Sendable {
        var status: Int
        var headers: [String: String] = [:]
        var body: String = ""
        var hold: Latch?
    }

    private let answer: @Sendable (Request) -> Answer
    private let seen = Mutex<[Request]>([])

    init(_ answer: @escaping @Sendable (Request) -> Answer) {
        self.answer = answer
    }

    /// The requests so far, in order.
    var requests: [Request] { seen.withLock { $0 } }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        let arguments = request.arguments
        guard arguments.first == "curl" else { return TestProcesses().stream(request) }
        func value(after flag: String) -> String? {
            arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
        }
        var url = ""
        var headers: [String: String] = [:]
        let config = value(after: "--config").flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ""
        for line in config.split(separator: "\n") {
            guard let separator = line.range(of: " = ") else { continue }
            let text = Self.unquoted(String(line[separator.upperBound...]))
            switch line[..<separator.lowerBound] {
            case "url": url = text
            case "header":
                guard let colon = text.firstIndex(of: ":") else { continue }
                headers[String(text[..<colon])] = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            default: continue
            }
        }
        let asked = Request(
            url: url,
            headers: headers,
            body: String(bytes: request.input ?? Data(), encoding: .utf8) ?? "",
            arguments: arguments
        )
        seen.withLock { $0.append(asked) }
        let answer = answer(asked)
        if let head = value(after: "--dump-header") {
            let lines = ["HTTP/1.1 \(answer.status) Fake"] + answer.headers.map { "\($0.key): \($0.value)" }
            try? Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8).write(to: URL(filePath: head))
        }
        let fails = arguments.contains("--fail-with-body") && answer.status >= 400
        return AsyncThrowingStream { continuation in
            let answering = Task {
                await answer.hold?.wait()
                continuation.yield(.stdout(Data(answer.body.utf8)))
                continuation.yield(.exited(fails ? 22 : 0))
                continuation.finish()
            }
            continuation.onTermination = { _ in answering.cancel() }
        }
    }

    private static func unquoted(_ text: String) -> String {
        var result = ""
        var escaped = false
        for character in text.dropFirst().dropLast() {
            if escaped || character != "\\" {
                result.append(character)
                escaped = false
            } else {
                escaped = true
            }
        }
        return result
    }
}

/// An MCP server over HTTP that answers `initialize` and every tool call with `found`.
enum FakeMCP {
    static func answer(_ request: FakeCurl.Request) -> FakeCurl.Answer {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: Data(request.body.utf8)),
            let id = json["id"]?.intValue
        else { return FakeCurl.Answer(status: 202) }
        let result: JSONValue =
            json["method"]?.stringValue == "initialize"
            ? ["protocolVersion": "2025-06-18", "capabilities": [:], "serverInfo": ["name": "fake", "version": "1"]]
            : ["content": [["type": "text", "text": "found"]]]
        let body: JSONValue = ["jsonrpc": "2.0", "id": .number(Double(id)), "result": result]
        return FakeCurl.Answer(
            status: 200,
            headers: ["Content-Type": "application/json"],
            body: String(bytes: (try? JSONEncoder().encode(body)) ?? Data(), encoding: .utf8) ?? ""
        )
    }
}

/// Answers each request with one answer, after `delay`, keeping the bodies.
private final class FakePoster: SignInPoster {
    private let answer: FakeCurl.Answer
    private let delay: Duration
    private let seen = Mutex<[String]>([])

    init(answer: FakeCurl.Answer, delay: Duration = .zero) {
        self.answer = answer
        self.delay = delay
    }

    var bodies: [String] { seen.withLock { $0 } }

    func post(_ request: MCPOAuthRequest) async -> (status: Int, body: Data)? {
        seen.withLock { $0.append(String(bytes: request.body, encoding: .utf8) ?? "") }
        try? await Task.sleep(for: delay)
        return (answer.status, Data(answer.body.utf8))
    }
}

/// Holds its one request until released, so a test acts while a renewal is under way.
private final class HeldPoster: SignInPoster {
    private let answer: FakeCurl.Answer
    private let (starts, start) = AsyncStream.makeStream(of: Void.self)
    private let (releases, releaser) = AsyncStream.makeStream(of: Void.self)

    init(answer: FakeCurl.Answer) {
        self.answer = answer
    }

    /// Waits until the request came.
    func started() async {
        var iterator = starts.makeAsyncIterator()
        _ = await iterator.next()
    }

    /// Lets the request answer.
    func release() {
        releaser.yield()
    }

    func post(_ request: MCPOAuthRequest) async -> (status: Int, body: Data)? {
        start.yield()
        var iterator = releases.makeAsyncIterator()
        _ = await iterator.next()
        return (answer.status, Data(answer.body.utf8))
    }
}
