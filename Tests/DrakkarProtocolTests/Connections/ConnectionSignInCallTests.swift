import DrakkarModel
import Foundation
import Testing

@testable import DrakkarProtocol

@Suite("A server's own sign-ins on the wire: the calls, their states, the topic")
struct ConnectionSignInCallTests {
    private static let at = Timestamp(rawValue: 1_763_560_920_000)
    private static let url = "https://mcp.example.test/v2/mcp"

    private static func record(secret: String? = nil, rejected: Bool = false, signedIn: Bool = true) -> MCPSignIn {
        MCPSignIn(
            client: MCPOAuthClient(
                issuer: "https://auth.example.test",
                clientId: "client-1",
                clientSecret: secret,
                redirect: MCPOAuthRedirect(port: 50_123)
            ),
            resource: url,
            scope: "read:me offline_access",
            tokenEndpoint: "https://auth.example.test/oauth/token",
            revocationEndpoint: "https://auth.example.test/oauth/revoke",
            session: signedIn
                ? MCPOAuthSession(
                    accessToken: "access-1",
                    refreshToken: "refresh-1",
                    expiresAt: Date(timeIntervalSince1970: 1_763_564_520),
                    signedInAt: Date(timeIntervalSince1970: 1_763_560_920)
                ) : nil,
            clientRejected: rejected
        )
    }

    @Test("Each call has its method, changes what it should, and comes back as it went, the record whole")
    func calls() throws {
        let record = Self.record()
        let methods: [ConnectionCall: String] = [
            .signInList: "connection.signIn.list",
            .signInPut(connection: "atlassian", record: record): "connection.signIn.put",
            .signInDelete(connection: "atlassian"): "connection.signIn.delete",
            .signInRename(from: "atlassian", to: "work.atlassian"): "connection.signIn.rename",
            .signInClientUnknown(connection: "atlassian", clientId: "client-1"): "connection.signIn.clientUnknown",
        ]
        for (call, method) in methods {
            #expect(call.method == method)
            #expect(call.changesState == (call != .signInList))
            #expect(try JSONValue(encoding: call).decode(ConnectionCall.self) == call)
        }
    }

    @Test("A state names the client the Mac signs in with again, never a secret one or one the server forgot")
    func state() throws {
        let signedIn = ConnectionSignInState(connection: "atlassian", record: Self.record(), serverURL: Self.url)
        #expect(signedIn.status == .signedIn(at: Date(timeIntervalSince1970: 1_763_560_920)))
        #expect(signedIn.client == Self.record().client)
        #expect(signedIn.client?.issuer == "https://auth.example.test")
        #expect(signedIn.client?.authMethod == MCPOAuthClient.AuthMethod.none)
        #expect(signedIn.client?.redirect == MCPOAuthRedirect(port: 50_123))

        let wire = try JSONValue(encoding: signedIn)
        #expect(try wire.decode(ConnectionSignInState.self) == signedIn)
        let text = String(bytes: try JSONEncoder().encode(wire), encoding: .utf8) ?? ""
        #expect(!text.contains("access-1") && !text.contains("refresh-1"))

        let secret = ConnectionSignInState(connection: "a", record: Self.record(secret: "s-1"), serverURL: Self.url)
        #expect(secret.client == nil)
        #expect(!(String(bytes: try JSONEncoder().encode(secret), encoding: .utf8) ?? "").contains("s-1"))
        let rejected = ConnectionSignInState(connection: "a", record: Self.record(rejected: true), serverURL: Self.url)
        #expect(rejected.client == nil)

        let moved = ConnectionSignInState(
            connection: "atlassian",
            record: Self.record(),
            serverURL: "https://other.example.test/mcp"
        )
        #expect(moved.status == .signedOut)
        let unkept = ConnectionSignInState(connection: "atlassian", record: Self.record(), serverURL: nil)
        #expect(unkept.status == signedIn.status)
        var expired = Self.record(signedIn: false)
        expired.expired = true
        #expect(ConnectionSignInState(connection: "a", record: expired, serverURL: Self.url).status == .expired)
    }

    @Test("Calls and sign-ins have topics of their own, the calls' snapshot a list: neither reads as the other")
    func snapshot() throws {
        let hostId = HostID(rawValue: "server")
        let call = ConnectionCallNews(
            connection: "atlassian",
            at: Self.at,
            failure: .keyChanged,
            caller: "an automation"
        )
        let state = ConnectionSignInState(connection: "atlassian", status: .expired, client: Self.record().client)
        let delivery = EventDelivery.snapshot(
            EventPosition(hostId: hostId, seq: 4),
            [
                TopicSnapshot(topic: .connections, payload: .array([try JSONValue(encoding: call)])),
                TopicSnapshot(topic: .connectionSignIns, payload: .array([try JSONValue(encoding: state)])),
            ]
        )
        #expect(HostConnections.news(in: delivery) == [call])
        #expect(HostConnections.signInNews(in: delivery) == .all([state]))

        let stray = EventDelivery.snapshot(
            EventPosition(hostId: hostId, seq: 4),
            [TopicSnapshot(topic: .connections, payload: .array([try JSONValue(encoding: state)]))]
        )
        #expect(HostConnections.news(in: stray).isEmpty)
        #expect(HostConnections.signInNews(in: stray) == nil)

        let none = EventDelivery.snapshot(
            EventPosition(hostId: hostId, seq: 4),
            [TopicSnapshot(topic: .connectionSignIns, payload: .null)]
        )
        #expect(HostConnections.signInNews(in: none) == .all([]))

        let event = try HostEvent(
            hostId: hostId,
            seq: 5,
            key: "atlassian",
            body: .connectionSignIn(state),
            at: Self.at,
            runId: UUID()
        )
        #expect(HostConnections.signInNews(in: .event(event)) == .changed(state))
        #expect(HostConnections.news(in: .event(event)).isEmpty)
        let callEvent = try HostEvent(
            hostId: hostId,
            seq: 6,
            key: "atlassian",
            body: .unknown(.connectionSignIns, kind: "connection.call", payload: try JSONValue(encoding: call)),
            at: Self.at,
            runId: UUID()
        )
        #expect(HostConnections.signInNews(in: .event(callEvent)) == nil)
    }
}
