import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// A claude that ends its turn while a workspace it created still works waits for it.
///
/// After `create_workspaces` its row says `waiting · 1 workspace` with a blue ring, and no notice comes.
/// Once the child's claude is done, so is the creator: a ring on its row, still no "Finished" of its own.
///
/// The stand-in claude makes the call itself (`mcp <tool> <arguments>` in `Scripts/fake-claude.sh`); its
/// agents' events are sent as the hook server hands them over.
enum WorkspaceWaitScenario {
    static let scenario = Scenario(
        block: .mcp,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Agents/AppStore+WorkspaceHolds.swift",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker+Create.swift",
            "Sources/DrakkarState/Agents/CreationCall.swift",
            "Sources/DrakkarState/Project/ProjectStore+ChildWorkspaces.swift",
            "Sources/DrakkarState/App/AppStore+Unseen.swift",
            "Sources/Drakkar/Debug/Scenarios/AgentStatusScenario.swift",
            "Sources/Drakkar/Debug/Scenarios/MergeToolScenario.swift",
        ).adding(Scenarios.tabs, Scenarios.newWorkspace),
        summary:
            "claude in a workspace calls create_workspaces for cart and ends its turn while cart's claude works: "
            + "its row says waiting · 1 workspace, no notice; cart's claude finishes — the creator is done with a "
            + "ring on its row and no Finished of its own"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeGitRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let (workspace, creator) = try await MergeToolScenario.claudeInNewWorkspace(
            window: window,
            project: project,
            s: s
        )
        let creatorTab = try s.found(project.tab(of: creator), "the creator's tab")

        try await s.prepare("The user gives claude a task (UserPromptSubmit)") {
            send(.userPromptSubmit, from: creator, s: s)
        }
        var made: (tab: TabModel, agent: PaneModel)?
        try await s.step("claude calls create_workspaces for cart", within: .seconds(30)) {
            let task = #"{"tasks":[{"task":"Add a cart","name":"cart","type":"feature"}]}"#
            s.user.type("mcp \(DrakkarMCPTools.createWorkspaces) \(task)\n", in: window)
        } expect: {
            let cart = try s.found(
                project.workspaces.first { $0 !== workspace && $0.createdBy == .agent },
                "the child workspace cart"
            )
            let tab = try s.found(project.tabs(for: cart).first, "the tab of cart")
            let agent = try s.found(tab.agentPane, "cart's claude")
            try ScenarioCheckFailure.requireEqual(creator.holdingWorkspaces, 1, "workspaces holding the creator")
            made = (tab, agent)
        }
        let (cartTab, cartAgent) = try s.found(made, "cart's tab and claude")

        try await s.step("Click cart's tab in the tab strip") {
            try s.user.press(try AgentStatusScenario.stripTab(cartTab, of: project, in: window, s: s))
        } expect: {
            try s.check(project.activeTab === cartTab, "cart's tab in front", got: "another tab")
        }
        try await s.prepare("The user looks at the window: a scenario's app never becomes active by itself") {
            AgentStatusScenario.look(at: project, s: s)
        }
        try await s.prepare("claude ends its turn while cart's claude works (Stop)") {
            send(.stop, from: creator, s: s)
        }
        try await s.step("Look at the creator's row") {
        } expect: {
            _ = try s.ui.label("waiting · 1 workspace", in: window)
            try ScenarioCheckFailure.requireEqual(
                creator.displayStatus,
                AgentStatus.waiting(agents: 0, workspaces: 1),
                "the creator's status"
            )
            try s.check(s.app.store.notices.isEmpty, "no notice", got: "\(s.app.store.notices.map(\.body))")
            let unseen = project.unseenEvent(of: creatorTab)
            try s.check(unseen == nil, "no unseen event", got: "\(String(describing: unseen))")
        }
        await s.shot("waiting-workspace", of: window)

        try await s.prepare("The user still looks at the window; cart's claude finishes its task (Stop)") {
            AgentStatusScenario.look(at: project, s: s)
            send(.stop, from: cartAgent, s: s)
        }
        try await s.step("Look at the creator's row") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(creator.displayStatus, AgentStatus.done, "the creator's status")
            try s.check(
                s.ui.labels("waiting · 1 workspace", in: window).isEmpty,
                "no waiting word",
                got: "still there"
            )
            try ScenarioCheckFailure.requireEqual(
                project.unseenEvent(of: creatorTab),
                AgentStatus.done,
                "the event of the creator's tab"
            )
            let own = s.app.store.notices.filter { $0.tabID == creatorTab.id }
            try s.check(own.isEmpty, "no notice of the creator", got: "\(own.map(\.body))")
        }
        await s.shot("done-after-workspace", of: window)
    }

    /// Sends the hook event `name` from the claude of `pane`, as the hook server hands it over.
    @MainActor
    private static func send(_ name: HookEvent.Name, from pane: PaneModel, s: ScenarioContext) {
        s.app.store.handle(HookEvent(name: name, sessionID: pane.sessionID ?? "session", agentID: pane.agentID))
    }
}
