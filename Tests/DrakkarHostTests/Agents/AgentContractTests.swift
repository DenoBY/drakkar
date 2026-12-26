import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("What every agent gives general code")
struct AgentContractTests {
    private static let address = "http://127.0.0.1:4100/hook"

    private func adapter(of agent: AgentUnderTest, in folder: TempFolder) throws -> any HostAgentAdapter {
        try #require(
            agent.adapters(claude: ClaudeFolders(environment: [:], home: folder.url.path(percentEncoded: false)))[
                agent.kind
            ]
        )
    }

    private func request(_ files: AgentOwnValue, _ profile: AgentLaunchProfile = .regular) -> AgentCommandRequest {
        AgentCommandRequest(
            session: .request(sessionID: UUID().uuidString, prompt: "Hello"),
            addedFolders: [],
            profile: profile,
            flowFolders: [],
            files: files,
            agentID: "pane-1",
            hookURL: Self.address,
            token: "t0k"
        )
    }

    @Test(
        "Its modes have one that asks first, and a new automation's model is one it offers",
        arguments: AgentUnderTest.all
    )
    func modesAndModels(agent: AgentUnderTest) throws {
        let folder = try TempFolder()
        let definition = try adapter(of: agent, in: folder).agent
        let modes = definition.permissionModes.map(\.id)
        #expect(modes.contains(.manual))
        #expect(Set(modes).count == modes.count)
        if let model = definition.newAutomationModel { #expect(definition.models.map(\.id).contains(model)) }
    }

    @Test("It names an MCP tool by its server, and a tool it does not know by its own name", arguments: AgentUnderTest.all)
    func toolTitles(agent: AgentUnderTest) throws {
        let definition = try adapter(of: agent, in: TempFolder()).agent
        #expect(definition.toolTitle("mcp__drakkar__backlog_add") == "drakkar › backlog_add")
        #expect(definition.toolTitle("mcp__drakkar") == "mcp__drakkar")
        #expect(definition.toolTitle("made_up_tool") == "made_up_tool")
    }

    @Test(
        "It starts with the files its adapter wrote, tells where its hooks go, and takes no one else's files",
        arguments: AgentUnderTest.all
    )
    func startsWithItsOwnFiles(agent: AgentUnderTest) throws {
        let folder = try TempFolder()
        let adapter = try adapter(of: agent, in: folder)
        let written = try adapter.writeServerFiles(
            hookURL: Self.address,
            token: "t0k",
            in: ServerAgentFolders(support: folder.url, home: folder.url.path(percentEncoded: false), environment: [:]),
            env: [:]
        ).files
        let command = try adapter.agent.command(for: request(written.files))
        #expect(Array(command.arguments.suffix(2)) == ["--", "Hello"])
        #expect(command.environment[DrakkarEnvironment.agentID] == "pane-1")
        #expect(command.environment[DrakkarEnvironment.hookURL] == Self.address)
        #expect(command.environment[DrakkarEnvironment.token] == "t0k")
        #expect(throws: AgentLaunchError.filesMissing) {
            try adapter.agent.command(for: request(AgentOwnValue("another agent's")))
        }
    }
}
