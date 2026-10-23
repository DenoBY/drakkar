import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite("SessionEnvironment")
struct SessionEnvironmentTests {
    @Test("drops the markers of a foreign session and keeps the user's variables")
    func dropsSessionMarkers() {
        let environment = [
            "CLAUDECODE": "1", "CLAUDE_PID": "42", "CLAUDE_CODE_CHILD_SESSION": "1",
            "CLAUDE_CODE_SESSION_ID": "abc", "CLAUDE_CODE_ENTRYPOINT": "cli",
            "CLAUDE_CODE_EXECPATH": "/bin/claude", "CLAUDE_CODE_MESSAGING_TOKEN": "t",
            "PATH": "/usr/bin", "HOME": "/Users/x", "ANTHROPIC_API_KEY": "k",
            "CLAUDE_EFFORT": "high", "CLAUDE_CONFIG_DIR": "/c", "CLAUDE_CODE_USE_BEDROCK": "1",
            "CLAUDE_CODE_OAUTH_TOKEN": "o", "DRAKKAR_AGENT_ID": "a",
        ]
        #expect(
            SessionEnvironment.cleaned(environment) == [
                "PATH": "/usr/bin", "HOME": "/Users/x", "ANTHROPIC_API_KEY": "k",
                "CLAUDE_EFFORT": "high", "CLAUDE_CONFIG_DIR": "/c", "CLAUDE_CODE_USE_BEDROCK": "1",
                "CLAUDE_CODE_OAUTH_TOKEN": "o", "DRAKKAR_AGENT_ID": "a",
            ]
        )
    }

    @Test("drops a workspace's variables, so another place never looks like that workspace")
    func dropsWorkspaceVariables() {
        let launching = WorkspaceEnvironment.variables(
            name: "ws-1",
            linked: [
                WorkspaceLink.Member(
                    projectRoot: URL(filePath: "/p/front"),
                    worktree: URL(filePath: "/l/ws-1/front"),
                    base: "main"
                )
            ]
        )
        .merging(WorkspaceEnvironment.variables(ports: PortBlock(base: 41000, count: 10))) { _, port in port }
        .merging([WorkspaceEnvironment.agentWorktrees: "/w/agents/ws-1", "PATH": "/usr/bin"]) { _, own in own }
        #expect(launching.count == 9)
        #expect(SessionEnvironment.cleaned(launching) == ["PATH": "/usr/bin"])
    }

    @Test("a workspace's setup gets its own variables and none of the launching workspace's")
    func keepsOwnWorkspaceVariables() async throws {
        let launching = WorkspaceEnvironment.variables(name: "ws-1", linked: [])
            .merging(["DRAKKAR_LINKED_FRONT": "/l/ws-1/front", "PORT": "41000", "PATH": "/usr/bin:/bin"]) { _, own in
                own
            }
        let runner = SystemProcessRunner(environment: SessionEnvironment.cleaned(launching))
        let own = WorkspaceEnvironment.variables(name: "feature", linked: [])
        let output = try await runner.run(ProcessRequest(executable: "/usr/bin/env", environment: own)).stdoutText
        let printed = output.split(separator: "\n").filter { $0.hasPrefix("DRAKKAR_") || $0.hasPrefix("PORT=") }
        #expect(Set(printed) == ["DRAKKAR_WORKSPACE=feature", "DRAKKAR_WORKSPACE_KEY=feature"])
    }
}
