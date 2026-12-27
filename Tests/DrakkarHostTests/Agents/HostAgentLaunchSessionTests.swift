import DrakkarModel
import DrakkarProtocol
import Testing

@testable import DrakkarHost

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Continue in terminal of a server's Inbox item: the host starts the run's session with what the run had.
@Suite("A session of an automation that a server's host starts")
struct HostAgentLaunchSessionTests {
    @Test("Only a session of an automation ends when idle: an agent of a tab, a workspace or Scratch does not")
    func endsWhenIdle() {
        let session = AgentLaunchProfile.automationSession(tools: [], files: AgentOwnValue("files"), model: nil)
        #expect(session.endsWhenIdle)
        #expect(!AgentLaunchProfile.regular.endsWhenIdle)
        #expect(!AgentLaunchProfile.clean(permissionMode: .manual).endsWhenIdle)
    }

    @Test("It resumes in the automation's folder with the run's tools, servers, model and project, and status only")
    func automationSession() throws {
        let session = UUID().uuidString.lowercased()
        let agent = UUID().uuidString
        let params = AgentRunParams(
            agent: .claude,
            session: .resume(sessionID: session),
            cwd: "/home/dev/.drakkar-host/machines/k/state/automations/night-logs",
            environment: [:],
            size: TerminalSize(cols: 80, rows: 24),
            placement: AgentPlacement(agentID: agent, workspace: nil),
            profile: .automationSession(item: UUID())
        )
        let files = AgentLaunchFiles(
            hookURL: "http://127.0.0.1:4000/hook",
            token: "t",
            files: AgentOwnValue(
                ClaudeLaunchFiles(
                    settings: URL(filePath: "/h/settings.json"),
                    mcpConfig: URL(filePath: "/h/mcp.json"),
                    cleanSettings: URL(filePath: "/h/clean.json")
                )
            ),
            allowCleanStart: true
        )
        let launch = AutomationSessionLaunch(
            folder: "/home/dev/.drakkar-host/machines/k/state/automations/night-logs",
            project: "/home/dev/projects/sundial",
            tools: [],
            files: AgentOwnValue(ClaudeAutomationFiles(mcpConfig: URL(filePath: "/s/mcp.json"), plugin: nil)),
            model: "sonnet"
        )
        let launched = try HostAgentLaunch.terminal(
            for: params,
            parts: HostAgentLaunch.Parts(
                agent: ClaudeAgent(),
                program: URL(filePath: "/home/dev/.drakkar-host/claude/bin/claude"),
                files: files,
                flowFolders: ["/plugins"],
                environment: ["CLAUDE_CONFIG_DIR": "/home/dev/.drakkar-host/claude/config"],
                sessionByWorkspaceID: false,
                automationSession: launch
            )
        )
        #expect(launched.endsWhenIdle)
        let terminal = launched.terminal
        let arguments = Array(try #require(terminal.command).dropFirst())
        #expect(terminal.cwd == launch.folder)
        #expect(arguments.contains(session))
        #expect(arguments.contains("--add-dir") && arguments.contains("/home/dev/projects/sundial"))
        #expect(arguments.contains("--strict-mcp-config") && arguments.contains("/s/mcp.json"))
        #expect(arguments.contains("sonnet"))
        // Its settings only report its status: not the regular ones, no flows, not Drakkar's own servers.
        #expect(arguments.contains("/h/clean.json") && !arguments.contains("/h/settings.json"))
        #expect(!arguments.contains("/plugins") && !arguments.contains("/h/mcp.json"))
        #expect(terminal.environment[DrakkarEnvironment.agentID] == agent)
        #expect(terminal.environment["CLAUDE_CONFIG_DIR"] == "/home/dev/.drakkar-host/claude/config")
    }
}
