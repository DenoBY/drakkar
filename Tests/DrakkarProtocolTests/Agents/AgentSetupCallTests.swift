import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

/// `agentSetup.*`: the calls name the agent they are for, and read as before without one, as `claude.*` sent them.
struct AgentSetupCallTests {
    private static let id = UUID()

    private static func json(_ value: some Encodable) throws -> JSONValue {
        try RPCCoding.decode(JSONValue.self, from: try RPCCoding.encode(value))
    }

    @Test func methodsAreNamedByTheGroup() {
        let calls: [AgentSetupCall] = [
            .status, .install(version: nil, id: Self.id), .instructionsList, .instructionsSync(files: []),
            .settingsSync(settings: .object([:])), .authStatus, .authLogin(id: Self.id),
            .authSubmitCode(id: Self.id, code: "c"), .authSetToken(kind: .apiKey, value: "v"), .authLogout,
            .stop(id: Self.id), .proxySet(proxy: nil), .proxyCheck,
        ]
        #expect(
            calls.map(\.method) == [
                "agentSetup.status", "agentSetup.install", "agentSetup.instructions.list",
                "agentSetup.instructions.sync", "agentSetup.settings.sync", "agentSetup.auth.status",
                "agentSetup.auth.login", "agentSetup.auth.submitCode", "agentSetup.auth.setToken",
                "agentSetup.auth.logout", "agentSetup.stop", "agentSetup.proxy.set", "agentSetup.proxy.check",
            ]
        )
    }

    @Test func paramsCarryTheCallsKeysAndTheAgent() throws {
        let version = try #require(ClaudeVersion("2.1.319"))
        let params = AgentSetupParams(.install(version: version, id: Self.id), agent: .claude)
        #expect(
            try Self.json(params)
                == .object([
                    "install": .object([
                        "version": try Self.json(version), "id": .string(Self.id.uuidString),
                    ]),
                    "agent": .string("claude"),
                ])
        )
        #expect(try RPCCoding.decode(AgentSetupParams.self, from: try RPCCoding.encode(params)) == params)
        let status = AgentSetupParams(.status, agent: .claude)
        #expect(try Self.json(status) == .object(["status": .object([:]), "agent": .string("claude")]))
        #expect(try RPCCoding.decode(AgentSetupParams.self, from: try RPCCoding.encode(status)) == status)
    }

    @Test func paramsWithoutAnAgentAreTheDefaultAgents() throws {
        let old = Array(#"{"authSubmitCode":{"id":"\#(Self.id.uuidString)","code":"c"}}"#.utf8)
        #expect(
            try RPCCoding.decode(AgentSetupParams.self, from: old)
                == AgentSetupParams(.authSubmitCode(id: Self.id, code: "c"), agent: .defaultAgent)
        )
        #expect(
            try RPCCoding.decode(AgentSetupParams.self, from: Array(#"{"status":{}}"#.utf8))
                == AgentSetupParams(.status, agent: .defaultAgent)
        )
    }
}
