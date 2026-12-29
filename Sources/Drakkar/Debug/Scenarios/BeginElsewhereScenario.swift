#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

enum BeginElsewhereScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarHost/Agents/Beginnings/",
            "Sources/DrakkarHost/Agents/EngineAgentActions.swift",
            "Sources/DrakkarHost/Tools/ToolApplies.swift",
            "Sources/DrakkarModel/Terminal/BracketedPaste.swift",
            "Sources/DrakkarProtocol/Agents/AgentActionCalls.swift",
            "Sources/DrakkarProtocol/Agents/AgentBeginCalls.swift",
            "Sources/DrakkarState/Agents/WindowApplies.swift",
            "Sources/DrakkarState/Agents/WindowApplies+Begin.swift",
            "Sources/DrakkarState/Scratch/ScratchStore+Begin.swift"
        ),
        summary:
            "A second client of the app's engine begins a workspace with a task: its row and its agent's tab appear "
            + "behind what the user looks at. What it writes reaches claude as one message beside the text left at its "
            + "prompt, Stop is Esc, and nothing is written while claude asks. A chat in Scratch begins behind too; "
            + "a workspace of a closed project is refused in words"
    ) { s in
        let stage = try await stage(s)
        let agent = try await workspaceBegun(stage)
        try await writtenTo(agent, stage)
        try await stopped(agent, stage)
        try await scratchBegun(stage)
        try await closedProjectRefused(stage)
    }

    private struct Stage {
        let s: ScenarioContext
        let window: NSWindow
        let project: ProjectStore
        let client: HostClient
        let id: ProjectID

        func begin(_ what: AgentBeginning, _ text: String, name: String? = nil) async throws -> AgentBeginAnswer {
            try await client.call(.agentBegin, AgentBeginParams(what: what, text: text, name: name))
        }

        func tell(_ event: String, _ fields: String = "", of agent: PaneModel) async {
            let session = agent.sessionID ?? ""
            let body = #"{"hook_event_name":"\#(event)","session_id":"\#(session)"\#(fields)}"#
            let engine = s.app.launched.thisMac.engine
            _ = await engine.receiveHook(
                HookRequest(route: .hook, agent: .claude, agentID: agent.agentID, body: Array(body.utf8))
            )
            await engine.waitForQueued()
        }

        func requireScreen(_ text: String, of agent: PaneModel) throws {
            let screen = try s.ui.screen(of: agent)
            try s.check(screen.contains(text), "“\(text)” in the pane", got: s.tail(screen))
        }
    }

    private static func stage(_ s: ScenarioContext) async throws -> Stage {
        let repo = try await s.prepare("Make shop") { try await s.disk.makeGitRepository("shop") }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let client = HostClient(
            identity: HostClient.Identity(
                build: AppBuild.build,
                client: ClientInfo(kind: .ios, id: "scenario-beginner", name: "Beginner"),
                requiresExactBuild: true
            )
        )
        try await s.prepare("Somebody away from the window connects") {
            _ = try await client.connect(
                over: await s.app.launched.thisMac.engine.connectInMemory(as: .responder)
            )
        }
        var id: ProjectID?
        try await s.step("They look for the projects of this Mac") {
        } expect: {
            let listed = try await HostProjects(client: client).list().projects
            id = listed.first { MultiRepoScenario.same($0.path, repo) && $0.obstacle == nil }?.id
            try s.check(
                id != nil,
                "shop ready",
                got: "\(listed.map { "\($0.name) \(String(describing: $0.obstacle))" })"
            )
        }
        return Stage(s: s, window: window, project: project, client: client, id: try s.found(id, "the id of shop"))
    }

    private static func workspaceBegun(_ stage: Stage) async throws -> PaneModel {
        let s = stage.s
        let inFront = stage.project.activeTab?.id
        var begun: BegunAgent?
        var agent: PaneModel?
        try await s.step("They begin a workspace: “Fix the cart”", within: .seconds(40)) {
            guard case .begun(let made) = try await stage.begin(.newWorkspace(project: stage.id), "Fix the cart") else {
                return
            }
            begun = made
        } expect: {
            try ScenarioCheckFailure.requireEqual(begun?.name, "fix-the-cart", "the name of the workspace")
            _ = try s.ui.workspaceRow("fix-the-cart", in: stage.window)
            let workspace = try s.found(
                stage.project.workspaces.first { $0.name == "fix-the-cart" },
                "the workspace"
            )
            let pane = try s.found(stage.project.tabs(for: workspace).first?.agentPane, "its agent's tab")
            try stage.requireScreen(FakeClaude.banner, of: pane)
            try s.check(stage.project.activeTab?.id == inFront, "the tab in front as it was", got: "another")
            agent = pane
        }
        await s.shot("begun-elsewhere", of: stage.window)
        return try s.found(agent, "the agent")
    }

    private static func writtenTo(_ agent: PaneModel, _ stage: Stage) async throws {
        let s = stage.s
        await stage.tell("SessionStart", #","source":"startup""#, of: agent)
        await stage.tell("UserPromptSubmit", #","prompt":"Fix the cart""#, of: agent)
        try await s.step("They write “carry on”") {
            let said = AgentSayParams(agentID: agent.agentID, text: "carry on")
            let isTaken = try await stage.client.call(.agentSay, said).isTaken
            try s.check(isTaken, "the message taken", got: "not taken")
        } expect: {
            try stage.requireScreen("carry on", of: agent)
            try stage.requireScreen(FakeClaude.reply, of: agent)
        }
        await stage.tell("PermissionRequest", #","tool_name":"Bash","tool_input":{"command":"ls"}"#, of: agent)
        var refusal: HostError?
        try await s.step("They write “yes” while claude asks") {
            do throws(HostError) {
                _ = try await stage.client.call(.agentSay, AgentSayParams(agentID: agent.agentID, text: "yes"))
            } catch {
                refusal = error
            }
        } expect: {
            try s.check(refusal == .refused(.agentAsks), "a refusal", got: "\(String(describing: refusal))")
            let screen = try s.ui.screen(of: agent)
            try s.check(!screen.contains("yes"), "nothing written", got: s.tail(screen))
        }
    }

    private static func stopped(_ agent: PaneModel, _ stage: Stage) async throws {
        let s = stage.s
        await stage.tell("PostToolUse", #","tool_name":"Bash","tool_input":{"command":"ls"}"#, of: agent)
        try await s.step("They stop the agent; the stand-in waits for a Return") {
            let params = AgentInterruptParams(agentID: agent.agentID)
            let wasWorking = try await stage.client.call(.agentInterrupt, params).wasWorking
            try s.check(wasWorking, "a working agent", got: "one at rest")
            try s.ui.terminal(of: agent).sendText("", submit: true)
        } expect: {
            try stage.requireScreen("Esc received.", of: agent)
        }
    }

    private static func scratchBegun(_ stage: Stage) async throws {
        let s = stage.s
        let scratch = s.app.store.scratch
        let tabs = scratch.tabs.count
        var agentID: String?
        try await s.step("They begin a chat in Scratch: “Think”") {
            guard case .begun(let begun) = try await stage.begin(.scratch, "Think") else { return }
            agentID = begun.agentID
        } expect: {
            try ScenarioCheckFailure.requireEqual(scratch.tabs.count, tabs + 1, "the tabs of Scratch")
            let pane = try s.found(scratch.tabs.last?.pane, "its agent")
            try ScenarioCheckFailure.requireEqual(pane.agentID, agentID, "the agent told")
            try stage.requireScreen(FakeClaude.banner, of: pane)
            try s.check(!scratch.isShown, "the Scratch window hidden", got: "shown")
        }
    }

    private static func closedProjectRefused(_ stage: Stage) async throws {
        let s = stage.s
        var answer: AgentBeginAnswer?
        try await s.prepare("Close shop") { s.app.store.appWindows.closeProject(stage.project) }
        try await s.step("They look for the projects again") {
        } expect: {
            let listed = try await HostProjects(client: stage.client).list().projects
            let obstacle = listed.first { $0.id == stage.id }?.obstacle
            try s.check(obstacle == .closedOnMac, "shop closed", got: "\(String(describing: obstacle))")
        }
        try await s.step("They begin a workspace of shop") {
            answer = try await stage.begin(.newWorkspace(project: stage.id), "Again")
        } expect: {
            guard case .refused(let refusal)? = answer else {
                throw ScenarioCheckFailure(expected: "a refusal", actual: "\(String(describing: answer))")
            }
            try ScenarioCheckFailure.requireEqual(refusal.reason, .projectClosed, "why")
            try ScenarioCheckFailure.requireEqual(
                refusal.message,
                "shop is closed. Open it in Drakkar on your Mac.",
                "the words"
            )
        }
    }
}
#endif
