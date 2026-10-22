import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// An MCP request whose token header Claude Code left as `${DRAKKAR_TOKEN}` raises the red "claude can’t
/// use Drakkar’s tools" in the window; × closes it, and it does not come back that launch.
///
/// The stand-in claude has no version, so the notice says "This Claude Code".
enum ToolsNoticeScenario {
    static let title = "claude can’t use Drakkar’s tools"
    static let detail =
        "This Claude Code stopped filling in Drakkar’s settings for its tools. "
        + "Agents can’t create or merge workspaces until Drakkar is updated."

    static let scenario = Scenario(
        block: .mcp,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Window/HookNoticeStack.swift",
            "Sources/DrakkarUI/Components/NoticeView.swift",
            "Sources/DrakkarState/Agents/DrakkarTools.swift",
        ).adding(Scenarios.tabs),
        summary:
            "An MCP request with the header ${DRAKKAR_TOKEN} unfilled shows claude can’t use Drakkar’s tools, "
            + "This Claude Code…; × closes it, and a second such request shows nothing that launch"
    ) { s in
        let repo = try await s.prepare("Make the repository backend on main") {
            try await s.disk.makeGitRepository("backend")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        var claude: PaneModel?
        try await s.step("Choose File › New Claude Tab", within: .seconds(30)) {
            try s.user.choose("File", "New Claude Tab", in: window)
        } expect: {
            claude = try s.runningClaude(in: project)
        }
        let pane = try s.found(claude, "the claude pane")

        try await s.prepare("claude calls a tool with the token header it did not fill in") {
            try await callWithUnfilledToken(as: pane, s: s)
        }
        try await s.step("Look at the notice") {
        } expect: {
            let notice = try s.ui.label(title, in: window)
            _ = try s.ui.label(detail, in: window, inside: notice.superview)
        }
        await s.shot("tools-unreachable", of: window)

        try await s.step("Click × on the notice") {
            try s.user.press(try s.noticeCloseButton(of: try s.ui.label(title, in: window)))
        } expect: {
            try s.check(s.ui.labels(title, in: window).isEmpty, "the notice gone", got: "still on screen")
            try s.check(s.app.store.hookNotice == nil, "no hook server notice", got: "one left")
        }

        try await s.prepare("claude calls a tool with the unfilled token header again") {
            try await callWithUnfilledToken(as: pane, s: s)
        }
        // Nothing to wait for on its own: a new claude starting takes long enough for the request to be heard.
        try await s.step("Choose File › New Claude Tab", within: .seconds(30)) {
            try s.user.choose("File", "New Claude Tab", in: window)
        } expect: {
            let another = try s.runningClaude(in: project)
            try s.check(another !== pane, "a new claude pane", got: "the one before")
            try s.check(s.ui.labels(title, in: window).isEmpty, "no new notice", got: "“\(title)” again")
            try s.check(s.app.store.hookNotice == nil, "no hook server notice", got: "one raised")
        }
    }

    /// Sends a `tools/list` to the app's MCP server as a Claude Code that stopped filling in the headers
    /// Drakkar writes: the token header is `${DRAKKAR_TOKEN}` as it stands in the settings.
    private static func callWithUnfilledToken(as pane: PaneModel, s: ScenarioContext) async throws {
        let environment = try s.found(pane.command?.environment, "the claude pane's environment")
        let url = try s.found(environment[ClaudeEnvironment.hookURL].flatMap { URL(string: $0) }, "the hook URL")
        let token = try s.found(environment[ClaudeEnvironment.token], "the token")
        var request = URLRequest(url: HookEndpoint(url: url, token: token).mcpURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("${DRAKKAR_TOKEN}", forHTTPHeaderField: HookSettings.tokenHeader)
        request.setValue(pane.agentID, forHTTPHeaderField: HookSettings.agentHeader)
        request.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)
        let configuration = URLSessionConfiguration.ephemeral
        // Straight to 127.0.0.1, whatever proxy the Mac has.
        configuration.connectionProxyDictionary = [:]
        let (_, response) = try await URLSession(configuration: configuration).data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        try ScenarioCheckFailure.requireEqual(status, 401, "the server's answer to the unfilled token")
    }
}
