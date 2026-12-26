import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// `workspace_setup_guide`: the rules of a good setup, read before saving settings, and the line of the MCP
/// instructions that sends an agent there.
@Suite("workspace_setup_guide", .serialized, .hangGuard)
@MainActor
struct WorkspaceSetupGuideToolTests {
    private static let hostAgents = AgentDefinitions([ClaudeAgent()]).registry

    /// Calls the guide from a shell pane in the main checkout of the project at `folder`.
    private func guide(
        in disk: DiskWorkspaces,
        folder: URL,
        arguments: [String: JSONValue] = [:]
    ) async throws -> (result: MCPToolResult, instructions: String?) {
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(folder)
        let pane = try #require(
            project.tabState.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first
        )
        let tools = DrakkarTools(app: disk.app)
        let result = await tools.call(
            tool: WorkspaceSettingsMCPTools.workspaceSetupGuide,
            arguments: arguments,
            agentID: pane.agentID
        )
        return (result, await tools.instructions(forAgent: pane.agentID))
    }

    @Test("A project of one repository gets the rules; the instructions say to read them before saving settings")
    func oneRepository() async throws {
        let disk = try await DiskWorkspaces()
        let (result, instructions) = try await guide(in: disk, folder: disk.repo())
        #expect(!result.isError)
        #expect(result.text == WorkspaceSetupGuide.rules(agents: Self.hostAgents))
        #expect(!result.text.contains("Projects of a folder"))
        #expect(
            instructions?.contains("Before saving or changing workspace settings, read workspace_setup_guide.") == true
        )
    }

    @Test("A folder of several repositories gets the rules and then those of its projects")
    func folderOfSeveral() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web"])
        let (result, _) = try await guide(in: disk, folder: disk.repo("ivroshe"))
        #expect(!result.isError)
        #expect(
            result.text == WorkspaceSetupGuide.rules(agents: Self.hostAgents) + "\n\n"
                + WorkspaceSetupGuide.folderRules
        )
    }

    @Test("The guide takes no arguments")
    func noArguments() async throws {
        let disk = try await DiskWorkspaces()
        let (result, _) = try await guide(in: disk, folder: disk.repo(), arguments: ["project": "api"])
        #expect(result.isError)
        #expect(result.text == "`project` is not an argument: workspace_setup_guide takes none.")
    }
}
