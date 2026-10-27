import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// A claude that ends its turn while a workspace it created still works waits for it.
///
/// After `create_workspaces` its row says `waiting · 1 workspace` with a blue ring, and no notice comes;
/// its `Stop` hook waits in the background for the child's report. A `/clear` of the creator moves the
/// child's marker onto its new session, and the creator still waits. Once the child's claude is done, the
/// creator's hook wakes it with the child's last message: it takes the report up as working, with no ring
/// until that turn ends. The user's own prompt to the waiting creator ends with Finished though it still waits.
/// Closing the waiting creator's tab asks with the close dialog, which names the workspace
/// it waits for. When the child's claude ends in error instead, the creator is an error: a red ring, no
/// notice of its own; its next `Stop` gets the error report at once, and `workspace_status` shows it as
/// `result`. A child whose claude ends its turn while its check runs in the background wakes the creator with
/// that turn's message at once and still holds it: the creator's next `Stop` waits again, for its final report.
///
/// The stand-in claude makes the call itself (`mcp <tool> <arguments>` in `Scripts/fake-claude.sh`) and
/// runs Drakkar's `Stop` command hook (`stop`); its agents' events are sent as the hook server hands them
/// over.
enum WorkspaceWaitScenario {
    static let scenario = Scenario(
        block: .mcp,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Agents/AppStore+WorkspaceHolds.swift",
            "Sources/DrakkarState/Agents/AppStore+WorkspaceReports.swift",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker+List.swift",
            "Sources/DrakkarServices/Claude/HookSettings.swift",
            "Sources/DrakkarServices/Claude/HookServer.swift",
            "Sources/DrakkarUI/Dialogs/ProjectDialogs.swift",
            "Scripts/fake-claude.sh",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker+Create.swift",
            "Sources/DrakkarState/Agents/CreationCall.swift",
            "Sources/DrakkarState/Project/ProjectStore+ChildWorkspaces.swift",
            "Sources/DrakkarState/App/AppStore+Unseen.swift",
            "Sources/DrakkarServices/Worktree/GitWorktreeManager+Links.swift",
            "Sources/Drakkar/Debug/Scenarios/AgentStatusScenario.swift",
            "Sources/Drakkar/Debug/Scenarios/MergeToolScenario.swift",
        ).adding(Scenarios.tabs, Scenarios.newWorkspace),
        summary:
            "claude in a workspace calls create_workspaces for cart and ends its turn while cart's claude works: "
            + "its Stop hook waits for cart's report, its row says waiting · 1 workspace, no notice; the creator's "
            + "/clear moves cart's marker onto its new session and it still says waiting · 1 workspace, its hook "
            + "still waiting; cart's claude finishes — its hook wakes the creator with Workspace cart finished and "
            + "cart's last message, the wake turns it working with no ring, and the end of that turn is done with a "
            + "ring; next turn the user's question to the waiting creator is answered with Finished while it still "
            + "says waiting · 1 workspace; Close tab "
            + "on the waiting creator asks: claude is waiting for 1 workspace (cart), Reports of its workspaces "
            + "still reach it; Cancel; cart's claude fails (StopFailure) — the creator says error with a ring and no "
            + "notice of its own; its next Stop hook wakes it at once with Workspace cart ended in error, and "
            + "workspace_status shows the report as result; cart's claude ends its next turn while check.sh runs in "
            + "the background — the creator's hook wakes it at once with Workspace cart is not finished and that "
            + "message, its next Stop hook waits again with waiting · 1 workspace, and cart's final turn wakes it "
            + "with Workspace cart finished"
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
        var child: WorkspaceModel?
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
            // The strip makes its tabs again on every change of an agent's status and lays them out on the
            // next pass: the click comes once cart's tab has its place.
            let button = try AgentStatusScenario.stripTab(tab, of: project, in: window, s: s)
            try s.check(UIProbe.isOnScreen(button), "cart's tab laid out in the strip", got: "not yet")
            child = cart
            made = (tab, agent)
        }
        let cart = try s.found(child, "the child workspace cart")
        let (cartTab, cartAgent) = try s.found(made, "cart's tab and claude")

        try await s.step("claude's turn ends: its Stop hook waits in the background for cart's report") {
            try s.requireTyping(into: creator, in: window)
            s.user.type("stop\n", in: window)
        } expect: {
            try s.check(s.app.store.waitsForReports(creator), "the creator's hook waiting", got: "not waiting")
            let screen = try s.ui.screen(of: creator)
            try s.check(!screen.contains(FakeClaude.notWoken), "the hook still running", got: "it ended: \(screen)")
        }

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

        let cleared = UUID().uuidString.lowercased()
        try await s.prepare("The user clears the creator's context with /clear (SessionEnd, SessionStart)") {
            send(.sessionEnd, from: creator, reason: "clear", s: s)
            send(.sessionStart, from: creator, session: cleared, source: "clear", s: s)
        }
        try await s.step("Look at cart's marker and the creator's row") {
        } expect: {
            let gitDir = try await s.disk.git(["rev-parse", "--path-format=absolute", "--git-dir"], in: cart.path)
            let marker = WorktreeMarkerStore.read(gitdir: URL(filePath: gitDir, directoryHint: .isDirectory))
            try ScenarioCheckFailure.requireEqual(marker?.sessionID, cleared, "the session in cart's marker")
            try ScenarioCheckFailure.requireEqual(marker?.paneID, creator.agentID, "the pane in cart's marker")
            try s.check(s.app.store.waitsForReports(creator), "the creator's hook still waiting", got: "it ended")
            _ = try s.ui.label("waiting · 1 workspace", in: window)
            try ScenarioCheckFailure.requireEqual(
                creator.displayStatus,
                AgentStatus.waiting(agents: 0, workspaces: 1),
                "the creator's status"
            )
        }

        try await s.prepare(
            "The user still looks at the window; Claude Code takes its time to wake claude; cart's claude finishes "
                + "its task (Stop)"
        ) {
            AgentStatusScenario.look(at: project, s: s)
            // Longer than the steps below: until the wake prompt is sent, nothing else ends the creator's wait.
            s.app.store.agentWakeGrace = .seconds(120)
            send(.stop, from: cartAgent, message: "Cart added; 12 tests pass.", s: s)
        }
        try await s.step("Look at the creator's terminal") {
        } expect: {
            let screen = try s.ui.screen(of: creator)
            try s.check(
                screen.contains(FakeClaude.woken + "Drakkar:")
                    && screen.contains("Workspace cart finished:") && screen.contains("Cart added; 12 tests pass."),
                "the creator woken with cart's report",
                got: screen
            )
            try s.check(!s.app.store.waitsForReports(creator), "the hook answered", got: "still waiting")
            // cart no longer holds it, but the report is about to wake it: no done, no ring, no Finished.
            _ = try s.ui.label("waiting · 1 workspace", in: window)
            try ScenarioCheckFailure.requireEqual(
                creator.displayStatus,
                AgentStatus.waiting(agents: 0, workspaces: 1),
                "the creator's status before the wake"
            )
            let unseen = project.unseenEvent(of: creatorTab)
            try s.check(unseen == nil, "no ring before the wake", got: "\(String(describing: unseen))")
            let own = s.app.store.notices.filter { $0.tabID == creatorTab.id }
            try s.check(own.isEmpty, "no notice of the creator before the wake", got: "\(own.map(\.body))")
        }
        try await s.prepare("Claude Code wakes claude with the report (UserPromptSubmit of a task notification)") {
            send(.userPromptSubmit, from: creator, prompt: wakePrompt, s: s)
        }
        try await s.step("Look at the creator's row") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(creator.displayStatus, AgentStatus.working, "the creator's status")
            try ScenarioCheckFailure.requireEqual(creator.holdingWorkspaces, 0, "workspaces holding the creator")
            try s.check(
                s.ui.labels("waiting · 1 workspace", in: window).isEmpty,
                "no waiting word",
                got: "still there"
            )
            let unseen = project.unseenEvent(of: creatorTab)
            try s.check(unseen == nil, "no ring on the creator's row", got: "\(String(describing: unseen))")
            let own = s.app.store.notices.filter { $0.tabID == creatorTab.id }
            try s.check(own.isEmpty, "no notice of the creator", got: "\(own.map(\.body))")
        }
        try await s.prepare("claude ends the turn it took up the report in (Stop)") {
            send(.stop, from: creator, s: s)
        }
        try await s.step("Look at the creator's row") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(creator.displayStatus, AgentStatus.done, "the creator's status")
            try ScenarioCheckFailure.requireEqual(
                project.unseenEvent(of: creatorTab),
                AgentStatus.done,
                "the event of the creator's tab"
            )
        }
        await s.shot("done-after-workspace", of: window)

        try await s.prepare("The user gives claude and cart's claude another task (UserPromptSubmit)") {
            send(.userPromptSubmit, from: creator, s: s)
            send(.userPromptSubmit, from: cartAgent, s: s)
        }
        try await s.step("Look at the creator's row") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(creator.holdingWorkspaces, 1, "workspaces holding the creator")
        }
        try await s.prepare("claude ends its turn while cart's claude works (Stop)") {
            send(.stop, from: creator, s: s)
        }
        try await s.step("Look at the creator's row") {
        } expect: {
            _ = try s.ui.label("waiting · 1 workspace", in: window)
        }
        try await answerWhileWaiting(creator, in: creatorTab, of: project, window: window, s: s)
        try await closeAsks(creatorTab, of: project, in: window, s: s)
        try await s.prepare("The user still looks at the window; cart's claude hits a rate limit (StopFailure)") {
            AgentStatusScenario.look(at: project, s: s)
            send(.stopFailure, from: cartAgent, error: "rate_limit", s: s)
        }
        try await s.step("Look at the creator's row") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(creator.displayStatus, AgentStatus.error, "the creator's status")
            try ScenarioCheckFailure.requireEqual(creator.statusWord, "error", "the creator's word")
            try s.check(
                s.ui.labels("waiting · 1 workspace", in: window).isEmpty,
                "no waiting word",
                got: "still there"
            )
            try ScenarioCheckFailure.requireEqual(
                project.unseenEvent(of: creatorTab),
                AgentStatus.error,
                "the event of the creator's tab"
            )
            let own = s.app.store.notices.filter { $0.tabID == creatorTab.id }
            try s.check(own.isEmpty, "no notice of the creator", got: "\(own.map(\.body))")
        }
        await s.shot("error-after-workspace", of: window)

        try await s.step("Click the creator's tab in the tab strip") {
            try s.user.press(try AgentStatusScenario.stripTab(creatorTab, of: project, in: window, s: s))
        } expect: {
            try s.check(project.activeTab === creatorTab, "the creator's tab in front", got: "another tab")
            try s.requireTyping(into: creator, in: window)
        }
        try await s.step("claude's next turn ends: its Stop hook gets cart's error report at once") {
            s.user.type("stop\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: creator)
            try s.check(
                screen.contains("Workspace cart ended in error:") && screen.contains("Error: rate_limit"),
                "the creator woken with cart's error report",
                got: screen
            )
        }
        try await s.step("claude calls workspace_status for cart") {
            s.user.type(#"mcp \#(DrakkarMCPTools.workspaceStatus) {"workspace":"cart"}"# + "\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: creator)
            try s.check(screen.contains(#""result":{"outcome":"error""#), "cart's report as result", got: screen)
        }
        try await pausedChild(cartAgent, creator: creator, in: window, s: s)
    }

    /// Has the child's claude pause for its check in the background: the creator is woken with that turn's
    /// message, waits again, and is woken with the child's final report.
    @MainActor
    private static func pausedChild(
        _ child: PaneModel,
        creator: PaneModel,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.prepare(
            "claude takes up cart's error report and ends that turn; the user gives cart's claude another task "
                + "(UserPromptSubmit, Stop, UserPromptSubmit)"
        ) {
            send(.userPromptSubmit, from: creator, prompt: wakePrompt, s: s)
            send(.stop, from: creator, s: s)
            send(.userPromptSubmit, from: child, s: s)
        }
        try await s.step("claude's Stop hook waits for cart's report") {
            s.user.type("stop\n", in: window)
        } expect: {
            try s.check(s.app.store.waitsForReports(creator), "the creator's hook waiting", got: "not waiting")
            _ = try s.ui.label("waiting · 1 workspace", in: window)
        }
        try await s.prepare("cart's claude ends its turn while check.sh runs in the background (Stop with a shell)") {
            send(
                .stop,
                from: child,
                message: "I'll go on once check.sh ends.",
                shells: ["b1": "Scripts/check.sh"],
                s: s
            )
        }
        try await s.step("Look at the creator's terminal") {
        } expect: {
            let screen = try s.ui.screen(of: creator)
            try s.check(
                screen.contains("Workspace cart is not finished:") && screen.contains("I'll go on once check.sh ends."),
                "the creator woken with cart's pause",
                got: screen
            )
            try ScenarioCheckFailure.requireEqual(child.statusWord, "waiting · 1 shell", "cart's word")
            try ScenarioCheckFailure.requireEqual(creator.holdingWorkspaces, 1, "workspaces holding the creator")
        }
        try await s.prepare("Claude Code wakes claude with the report; it ends that turn (UserPromptSubmit, Stop)") {
            send(.userPromptSubmit, from: creator, prompt: wakePrompt, s: s)
            send(.stop, from: creator, s: s)
        }
        try await s.step("claude's Stop hook waits again for cart's report") {
            s.user.type("stop\n", in: window)
        } expect: {
            try s.check(s.app.store.waitsForReports(creator), "the creator's hook waiting", got: "not waiting")
            _ = try s.ui.label("waiting · 1 workspace", in: window)
        }
        try await s.prepare(
            "check.sh ends: Claude Code wakes cart's claude, which finishes (UserPromptSubmit of a task notification, "
                + "Stop)"
        ) {
            send(.userPromptSubmit, from: child, prompt: "<task-notification>\n<task-id>b1</task-id>", s: s)
            send(.stop, from: child, message: "All checks pass.", shells: [:], s: s)
        }
        try await s.step("Look at the creator's terminal") {
        } expect: {
            let screen = try s.ui.screen(of: creator)
            try s.check(screen.contains("All checks pass."), "the creator woken with cart's final report", got: screen)
            try s.check(!s.app.store.waitsForReports(creator), "the hook answered", got: "still waiting")
        }
    }

    /// Has the user prompt the waiting creator, whose answer ends with Finished though it still waits, and
    /// closes that notice.
    @MainActor
    private static func answerWhileWaiting(
        _ creator: PaneModel,
        in tab: TabModel,
        of project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.prepare("The user asks the waiting claude a question; it answers (UserPromptSubmit, Stop)") {
            send(.userPromptSubmit, from: creator, s: s)
            send(.stop, from: creator, s: s)
        }
        let title = project.noticeTitle(of: tab)
        try await s.step("Look at the creator's row and the notices") {
        } expect: {
            _ = try s.ui.label("waiting · 1 workspace", in: window)
            let own = s.app.store.notices.filter { $0.tabID == tab.id }
            try ScenarioCheckFailure.requireEqual(
                own.map(\.kind),
                [AgentNotification.Kind.finished],
                "the notices of the creator"
            )
            _ = try s.ui.label(title, in: window)
        }
        await s.shot("answer-while-waiting", of: window)
        try await s.step("Click × on the notice") {
            try s.user.press(try s.noticeCloseButton(of: try s.ui.label(title, in: window)))
        } expect: {
            let own = s.app.store.notices.filter { $0.tabID == tab.id }
            try s.check(own.isEmpty, "no notice of the creator", got: "\(own.map(\.body))")
        }
    }

    /// Asks to close the waiting creator's tab from its menu in the strip, checks the close dialog's words for
    /// an agent that waits only for its workspaces, and cancels.
    @MainActor
    private static func closeAsks(_ tab: TabModel, of project: ProjectStore, in window: NSWindow, s: ScenarioContext)
        async throws
    {
        try await s.step("Right-click the creator's tab in the tab strip") {
            try s.user.rightClick(try AgentStatusScenario.stripTab(tab, of: project, in: window, s: s))
        } expect: {
            _ = try s.ui.menuItem("Close tab", in: window)
        }
        try await s.step("Click Close tab") {
            try s.user.press(try s.ui.menuItem("Close tab", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Close", in: window)
            _ = try s.ui.label("claude is waiting for 1 workspace", in: window, inside: dialog)
            _ = try s.ui.label("(cart)", in: window, inside: dialog)
            let hint = UIProbe.subtree(dialog).compactMap { $0 as? NSTextField }.first {
                $0.stringValue.hasSuffix("Reports of its workspaces still reach it.")
            }
            try s.check(hint != nil, "the hint that reports still reach it", got: s.ui.summary(of: window))
            _ = try s.ui.button("Keep running in the background", in: window, inside: dialog)
        }
        await s.shot("close-waiting-creator", of: window)
        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Close", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Close", in: window) == nil, "the dialog closed", got: "still open")
            try s.check(project.openTabs.contains { $0 === tab }, "the creator's tab open", got: "closed")
        }
    }

    /// The prompt Claude Code wakes an agent with when its async `Stop` hook exits 2.
    private static let wakePrompt =
        "<task-notification>\n<summary>Stop hook feedback</summary>\n</task-notification>"

    /// Sends the hook event `name` from the claude of `pane`, as the hook server hands it over: on
    /// `session`, the pane's own unless given, with the `source`, `reason`, `error`, last message, prompt and
    /// running background shells (commands by id) Claude Code gives.
    @MainActor
    private static func send(
        _ name: HookEvent.Name,
        from pane: PaneModel,
        session: String? = nil,
        source: String? = nil,
        reason: String? = nil,
        error: String? = nil,
        message: String? = nil,
        prompt: String? = nil,
        shells: [String: String]? = nil,
        s: ScenarioContext
    ) {
        s.app.store.handle(
            HookEvent(
                name: name,
                sessionID: session ?? pane.sessionID ?? "session",
                agentID: pane.agentID,
                error: error,
                source: source,
                reason: reason,
                prompt: prompt,
                lastAssistantMessage: message,
                backgroundAgents: shells.map { _ in [] },
                backgroundTasks: shells?.mapValues { _ in .shell },
                backgroundCommands: shells
            )
        )
    }
}
