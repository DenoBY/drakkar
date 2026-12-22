import DrakkarModel
import Foundation
import Synchronization
import Testing

/// What the sign-ins of every machine do the same: the tests of the Mac's and of a server's build run each check on
/// their own ``SignInCheckMachine``.
package struct SignInCheck: Sendable, CustomTestStringConvertible {
    package let testDescription: String
    private let body: @Sendable (any SignInCheckMachine) async throws -> Void

    package static let all = [
        SignInCheck("a fresh token is sent as it is; one about to expire is renewed, its refresh token rotated", due),
        SignInCheck("two calls at once renew the token once", oneRenewal),
        SignInCheck("a refused token is renewed once; a second caller with the old one gets the new", refused),
        SignInCheck("a grant the server no longer takes leaves the sign-in expired", grantGone),
        SignInCheck("a renewal that fails for now keeps the sign-in", passingFailure),
        SignInCheck("a refused token that cannot be renewed leaves the sign-in expired", noRefreshToken),
        SignInCheck("a sign-in to another address gives no token", otherAddress),
        SignInCheck("Sign out drops the tokens, keeps the client and revokes the grant", signOut),
        SignInCheck("a revocation that fails still signs out", revocationFails),
        SignInCheck("a client its server forgot is used no more; another one's refusal changes nothing", clientUnknown),
        SignInCheck("a renamed connection keeps its sign-in under the new name", rename),
        SignInCheck("a deleted connection is signed out and its grant revoked", deletion),
        SignInCheck("a Sign out during a renewal leaves the machine signed out", signOutDuringRenewal),
        SignInCheck("a sign-in begun before its connection was renamed is not kept", renamedMeanwhile),
        SignInCheck("a cancelled call renews nothing and keeps its token", cancelled),
        SignInCheck("a change whose lock was not had in time writes nothing", lockNotHad),
    ]

    private init(_ name: String, _ body: @escaping @Sendable (any SignInCheckMachine) async throws -> Void) {
        testDescription = name
        self.body = body
    }

    package func run(on machine: any SignInCheckMachine) async throws {
        try await body(machine)
    }

    // MARK: - The bench

    private final class AuthorizationServer: Sendable {
        struct State {
            var asks: [SignInSetup.Ask] = []
            var token = SignInSetup.Reply(
                status: 200,
                body: #"{"access_token":"fresh","token_type":"Bearer","expires_in":3600,"refresh_token":"refresh-2"}"#
            )
            var revocation = SignInSetup.Reply(status: 200)
        }

        private let state = Mutex(State())

        var renewals: [SignInSetup.Ask] { state.withLock { $0.asks.filter { $0.path == "/token" } } }
        var revocations: [SignInSetup.Ask] { state.withLock { $0.asks.filter { $0.path == "/revoke" } } }

        func change(_ change: (inout State) -> Void) {
            state.withLock { change(&$0) }
        }

        func answer(_ ask: SignInSetup.Ask) -> SignInSetup.Reply {
            state.withLock { state in
                state.asks.append(ask)
                return ask.path == "/token" ? state.token : state.revocation
            }
        }
    }

    private struct Bench: Sendable {
        static let hour: TimeInterval = 3600

        let temp: TempFolder
        let clock = HandDateClock()
        let server = AuthorizationServer()
        let stand: SignInStand

        init(
            _ machine: any SignInCheckMachine,
            signedInTo connection: String? = "srv",
            lockWaitLimit: Duration = .seconds(600)
        ) async throws {
            temp = try TempFolder()
            stand = try await machine.stand(
                SignInSetup(
                    folder: try temp.folder("machine"),
                    lockWaitLimit: lockWaitLimit,
                    now: { [clock] in clock.now },
                    authorizationServer: { [server] in server.answer($0) }
                )
            )
            if let connection { try await signIn(connection) }
        }

        func signIn(_ connection: String, refresh: String? = "refresh-1", resource: String? = nil) async throws {
            try await stand.addConnectionToServerURL(connection)
            _ = try await stand.keep(record(refresh: refresh, resource: resource), connection, nil)
        }

        func record(refresh: String? = "refresh-1", resource: String? = nil) -> MCPSignIn {
            MCPSignIn(
                client: MCPOAuthClient(
                    issuer: stand.issuer,
                    clientId: "client-1",
                    redirect: MCPOAuthRedirect(port: 50_123)
                ),
                resource: resource ?? stand.serverURL,
                scope: "read",
                tokenEndpoint: stand.issuer + "/token",
                revocationEndpoint: stand.issuer + "/revoke",
                session: MCPOAuthSession(
                    accessToken: "access-1",
                    refreshToken: refresh,
                    expiresAt: clock.now.addingTimeInterval(Self.hour),
                    signedInAt: clock.now
                )
            )
        }

        func holdRenewals() -> Latch {
            let hold = Latch()
            server.change { $0.token.hold = hold }
            return hold
        }

        func tokenNearlyExpires() {
            clock.move(by: Self.hour - MCPSignIn.refreshLead / 2)
        }

        func authorization(of connection: String = "srv", rejected: String? = nil) async throws -> String? {
            try await stand.authorization(connection, rejected)
        }

        func status(of connection: String = "srv") async throws -> MCPSignInStatus? {
            try await stand.record(connection)?.status(serverURL: stand.serverURL)
        }
    }

    // MARK: - Renewal

    private static func due(_ machine: any SignInCheckMachine) async throws {
        let bench = try await Bench(machine)
        #expect(try await bench.authorization() == "Bearer access-1")
        #expect(bench.server.renewals.isEmpty)

        bench.tokenNearlyExpires()
        #expect(try await bench.authorization() == "Bearer fresh")
        let renewal = try #require(bench.server.renewals.first)
        #expect(renewal.form["grant_type"] == "refresh_token")
        #expect(renewal.form["refresh_token"] == "refresh-1")
        let session = try #require(try await bench.stand.record("srv")?.session)
        #expect(session.refreshToken == "refresh-2")
        #expect(session.expiresAt == bench.clock.now.addingTimeInterval(Bench.hour))

        #expect(try await bench.authorization() == "Bearer fresh")
        #expect(bench.server.renewals.count == 1)
    }

    private static func oneRenewal(_ machine: any SignInCheckMachine) async throws {
        let bench = try await Bench(machine)
        bench.tokenNearlyExpires()
        let hold = bench.holdRenewals()
        let first = Task { try await bench.authorization() }
        #expect(await eventually { bench.server.renewals.count == 1 })
        let second = Task { try await bench.authorization() }
        hold.open()
        #expect(try await first.value == "Bearer fresh")
        #expect(try await second.value == "Bearer fresh")
        #expect(bench.server.renewals.count == 1)
    }

    private static func signOutDuringRenewal(_ machine: any SignInCheckMachine) async throws {
        let bench = try await Bench(machine)
        bench.tokenNearlyExpires()
        let hold = bench.holdRenewals()
        let renewal = Task { try await bench.authorization() }
        #expect(await eventually { bench.server.renewals.count == 1 })
        let signOut = Task { try await bench.stand.signOut("srv") }
        hold.open()
        _ = try await renewal.value
        try await signOut.value
        #expect(try await bench.status() == .signedOut)
        #expect(try await bench.authorization() == nil)
        #expect(bench.server.revocations.map { $0.form["token"] } == ["refresh-2"])
    }

    private static func renamedMeanwhile(_ machine: any SignInCheckMachine) async throws {
        let bench = try await Bench(machine)
        let before = bench.stand.renames("srv")
        try await bench.stand.rename("srv", "tracker")
        #expect(try await bench.stand.keep(bench.record(), "srv", before) == false)
        #expect(try await bench.stand.record("srv") == nil)
        #expect(try await bench.stand.keep(bench.record(), "tracker", bench.stand.renames("tracker")))
    }

    private static func refused(_ machine: any SignInCheckMachine) async throws {
        let bench = try await Bench(machine)
        #expect(try await bench.authorization(rejected: "Bearer access-1") == "Bearer fresh")
        #expect(try await bench.authorization(rejected: "Bearer access-1") == "Bearer fresh")
        #expect(bench.server.renewals.count == 1)
    }

    private static func grantGone(_ machine: any SignInCheckMachine) async throws {
        let bench = try await Bench(machine)
        bench.server.change { $0.token = SignInSetup.Reply(status: 400, body: #"{"error":"invalid_grant"}"#) }
        bench.tokenNearlyExpires()
        #expect(try await bench.authorization() == nil)
        #expect(try await bench.status() == .expired)
        let record = try #require(try await bench.stand.record("srv"))
        #expect(record.session == nil)
        #expect(record.client.clientId == "client-1")

        #expect(try await bench.authorization() == nil)
        #expect(bench.server.renewals.count == 1)
    }

    private static func passingFailure(_ machine: any SignInCheckMachine) async throws {
        let bench = try await Bench(machine)
        let before = try await bench.stand.record("srv")
        bench.server.change { $0.token = SignInSetup.Reply(status: 503) }
        bench.tokenNearlyExpires()
        #expect(try await bench.authorization() == "Bearer access-1")
        #expect(try await bench.authorization(rejected: "Bearer access-1") == nil)
        #expect(try await bench.stand.record("srv") == before)
    }

    private static func noRefreshToken(_ machine: any SignInCheckMachine) async throws {
        let bench = try await Bench(machine, signedInTo: nil)
        try await bench.signIn("srv", refresh: nil)
        bench.tokenNearlyExpires()
        #expect(try await bench.authorization() == "Bearer access-1")
        #expect(try await bench.stand.record("srv")?.session != nil)

        #expect(try await bench.authorization(rejected: "Bearer access-1") == nil)
        #expect(try await bench.status() == .expired)
        #expect(bench.server.renewals.isEmpty)
    }

    private static func otherAddress(_ machine: any SignInCheckMachine) async throws {
        let bench = try await Bench(machine, signedInTo: nil)
        try await bench.signIn("srv", resource: "https://elsewhere.example.test/mcp")
        bench.tokenNearlyExpires()
        #expect(try await bench.authorization() == nil)
        #expect(try await bench.authorization(rejected: "Bearer access-1") == nil)
        #expect(bench.server.renewals.isEmpty)
    }

    // MARK: - Sign out, rename, deletion

    private static func signOut(_ machine: any SignInCheckMachine) async throws {
        let bench = try await Bench(machine)
        try await bench.stand.signOut("srv")
        #expect(try await bench.authorization() == nil)
        #expect(try await bench.status() == .signedOut)
        #expect(try await bench.stand.record("srv")?.client.clientId == "client-1")
        let revocation = try #require(bench.server.revocations.first)
        #expect(revocation.form["token"] == "refresh-1")
        #expect(revocation.form["token_type_hint"] == "refresh_token")

        try await bench.stand.signOut("srv")
        #expect(bench.server.revocations.count == 1)
    }

    private static func clientUnknown(_ machine: any SignInCheckMachine) async throws {
        let bench = try await Bench(machine, lockWaitLimit: .milliseconds(50))
        let before = try #require(await bench.stand.record("srv"))
        try await bench.stand.noteClientUnknown("client-of-another-sign-in", "srv")
        try await bench.stand.noteClientUnknown("client-1", "never-signed-in")
        #expect(try await bench.stand.record("srv") == before)
        #expect(try await bench.stand.record("never-signed-in") == nil)

        let held = try #require(await bench.stand.lockAsAnotherHolder(["srv"]))
        await #expect(throws: (any Error).self) { try await bench.stand.noteClientUnknown("client-1", "srv") }
        #expect(try await bench.stand.record("srv") == before)
        held.release()

        try await bench.stand.noteClientUnknown("client-1", "srv")
        let marked = try #require(await bench.stand.record("srv"))
        #expect(marked.clientRejected && marked.reusableClient(issuer: before.client.issuer) == nil)
        #expect(marked.session == before.session)
    }

    private static func revocationFails(_ machine: any SignInCheckMachine) async throws {
        let bench = try await Bench(machine)
        bench.server.change { $0.revocation = SignInSetup.Reply(status: 503) }
        try await bench.stand.signOut("srv")
        #expect(try await bench.status() == .signedOut)
        #expect(try await bench.authorization() == nil)
    }

    private static func rename(_ machine: any SignInCheckMachine) async throws {
        let bench = try await Bench(machine)
        let before = try #require(try await bench.stand.record("srv"))
        try await bench.stand.rename("srv", "tracker")
        #expect(try await bench.stand.record("srv") == nil)
        #expect(try await bench.stand.record("tracker") == before)
        #expect(try await bench.authorization(of: "srv") == nil)

        bench.tokenNearlyExpires()
        #expect(try await bench.authorization(of: "tracker") == "Bearer fresh")
    }

    private static func deletion(_ machine: any SignInCheckMachine) async throws {
        let bench = try await Bench(machine)
        try await bench.stand.deleteAndAwaitRevocation("srv")
        let left = try await bench.stand.record("srv")
        #expect(left?.session == nil)
        #expect(left.map { $0.client.clientId == "client-1" } ?? true)
        #expect(try await bench.authorization() == nil)
        #expect(bench.server.revocations.map { $0.form["token"] } == ["refresh-1"])
    }

    // MARK: - Cancellation

    private static func lockNotHad(_ machine: any SignInCheckMachine) async throws {
        let bench = try await Bench(machine, lockWaitLimit: .milliseconds(50))
        let before = try await bench.stand.record("srv")
        let held = try #require(await bench.stand.lockAsAnotherHolder(["srv"]))
        bench.tokenNearlyExpires()
        #expect(try await bench.authorization() == "Bearer access-1")
        #expect(try await bench.authorization(rejected: "Bearer access-1") == nil)
        await #expect(throws: (any Error).self) { try await bench.stand.signOut("srv") }
        #expect(bench.server.renewals.isEmpty)
        #expect(try await bench.stand.record("srv") == before)

        held.release()
        held.release()
        #expect(try await bench.authorization() == "Bearer fresh")
    }

    private static func cancelled(_ machine: any SignInCheckMachine) async throws {
        let bench = try await Bench(machine)
        let before = try await bench.stand.record("srv")
        bench.tokenNearlyExpires()
        let call = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await bench.authorization()
        }
        #expect(try await call.value == "Bearer access-1")
        #expect(bench.server.renewals.isEmpty)
        #expect(try await bench.stand.record("srv") == before)
    }
}
