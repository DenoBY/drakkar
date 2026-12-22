import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// Signs in without a browser: each sign-in waits until the test brings the browser back, or is cancelled.
final class FakeSignIns: MCPSignInService {
    struct Call: Hashable, Sendable {
        var connection: String
        var place: MCPSignInPlace
    }

    private struct Browser {
        var id: UUID
        var continuation: CheckedContinuation<MCPSignInError?, Never>
    }

    private struct State {
        var records: [String: MCPSignIn] = [:]
        var calls: [Call] = []
        var signOuts: [String] = []
        var opened: [URL] = []
        var browsers: [Browser] = []
        var cancelled: Set<UUID> = []
        var forgotten: Set<MCPOAuthClient> = []
    }

    static let issuer = "https://auth.example.com"
    private let state = Mutex(State())

    /// The page the sign-in to the server of `connection` opens.
    static func page(of connection: String) -> URL {
        URL(string: "\(issuer)/authorize?connection=\(connection)") ?? URL(filePath: "/")
    }

    /// A record signed in to `resource`.
    static func record(resource: String, client: MCPOAuthClient? = nil) -> MCPSignIn {
        MCPSignIn(
            client: client
                ?? MCPOAuthClient(
                    issuer: issuer,
                    clientId: "client-\(UUID().uuidString.prefix(8))",
                    redirect: MCPOAuthRedirect(port: 50_123)
                ),
            resource: resource,
            scope: nil,
            tokenEndpoint: "\(issuer)/token",
            revocationEndpoint: nil,
            session: MCPOAuthSession(accessToken: "access", refreshToken: "refresh", expiresAt: nil, signedInAt: Date())
        )
    }

    var calls: [Call] { state.withLock { $0.calls } }
    var signOuts: [String] { state.withLock { $0.signOuts } }
    var opened: [URL] { state.withLock { $0.opened } }
    /// How many sign-ins wait for the browser.
    var browsers: Int { state.withLock { $0.browsers.count } }

    func noteOpened(_ page: URL) {
        state.withLock { $0.opened.append(page) }
    }

    /// Keeps `record` as this Mac's, as Keychain would.
    func setRecord(_ record: MCPSignIn?, of connection: String) {
        state.withLock { $0.records[connection] = record }
    }

    func forget(_ client: MCPOAuthClient) {
        state.withLock { _ = $0.forgotten.insert(client) }
    }

    func wasForgotten(_ client: MCPOAuthClient) -> Bool {
        state.withLock { $0.forgotten.contains(client) }
    }

    /// Brings the browser back to the oldest sign-in waiting for it: signed in, or with `failure`.
    func answer(_ failure: MCPSignInError? = nil) {
        let browser = state.withLock { $0.browsers.isEmpty ? nil : $0.browsers.removeFirst() }
        browser?.continuation.resume(returning: failure)
    }

    func record(of connection: String) async throws(KeychainError) -> MCPSignIn? {
        state.withLock { $0.records[connection] }
    }

    func signIn(
        _ connection: String,
        server: MCPHTTPServer,
        for place: MCPSignInPlace,
        open: @escaping @Sendable (URL) async -> Bool,
        progress: @escaping @Sendable (MCPSignInStep) -> Void
    ) async throws(MCPSignInError) -> MCPSignIn {
        state.withLock { $0.calls.append(Call(connection: connection, place: place)) }
        let page = Self.page(of: connection)
        progress(.waitingForBrowser(page))
        guard await open(page) else { throw .browserDidNotOpen }
        let id = UUID()
        let failure = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<MCPSignInError?, Never>) in
                let isCancelled = state.withLock { state in
                    guard !state.cancelled.contains(id) else { return true }
                    state.browsers.append(Browser(id: id, continuation: continuation))
                    return false
                }
                if isCancelled { continuation.resume(returning: .cancelled) }
            }
        } onCancel: {
            let browser = state.withLock { state -> Browser? in
                guard let index = state.browsers.firstIndex(where: { $0.id == id }) else {
                    state.cancelled.insert(id)
                    return nil
                }
                return state.browsers.remove(at: index)
            }
            browser?.continuation.resume(returning: .cancelled)
        }
        if let failure { throw failure }
        let previous: MCPOAuthClient?
        switch place {
        case .thisMac: previous = state.withLock { $0.records[connection]?.client }
        case .server(_, let client): previous = client
        }
        let record = Self.record(resource: server.url, client: previous)
        if place == .thisMac { state.withLock { $0.records[connection] = record } }
        return record
    }

    func signOut(_ connection: String) async throws(KeychainError) {
        state.withLock { state in
            state.signOuts.append(connection)
            state.records[connection] = state.records[connection]?.signedOut()
        }
    }
}

/// Signing in to the MCP servers of connections on this Mac and on the servers that sync them: one at a time, Cancel,
/// Sign out, an expired sign-in told once per machine, and renames the servers' sign-ins follow.
@MainActor
@Suite(.hangGuard)
struct ConnectionsSignInTests {
    private static let name = "atlassian"
    /// Nothing listens there: the test that follows a sign-in ends at once.
    private static let url = "http://127.0.0.1:9/v2/mcp"
    private static let atlassian = Connection(name: name, kind: .mcpHTTP(MCPHTTPServer(url: url)))
    private static let mac = ConnectionSignInKey(connection: name, machine: .thisMac)
    private static let dev = ConnectionSignInKey(connection: name, machine: .server("dev-1"))

    private struct Setup {
        let fixture: AutomationsFixture
        let signIns: FakeSignIns
        let server: SyncServer?

        var store: ConnectionSignInsStore { fixture.connections.signIns }

        func row(_ machine: SignInMachine, of name: String = ConnectionsSignInTests.name) -> ConnectionSignInRow? {
            store.rows(of: name).first { $0.machine == machine }
        }

        /// The sign-ins told as expired, wherever their notices went.
        var expiries: [ConnectionSignInKey] {
            notices.compactMap { notice in
                if case .automation(.signInExpired(let key, _)) = notice.content { key } else { nil }
            }
        }

        /// The failed calls told.
        var failedCalls: [String] {
            notices.compactMap { notice in
                if case .automation(.callFailed(let connection, _)) = notice.content { connection } else { nil }
            }
        }

        private var notices: [Notice] {
            let center = fixture.app.noticeCenter
            return center.history + center.stack(in: .settings)
                + fixture.app.appWindows.windows.flatMap { center.stack(in: .project($0.id)) }
        }

        /// The server's own sign-ins, as its host lists them.
        func kept() async throws -> [ConnectionSignInState] {
            guard let server else { return [] }
            return try await HostConnections(client: server.client).signIns()
        }
    }

    private func setup(server: Bool = false, log: HostCallLog? = nil) async throws -> Setup {
        let signIns = FakeSignIns()
        let fixture = try AutomationsFixture(
            syncsConnections: true,
            signIns: signIns,
            openInBrowser: { page in
                signIns.noteOpened(page)
                return true
            },
            watchesConnections: true
        )
        _ = await fixture.harness.open()
        try await fixture.connections.save(Self.atlassian, replacing: nil)
        guard server else { return Setup(fixture: fixture, signIns: signIns, server: nil) }
        let synced = try await SyncServer(adding: fixture.app.machines, log: log)
        synced.answer(fixture.app.machines)
        #expect(await eventually { try await synced.kept().map(\.name) == [Self.name] })
        return Setup(fixture: fixture, signIns: signIns, server: synced)
    }

    private func isSignedIn(_ row: ConnectionSignInRow?) -> Bool {
        if case .signedIn = row?.state { true } else { false }
    }

    /// Signs the server in through the fake browser and waits for its host to keep the sign-in.
    private func signInServer(_ setup: Setup) async throws {
        setup.store.signIn(Self.name, on: .server("dev-1"))
        #expect(await eventually { setup.signIns.browsers == 1 })
        setup.signIns.answer()
        #expect(await eventually { isSignedIn(setup.row(.server("dev-1"))) })
        #expect(await eventually { try await setup.kept().map(\.connection) == [Self.name] })
    }

    // MARK: - SIGN-IN

    @Test func theGroupShowsOnceTheServerAsksForASignInAndNeverForAConfigWithItsOwnKey() async throws {
        let setup = try await setup()
        let connections = setup.fixture.connections
        #expect(!setup.store.showsGroup(of: Self.name))
        #expect(!setup.store.needsSignIn(Self.name))

        connections.testing.show(
            .failed(ConnectionFailure(.needsSignIn, detail: "The server asks you to sign in.", fix: "Sign in.")),
            of: Self.name
        )
        #expect(setup.store.showsGroup(of: Self.name))
        #expect(setup.store.needsSignIn(Self.name))
        #expect(setup.store.rows(of: Self.name).map(\.machine) == [.thisMac])
        #expect(setup.row(.thisMac)?.state == .notSignedIn)
        #expect(setup.row(.thisMac)?.action == .signIn)

        let keyed = Connection(
            name: "chats",
            kind: .mcpHTTP(MCPHTTPServer(url: Self.url, headers: ["Authorization": "Bearer ${CHATS_KEY}"]))
        )
        try await connections.save(keyed, replacing: nil)
        connections.testing.show(
            .failed(ConnectionFailure(.needsSignIn, detail: "The server asks you to sign in.", fix: "Sign in.")),
            of: "chats"
        )
        #expect(!setup.store.showsGroup(of: "chats"))
        connections.stop()
    }

    @Test func aKeyIsANameInAHeaderAndANameInTheAddressStillSignsIn() async throws {
        let setup = try await setup()
        let connections = setup.fixture.connections
        let asks = ConnectionFailure(.needsSignIn, detail: "The server asks you to sign in.", fix: "Sign in.")
        let org = Connection(name: "org", kind: .mcpHTTP(MCPHTTPServer(url: "http://127.0.0.1:9/${ORG}/mcp")))
        let keyed = Connection(
            name: "keyed",
            kind: .mcpHTTP(MCPHTTPServer(url: Self.url, headers: ["X-Api-Key": "${API_KEY}"]))
        )
        #expect(asks.keyRefused(sendsKey: org.sendsKey).cause == .needsSignIn)
        #expect(asks.keyRefused(sendsKey: keyed.sendsKey).cause == .keyNotAccepted)

        try await connections.save(org, replacing: nil)
        try await connections.save(keyed, replacing: nil)
        connections.testing.show(.failed(asks), of: "org")
        connections.testing.show(.failed(asks), of: "keyed")

        #expect(setup.store.showsGroup(of: "org"))
        #expect(!setup.store.showsGroup(of: "keyed"))
        connections.stop()
    }

    @Test func thisMacSignsInInTheBrowserAndItsTestRunsAgain() async throws {
        let setup = try await setup()
        let store = setup.store

        store.signIn(Self.name, on: .thisMac)
        #expect(store.showsGroup(of: Self.name))
        #expect(await eventually { setup.row(.thisMac)?.state == .waiting(browser: FakeSignIns.page(of: Self.name)) })
        #expect(setup.row(.thisMac)?.action == .cancel)
        #expect(store.needsSignIn(Self.name))
        #expect(setup.signIns.opened == [FakeSignIns.page(of: Self.name)])

        setup.signIns.answer()
        #expect(await eventually { isSignedIn(setup.row(.thisMac)) })
        #expect(setup.row(.thisMac)?.action == .signOut)
        #expect(setup.signIns.calls == [FakeSignIns.Call(connection: Self.name, place: .thisMac)])
        #expect(setup.fixture.connections.testing.states[Self.name] != nil)
        #expect(!store.needsSignIn(Self.name))
        #expect(store.isSignedInAnywhere(Self.name))
        setup.fixture.connections.stop()
    }

    @Test func cancelStopsWaitingForTheBrowserWithoutABox() async throws {
        let setup = try await setup()
        let store = setup.store
        store.signIn(Self.name, on: .thisMac)
        #expect(await eventually { setup.signIns.browsers == 1 })

        store.cancelSignIn(Self.name, on: .thisMac)
        #expect(setup.row(.thisMac)?.state == .notSignedIn)
        #expect(setup.row(.thisMac)?.failure == nil)
        #expect(await eventually { setup.signIns.browsers == 0 })
        #expect(!store.isSigningIn)
        try await Task.sleep(for: .milliseconds(100))
        #expect(setup.row(.thisMac)?.state == .notSignedIn)
        #expect(try await setup.signIns.record(of: Self.name) == nil)
        setup.fixture.connections.stop()
    }

    @Test func aSignInTheBrowserRefusedLeavesItsWordsUnderTheRow() async throws {
        let setup = try await setup()
        setup.store.signIn(Self.name, on: .thisMac)
        #expect(await eventually { setup.signIns.browsers == 1 })

        setup.signIns.answer(.cancelledInBrowser)
        #expect(await eventually { setup.row(.thisMac)?.failure != nil })
        #expect(setup.row(.thisMac)?.failure?.why == "The browser sign-in was cancelled.")
        #expect(setup.row(.thisMac)?.failure?.fix == "Nothing changed. Sign in again when you are ready.")
        #expect(setup.row(.thisMac)?.state == .notSignedIn)

        // The next sign-in takes the box away.
        setup.store.signIn(Self.name, on: .thisMac)
        #expect(setup.row(.thisMac)?.failure == nil)
        setup.fixture.connections.stop()
    }

    @Test func signOutLeavesThisMacNotSignedIn() async throws {
        let setup = try await setup()
        setup.store.signIn(Self.name, on: .thisMac)
        #expect(await eventually { setup.signIns.browsers == 1 })
        setup.signIns.answer()
        #expect(await eventually { isSignedIn(setup.row(.thisMac)) })

        await setup.store.signOut(Self.name, on: .thisMac)
        #expect(setup.signIns.signOuts == [Self.name])
        #expect(setup.row(.thisMac)?.state == .notSignedIn)
        #expect(setup.row(.thisMac)?.action == .signIn)
        #expect(setup.store.showsGroup(of: Self.name))
        setup.fixture.connections.stop()
    }

    // MARK: - Servers

    @Test func aServerSignsInOnThisMacKeepsItsTokensAndSignsInAgainWithItsClient() async throws {
        let setup = try await setup(server: true)
        #expect(setup.store.rows(of: Self.name).map(\.machine) == [.thisMac, .server("dev-1")])

        try await signInServer(setup)
        let first = try #require(try await setup.kept().first)
        #expect(first.client != nil)
        #expect(setup.signIns.calls.first?.place == .server(name: "dev-1", previous: nil))
        // This Mac signs in on its own.
        #expect(setup.row(.thisMac)?.state == .notSignedIn)
        #expect(try await setup.signIns.record(of: Self.name) == nil)

        await setup.store.signOut(Self.name, on: .server("dev-1"))
        #expect(setup.row(.server("dev-1"))?.state == .notSignedIn)
        #expect(try await setup.kept().first?.status == .signedOut)

        setup.store.signIn(Self.name, on: .server("dev-1"))
        #expect(await eventually { setup.signIns.browsers == 1 })
        setup.signIns.answer()
        #expect(await eventually { isSignedIn(setup.row(.server("dev-1"))) })
        #expect(setup.signIns.calls.last?.place == .server(name: "dev-1", previous: first.client))
        #expect(try await setup.kept().first?.client == first.client)
        setup.fixture.connections.stop()
    }

    @Test func aSecondSignInWaitsForTheFirstAndTheOthersCannotStartMeanwhile() async throws {
        let setup = try await setup(server: true)
        let store = setup.store
        store.signIn(Self.name, on: .thisMac)
        #expect(await eventually { setup.signIns.browsers == 1 })
        #expect(setup.row(.server("dev-1"))?.isActionEnabled == false)

        store.signIn(Self.name, on: .server("dev-1"))
        #expect(setup.row(.server("dev-1"))?.state == .waiting(browser: nil))
        try await Task.sleep(for: .milliseconds(100))
        #expect(setup.signIns.calls.count == 1)

        setup.signIns.answer()
        #expect(await eventually { setup.signIns.calls.count == 2 && setup.signIns.browsers == 1 })
        #expect(isSignedIn(setup.row(.thisMac)))
        setup.signIns.answer()
        #expect(await eventually { isSignedIn(setup.row(.server("dev-1"))) })
        #expect(!store.isSigningIn)
        setup.fixture.connections.stop()
    }

    @Test func aServerThatDoesNotAnswerIsOfflineWithoutALinkAndLeftOutOfNeedsSignIn() async throws {
        let setup = try await setup(server: true)
        try await signInServer(setup)
        setup.fixture.app.machines.noteUnreached("dev-1")

        let row = try #require(setup.row(.server("dev-1")))
        #expect(row.state == .offline)
        #expect(row.action == nil)
        // This Mac has not signed in: that alone asks for a sign-in.
        #expect(setup.store.needsSignIn(Self.name))
        setup.store.signIn(Self.name, on: .thisMac)
        #expect(await eventually { setup.signIns.browsers == 1 })
        setup.signIns.answer()
        #expect(await eventually { isSignedIn(setup.row(.thisMac)) })
        #expect(!setup.store.needsSignIn(Self.name))
        setup.fixture.connections.stop()
    }

    // MARK: - Expired

    @Test func aSignInThatExpiredUnderARunIsToldOnceAndStaysAProblemUntilANewOne() async throws {
        let setup = try await setup()
        let connections = setup.fixture.connections
        let journal = ConnectionServices.callJournal(of: setup.fixture.support)
        #expect(await eventually { connections.callLog.isRead })
        setup.signIns.setRecord(FakeSignIns.record(resource: Self.url).expiring(), of: Self.name)
        let needsSignIn = ConnectionFailure(.needsSignIn, detail: "The server asks you to sign in.", fix: "Sign in.")

        await journal.note(Self.name, failure: needsSignIn, caller: "Morning digest")
        #expect(await eventually { setup.expiries == [Self.mac] })
        #expect(setup.failedCalls.isEmpty)
        #expect(setup.fixture.app.noticeProblems.contains(.connectionSignInExpired(Self.mac)))
        #expect(setup.row(.thisMac)?.state == .expired)
        #expect(setup.row(.thisMac)?.action == .signIn)
        #expect(setup.store.needsSignIn(Self.name))

        await journal.note(Self.name, failure: needsSignIn, caller: "claude in shop")
        #expect(await eventually { connections.callLog.calls[Self.name]?.caller == "claude in shop" })
        #expect(setup.expiries == [Self.mac])

        setup.store.signIn(Self.name, on: .thisMac)
        #expect(await eventually { setup.signIns.browsers == 1 })
        setup.signIns.answer()
        #expect(await eventually { isSignedIn(setup.row(.thisMac)) })
        #expect(!setup.fixture.app.noticeProblems.contains(.connectionSignInExpired(Self.mac)))
        connections.stop()
    }

    private func signInRefusedForItsClient(_ setup: Setup) async throws {
        try await signInServer(setup)
        let client = try #require(try await setup.kept().first?.client)
        setup.signIns.forget(client)
        setup.store.signIn(Self.name, on: .server("dev-1"))
        #expect(await eventually { setup.signIns.browsers == 1 })
        setup.signIns.answer(
            .refused(host: "auth.example.com", MCPOAuthRefusal(code: "invalid_client"))
        )
        #expect(await eventually { setup.row(.server("dev-1"))?.failure != nil })
    }

    @Test func aServerKeepsThatItsClientIsKnownNoMore() async throws {
        let setup = try await setup(server: true)
        try await signInRefusedForItsClient(setup)
        #expect(await eventually { try await setup.kept().first.map { $0.client == nil } == true })

        setup.store.signIn(Self.name, on: .server("dev-1"))
        #expect(await eventually { setup.signIns.browsers == 1 })
        #expect(setup.signIns.calls.last?.place == .server(name: "dev-1", previous: nil))
        setup.fixture.connections.stop()
    }

    @Test func aServerTooOldToKeepThatItsClientIsKnownNoMoreStillSignsIn() async throws {
        let log = HostCallLog()
        let call = ConnectionCall.signInClientUnknown(connection: Self.name, clientId: "")
        log.refuseNext(RPCMethod<ConnectionCall, Empty>(call.method, changesState: true))
        let setup = try await setup(server: true, log: log)
        try await signInRefusedForItsClient(setup)
        #expect(await eventually { log.sent.contains { $0.method == call.method } })

        setup.store.signIn(Self.name, on: .server("dev-1"))
        #expect(await eventually { setup.signIns.browsers == 1 })
        setup.signIns.answer()
        #expect(await eventually { isSignedIn(setup.row(.server("dev-1"))) && !setup.store.isSigningIn })
        #expect(setup.row(.server("dev-1"))?.failure == nil)
        #expect(try await setup.kept().first?.client != nil)
        setup.fixture.connections.stop()
    }

    @Test func aServersSignInThatExpiredIsToldOnceForThatServer() async throws {
        let setup = try await setup(server: true)
        try await signInServer(setup)
        let server = try #require(setup.server)

        try await HostConnections(client: server.client)
            .putSignIn(FakeSignIns.record(resource: Self.url).expiring(), of: Self.name)
        #expect(await eventually { setup.row(.server("dev-1"))?.state == .expired })
        #expect(setup.expiries == [Self.dev])
        #expect(setup.fixture.app.noticeProblems.contains(.connectionSignInExpired(Self.dev)))
        #expect(!setup.fixture.app.noticeProblems.contains(.connectionSignInExpired(Self.mac)))
        #expect(Self.dev.expiryWords(users: []).title == "atlassian: sign-in expired on dev-1")
        setup.fixture.connections.stop()
    }

    @Test func aServersSignInThatExpiredWhileItWasOfflineIsToldAsItAnswersAgain() async throws {
        let setup = try await setup(server: true)
        try await signInServer(setup)
        let server = try #require(setup.server)
        let machines = setup.fixture.app.machines

        machines.noteUnreached("dev-1")
        try await HostConnections(client: server.client)
            .putSignIn(FakeSignIns.record(resource: Self.url).expiring(), of: Self.name)
        try await Task.sleep(for: .milliseconds(100))
        #expect(setup.expiries.isEmpty)
        #expect(setup.row(.server("dev-1"))?.state == .offline)

        server.answer(machines)
        #expect(await eventually { setup.row(.server("dev-1"))?.state == .expired })
        #expect(setup.expiries == [Self.dev])
        #expect(setup.fixture.app.noticeProblems.contains(.connectionSignInExpired(Self.dev)))
        setup.fixture.connections.stop()
    }

    // MARK: - Renames

    @Test func aRenameTakesTheServersSignInToTheNewName() async throws {
        let setup = try await setup(server: true)
        try await signInServer(setup)
        let server = try #require(setup.server)

        try await setup.fixture.connections.rename(Self.name, to: "jira")
        #expect(await eventually { try await server.kept().map(\.name) == ["jira"] })
        #expect(await eventually { try await setup.kept().map(\.connection) == ["jira"] })
        #expect(isSignedIn(setup.row(.server("dev-1"), of: "jira")))
        setup.fixture.connections.stop()
    }

    @Test func aRenameAnotherClientMakesTakesTheServersSignInToTheNewNameBeforeTheSync() async throws {
        let setup = try await setup(server: true)
        try await signInServer(setup)
        let server = try #require(setup.server)
        let other = HostClient(
            identity: HostClient.Identity(
                build: setup.fixture.harness.thisMac.build,
                client: ClientInfo(kind: .mac, id: "other", name: "Other"),
                requiresExactBuild: true
            )
        )
        _ = try await other.connect(over: await setup.fixture.harness.thisMac.connect())

        _ = try await HostConnectionBook(client: other).rename(Self.name, to: "jira")

        #expect(await eventually { try await server.kept().map(\.name) == ["jira"] })
        #expect(await eventually { try await setup.kept().map(\.connection) == ["jira"] })
        #expect(isSignedIn(setup.row(.server("dev-1"), of: "jira")))
        await other.disconnect()
        setup.fixture.connections.stop()
    }

    // MARK: - Renames reach the servers

    private static func synced(_ name: String) -> SyncedConnection {
        SyncedConnection(
            name: name,
            definition: .object(["name": .string(name), "kind": "mcp", "server": .object(["command": "logs-server"])])
        )
    }

    private static let rename = ConnectionRename(from: "logs", to: "tracker")

    /// A runner over `machines` that syncs what `source` allowed, with a server whose host keeps a sign-in to `logs`.
    private struct Lane {
        let machines = MachineStore(thisMac: LocalHost.inProcess())
        let source = FakeConnectionsSource()
        let runner: ConnectionsSyncRunner
        let server: SyncServer
        let events = MachineEvents()

        init(queue: SignInRenameQueue? = nil) async throws {
            source.allowed = AllowedConnections(connections: [ConnectionsSignInTests.synced("logs")])
            server = try await SyncServer(adding: machines)
            runner = ConnectionsSyncRunner(
                machines: machines,
                source: source,
                renameQueue: queue,
                activities: nil,
                debounce: .milliseconds(20)
            )
            events.reach = { [weak runner] in runner?.reachChanged() }
            machines.delegate = events
            runner.start()
            server.answer(machines)
            #expect(await eventually { runner.outcomes[server.name] == .synced(1) })
            try await HostConnections(client: server.client)
                .putSignIn(FakeSignIns.record(resource: "https://mcp.example.com/mcp"), of: "logs")
        }

        func signIns() async throws -> [ConnectionSignInState] {
            try await HostConnections(client: server.client).signIns()
        }
    }

    @Test func aRenameDuringASyncWaitsForItsEndAndMovesTheServersSignInFirst() async throws {
        let lane = try await Lane()
        lane.source.hold.holdNext()
        lane.runner.connectionsChanged()
        #expect(await eventually { lane.source.hold.isHolding })
        lane.runner.renamesStarting()
        lane.source.allowed = AllowedConnections(connections: [Self.synced("tracker")])
        lane.source.hold.release()
        #expect(await eventually { lane.runner.isIdle })
        #expect(try await lane.server.kept().map(\.name) == ["logs"])
        #expect(try await lane.signIns().map(\.connection) == ["logs"])

        lane.runner.renamesEnded([Self.rename])
        #expect(await eventually { try await lane.server.kept().map(\.name) == ["tracker"] })
        let kept = try await lane.signIns()
        #expect(kept.map(\.connection) == ["tracker"])
        #expect(kept.first.map { if case .signedIn = $0.status { true } else { false } } == true)
        #expect(lane.runner.renames.isEmpty)
        lane.runner.stop()
    }

    @Test func aServerOfflineAtARenameTakesItBeforeItsNextCopy() async throws {
        let lane = try await Lane()
        lane.machines.noteUnreached(lane.server.name)

        lane.runner.renamesStarting()
        lane.source.allowed = AllowedConnections(connections: [Self.synced("tracker")])
        lane.runner.renamesEnded([Self.rename])
        try await Task.sleep(for: .milliseconds(100))
        #expect(lane.runner.renames[lane.server.name] == [Self.rename])

        lane.server.answer(lane.machines)
        #expect(await eventually { try await lane.server.kept().map(\.name) == ["tracker"] })
        #expect(try await lane.signIns().map(\.connection) == ["tracker"])
        #expect(lane.runner.renames.isEmpty)
        lane.runner.stop()
    }

    @Test func renamesWaitingForAnOfflineServerOutliveTheAppAndGoOnceItAnswers() async throws {
        let folder = try TempFolder()
        let queue = SignInRenameQueue(folder: AppSupportFolder(url: folder.url))
        let lane = try await Lane(queue: queue)
        lane.machines.noteUnreached(lane.server.name)
        lane.runner.renamesStarting()
        lane.source.allowed = AllowedConnections(connections: [Self.synced("tracker")])
        lane.runner.renamesEnded([Self.rename])
        lane.runner.stop()
        #expect(queue.load() == [lane.server.name: [Self.rename]])

        let next = ConnectionsSyncRunner(
            machines: lane.machines,
            source: lane.source,
            renameQueue: queue,
            activities: nil,
            debounce: .milliseconds(20)
        )
        lane.events.reach = { [weak next] in next?.reachChanged() }
        #expect(next.renames == [lane.server.name: [Self.rename]])
        next.start()
        lane.server.answer(lane.machines)
        #expect(await eventually { try await lane.server.kept().map(\.name) == ["tracker"] })
        #expect(try await lane.signIns().map(\.connection) == ["tracker"])
        #expect(queue.load().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: queue.file.path(percentEncoded: false)))
        next.stop()
    }
}
