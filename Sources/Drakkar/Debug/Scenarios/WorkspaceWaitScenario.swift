#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// A claude that ends its turn while a workspace it created still works waits for it.
///
/// After `create_workspaces` its answer is told with Finished, and its row says `waiting · 1 workspace` with a blue ring;
/// its `Stop` hook waits in the background for the child's report. A `/clear` of the creator notes its new session
/// in the child's marker as the stand-in, and the creator still waits. Once the child's claude is done, the
/// creator's hook wakes it with the child's last message: it takes the report up as working, with no ring
/// until that turn ends, as the `/clear` ended the conversation of its answer. An answer the user has not seen keeps its
/// ring when a message wakes the creator. The user's next prompt to the waiting creator ends with Finished too.
/// Closing the waiting creator's tab asks with the close dialog, which names the workspace
/// it waits for. When the child's claude ends in error instead, the creator is an error: a red ring, no
/// notice of its own; its next `Stop` gets the error report at once, and `workspace_status` shows it as
/// `result`. A child whose claude ends its turn while its check runs in the background wakes the creator with
/// that turn's message at once and still holds it: the creator's next `Stop` waits again, for its final report.
/// A child done for a moment while its background agents hand back their results holds the creator again: the
/// ring of that release goes, unless the creator answered out of the user's sight; its dot says waiting. A child
/// whose claude runs into the usage limit is no failure: the creator shows `limit · HH:mm` too, with a grey ring
/// and no notice of its own, and its `Stop` hook gets the child's report only after the user's next prompt. A child
/// whose background agent handed back its result and ended its turn with its shell left running is done, and the
/// creator's `merge_workspace` merges it.
///
/// The stand-in claude makes the call itself (`mcp <tool> <arguments>` in `Scripts/fake-claude.sh`) and
/// runs Drakkar's `Stop` command hook (`stop`); its agents' events are sent as the hook server hands them
/// over.
enum WorkspaceWaitScenario {
    static let scenario = Scenario(
        block: .mcp,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Agents/AgentRuns+WorkspaceHolds.swift",
            "Sources/DrakkarState/Agents/AgentRuns+WorkspaceReports.swift",
            "Sources/DrakkarState/Agents/AgentRuns+WorkTold.swift",
            "Sources/Drakkar/EngineHooks.swift",
            "Sources/DrakkarHost/Tools/WorkspaceTools.swift",
            "Sources/DrakkarHost/Tools/WorkspaceTools+Facts.swift",
            "Sources/DrakkarHost/Tools/ToolProject.swift",
            "Sources/DrakkarHost/Claude/AgentFiles/HookSettings.swift",
            "Sources/DrakkarServices/HookServer/HookServer.swift",
            "Sources/DrakkarUI/Dialogs/ProjectDialogs.swift",
            "Sources/DrakkarUI/Components/StatusDot.swift",
            "Scripts/fake-claude.sh",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker+Create.swift",
            "Sources/DrakkarState/Agents/CreationCall.swift",
            "Sources/DrakkarState/Project/Creation/WorkspaceCreation+Children.swift",
            "Sources/Drakkar/Debug/Scenarios/AgentStatusScenario.swift",
            "Sources/Drakkar/Debug/Scenarios/MergeToolScenario.swift",
            "Sources/DrakkarModel/Claude/Hooks/ClaudeHookTranslator.swift",
        ).adding(Scenarios.agentNotices, Scenarios.tabs, Scenarios.newWorkspace),
        summary:
            "claude in a workspace calls create_workspaces for cart and ends its turn while cart's claude works: "
            + "its Stop hook waits for cart's report, its row says waiting · 1 workspace, its answer is told with Finished; the creator's "
            + "/clear notes its new session in cart's marker and it still says waiting · 1 workspace, its hook "
            + "still waiting; cart's claude finishes — its hook wakes the creator with Workspace cart finished and "
            + "cart's last message, the wake turns it working, the ring of its answer gone with /clear, and the end of that turn is done with a "
            + "ring; next turn the user's question to the waiting creator is answered with Finished while it still "
            + "says waiting · 1 workspace, and a message that wakes it leaves the ring of that answer; Close tab "
            + "on the waiting creator asks: Claude is waiting for 1 workspace (cart), Reports of its workspaces "
            + "still reach it; Cancel; cart's claude fails (StopFailure) — the creator says error with a ring and no "
            + "notice of its own; its next Stop hook wakes it at once with Workspace cart ended in error, and "
            + "workspace_status shows the report as result; cart's claude ends its next turn while check.sh runs in "
            + "the background — the creator's hook wakes it at once with Workspace cart is not finished and that "
            + "message, its next Stop hook waits again with waiting · 1 workspace, and cart's final turn wakes it "
            + "with Workspace cart finished; cart's claude stops for a moment while its background agents hand back "
            + "results — the creator, done with a ring, waits again with no ring once cart is woken, its dot blue; "
            + "its answer the user has not seen keeps the ring around the waiting dot, muted inside the green "
            + "ring, when cart holds it again; "
            + "cart's claude runs into the usage limit — cart and the creator say limit · HH:mm, the creator a grey "
            + "ring and no notice of its own; its Stop hook waits without the report, and after the user's prompt "
            + "its next Stop hook wakes it with Workspace cart hit the usage limit; it resets at HH:mm; cart's "
            + "background agent hands back its result with SubagentHandback and ends its turn with its shell running, "
            + "and cart's claude stops with both listed — cart is done, and the creator's merge_workspace merges it"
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
                project.workspaces.first { $0 !== workspace && $0.record.createdBy == .agent },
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
            try s.check(
                s.app.store.agentRuns.waitsForReports(creator),
                "the creator's hook waiting",
                got: "not waiting"
            )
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
            try ScenarioCheckFailure.requireEqual(
                project.unseenEvent(of: creatorTab),
                AgentStatus.done,
                "the event of the creator's tab"
            )
            _ = try s.notice("Claude finished", saying: project.noticeTitle(of: creatorTab), in: window)
        }
        await s.shot("waiting-workspace", of: window)
        try await closeAnswerNotice(of: creatorTab, in: project, window: window, s: s)

        let asked = creator.sessionID
        let cleared = UUID().uuidString.lowercased()
        try await s.prepare("The user clears the creator's context with /clear (SessionEnd, SessionStart)") {
            send(.sessionEnd, from: creator, reason: "clear", s: s)
            send(.sessionStart, from: creator, session: cleared, source: "clear", s: s)
        }
        try await s.step("Look at cart's marker and the creator's row") {
        } expect: {
            let gitDir = try await s.disk.git(["rev-parse", "--path-format=absolute", "--git-dir"], in: cart.path)
            let gitFolder = URL(filePath: gitDir, directoryHint: .isDirectory)
            let marker = WorktreeMarkers.read(gitdir: gitFolder, log: .silent)
            try ScenarioCheckFailure.requireEqual(marker?.sessionID, asked, "the session that asked in cart's marker")
            try ScenarioCheckFailure.requireEqual(
                marker?.standIn,
                AgentSeat(pane: creator.agentID, session: cleared),
                "its stand-in in cart's marker"
            )
            try s.check(
                s.app.store.agentRuns.waitsForReports(creator),
                "the creator's hook still waiting",
                got: "it ended"
            )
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
            await slowReportWakes(s: s)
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
            try s.check(!s.app.store.agentRuns.waitsForReports(creator), "the hook answered", got: "still waiting")
            // cart no longer holds it, but the report is about to wake it: no done and no Finished, the ring its answer's.
            _ = try s.ui.label("waiting · 1 workspace", in: window)
            try ScenarioCheckFailure.requireEqual(
                creator.displayStatus,
                AgentStatus.waiting(agents: 0, workspaces: 1),
                "the creator's status before the wake"
            )
            try ScenarioCheckFailure.requireEqual(
                project.unseenEvent(of: creatorTab),
                AgentStatus.done,
                "the event of the creator's tab before the wake"
            )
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
            // /clear ended the conversation of the answer: its ring goes with the work.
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
        try await s.prepare("The user still looks at the window; cart's claude fails on a server error (StopFailure)") {
            AgentStatusScenario.look(at: project, s: s)
            send(.stopFailure, from: cartAgent, error: "server_error", s: s)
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
                screen.contains("Workspace cart ended in error:") && screen.contains("Error: server_error"),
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
        try await heldAgain(creator, child: cartAgent, of: project, window: window, s: s)
        try await limitedChild(cartAgent, creator: creator, of: project, window: window, s: s)
        try await handedBackChild(cartAgent, of: cart, creator: creator, window: window, s: s)
    }

    /// Has cart's background agent hand back its result and end its turn with its shell still running: cart's claude
    /// that stops with both listed is done, not waiting for them, and the creator's `merge_workspace` merges cart.
    @MainActor
    private static func handedBackChild(
        _ child: PaneModel,
        of cart: WorkspaceModel,
        creator: PaneModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let parent = try s.found(cart.parentPath, "the workspace cart merges into")
        let watch = ["b3": "npm run watch"]
        try await s.prepare(
            "cart's claude commits cart.txt, then starts background agent a3, which runs a shell in the background, "
                + "hands back its result and ends its turn; cart's claude stops with a3 and its shell listed "
                + "(UserPromptSubmit, SubagentStart, PostToolUse Bash, PostToolUse SubagentHandback, SubagentStop, Stop)"
        ) {
            try await s.disk.commit("Add the cart", writing: ["cart.txt": "cart\n"], in: cart.path)
            send(.userPromptSubmit, from: child, s: s)
            send(.subagentStart, from: child, subagent: "a3", s: s)
            send(.postToolUse, from: child, subagent: "a3", tool: "Bash", startedTask: "b3", s: s)
            send(.postToolUse, from: child, subagent: "a3", tool: "SubagentHandback", s: s)
            send(.subagentStop, from: child, subagent: "a3", running: ["a3"], shells: watch, s: s)
            send(.stop, from: child, running: ["a3"], message: "The cart is ready.", shells: watch, s: s)
        }
        try await s.step("Look at cart's claude: done, not waiting for a3 or its shell") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(child.displayStatus, AgentStatus.done, "cart's status")
            let waiting = s.ui.labels("waiting · 1 agent", in: window)
            try s.check(waiting.isEmpty, "no waiting · 1 agent", got: "\(waiting.count) labels")
        }
        await s.shot("handed-back", of: window)
        try await s.step("claude calls merge_workspace for cart", within: .seconds(30)) {
            s.user.type(#"mcp \#(DrakkarMCPTools.mergeWorkspace) {"workspace":"cart"}"# + "\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: creator).replacingOccurrences(of: "\n", with: "")
            try s.check(!screen.contains("cart's agent"), "no refusal for cart's agent", got: s.tail(screen))
            try s.check(cart.isMerged, "cart marked merged", got: "not merged: \(s.tail(screen))")
            try ScenarioCheckFailure.requireEqual(try s.disk.read("cart.txt", in: parent), "cart\n", "cart.txt")
        }
    }

    /// Has cart's claude run into the usage limit while the creator waits for it: both say `limit · HH:mm`, the
    /// creator with a grey ring and no notice; its `Stop` hook gets the report only after the user's prompt.
    @MainActor
    private static func limitedChild(
        _ child: PaneModel,
        creator: PaneModel,
        of project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let tab = try s.found(project.tab(of: creator), "the creator's tab")
        let reset = Date().addingTimeInterval(2 * 3600)
        let time = UsageText.resetTime(reset, now: Date())
        try await s.prepare(
            "cart's status line shows its five-hour limit used up; cart's claude runs into the limit (status line, "
                + "StopFailure rate_limit)"
        ) {
            let usage = AgentUsage(fiveHour: AgentUsage.Limit(percent: 100, resetsAt: reset))
            s.app.store.playUsage(usage, ofAgent: child.agentID)
            send(.stopFailure, from: child, error: "rate_limit", message: "Half the cart is done.", s: s)
        }
        try await s.step("Look at the creator's tab") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(child.statusWord, "limit · \(time)", "cart's word")
            try ScenarioCheckFailure.requireEqual(
                creator.displayStatus,
                AgentStatus.limit(resetsAt: reset),
                "the creator's status"
            )
            try ScenarioCheckFailure.requireEqual(creator.statusWord, "limit · \(time)", "the creator's word")
            try ScenarioCheckFailure.requireEqual(
                project.unseenEvent(of: tab),
                AgentStatus.limit(resetsAt: nil),
                "the event of the creator's tab"
            )
            try requireDot(of: tab, (.limit, .limit), in: project, window: window, s: s)
            let own = s.app.store.notices.filter { $0.tabID == tab.id }
            try s.check(own.isEmpty, "no notice of the creator", got: "\(own.map(\.body))")
        }
        await s.shot("limit-after-workspace", of: window)

        try await s.step("Click the creator's tab in the tab strip") {
            try s.user.press(try AgentStatusScenario.stripTab(tab, of: project, in: window, s: s))
        } expect: {
            try s.check(project.activeTab === tab, "the creator's tab in front", got: "another tab")
            try s.requireTyping(into: creator, in: window)
        }
        try await s.step("claude's Stop hook waits: the report of the limit does not wake it") {
            s.user.type("stop\n", in: window)
        } expect: {
            try s.check(
                s.app.store.agentRuns.waitsForReports(creator),
                "the creator's hook waiting",
                got: "not waiting"
            )
            let screen = try s.ui.screen(of: creator)
            try s.check(!screen.contains("hit the usage limit"), "no report of the limit yet", got: screen)
        }
        try await s.prepare("The user continues claude, which ends that turn (UserPromptSubmit, Stop)") {
            send(.userPromptSubmit, from: creator, s: s)
            send(.stop, from: creator, s: s)
        }
        try await s.step("claude's next Stop hook gets cart's report at once") {
            s.user.type("stop\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: creator)
            try s.check(
                screen.contains("Workspace cart hit the usage limit; it resets at \(time):")
                    && screen.contains("Half the cart is done."),
                "the creator woken with cart's report of the limit",
                got: screen
            )
        }
        await s.shot("limit-report", of: window)
    }

    /// Has cart hold the creator again after it let it go: a moment of done while cart's background agents
    /// hand back their results leaves no ring on the waiting creator, an answer the user has not seen keeps
    /// its ring; the creator's dot says waiting either way.
    @MainActor
    private static func heldAgain(
        _ creator: PaneModel,
        child: PaneModel,
        of project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let tab = try s.found(project.tab(of: creator), "the creator's tab")
        let childTab = try s.found(project.tab(of: child), "cart's tab")
        try await s.prepare(
            "Claude Code wakes claude with cart's final report; it ends that turn as the user looks at its tab "
                + "(UserPromptSubmit, Stop)"
        ) {
            AgentStatusScenario.look(at: project, s: s)
            send(.userPromptSubmit, from: creator, prompt: wakePrompt, s: s)
            send(.stop, from: creator, s: s)
        }
        try await s.step("Click cart's tab in the tab strip") {
            try s.user.press(try AgentStatusScenario.stripTab(childTab, of: project, in: window, s: s))
        } expect: {
            try s.check(project.activeTab === childTab, "cart's tab in front", got: "another tab")
            try ScenarioCheckFailure.requireEqual(creator.displayStatus, AgentStatus.done, "the creator's status")
        }
        try await s.prepare(
            "The user gives cart's claude a task; it starts two background agents and stops; a1 finishes, Claude "
                + "Code wakes it and it stops with a2 missing from its list for a moment (UserPromptSubmit, "
                + "SubagentStart ×2, Stop, SubagentStop, UserPromptSubmit, Stop)"
        ) {
            send(.userPromptSubmit, from: child, s: s)
            send(.subagentStart, from: child, subagent: "a1", s: s)
            send(.subagentStart, from: child, subagent: "a2", s: s)
            send(.stop, from: child, running: ["a1", "a2"], s: s)
            send(.subagentStop, from: child, subagent: "a1", running: ["a1", "a2"], s: s)
            send(.userPromptSubmit, from: child, prompt: "<task-notification>\n<task-id>a1</task-id>", s: s)
            send(.stop, from: child, running: [], message: "a1 is done.", s: s)
        }
        try await s.step("Look at the creator's tab") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(creator.displayStatus, AgentStatus.done, "the creator's status")
            try ScenarioCheckFailure.requireEqual(project.unseenEvent(of: tab), AgentStatus.done, "the creator's event")
        }
        try await s.prepare("a2 hands back its result: Claude Code wakes cart's claude (UserPromptSubmit)") {
            send(.userPromptSubmit, from: child, prompt: "<task-notification>\n<task-id>a2</task-id>", s: s)
        }
        let waiting = AgentStatus.waiting(agents: 0, workspaces: 1)
        try await s.step("Look at the creator's tab: it waits again, with no ring") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(creator.displayStatus, waiting, "the creator's status")
            let unseen = project.unseenEvent(of: tab)
            try s.check(unseen == nil, "no ring on the creator's tab", got: "\(String(describing: unseen))")
            try requireDot(of: tab, (waiting.dotStyle, nil), in: project, window: window, s: s)
        }
        await s.shot("held-again-no-ring", of: window)

        try await s.prepare(
            "The user asks the waiting claude a question and it answers out of sight; cart's claude finishes "
                + "(UserPromptSubmit, Stop, Stop)"
        ) {
            send(.userPromptSubmit, from: creator, s: s)
            send(.stop, from: creator, s: s)
            send(.stop, from: child, running: [], message: "Cart and a2's part done.", s: s)
        }
        try await s.step("Look at the creator's tab") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(creator.displayStatus, AgentStatus.done, "the creator's status")
            try ScenarioCheckFailure.requireEqual(project.unseenEvent(of: tab), AgentStatus.done, "the creator's event")
        }
        try await s.prepare("The user gives cart's claude another task (UserPromptSubmit)") {
            send(.userPromptSubmit, from: child, s: s)
        }
        try await s.step("Look at the creator's tab: it waits again, ringed for the answer the user has not seen") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(creator.displayStatus, waiting, "the creator's status")
            let dot = try requireDot(of: tab, (waiting.dotStyle, .done), in: project, window: window, s: s)
            let look = DotLook(waiting.dotStyle, unseen: .done)
            try ScenarioCheckFailure.requireEqual(look.middleColor, Theme.Color.statusWorkingMuted, "a muted middle")
            try ScenarioCheckFailure.requireEqual(look.ring, Theme.Color.statusDone, "a green ring")
            try ScenarioCheckFailure.requireEqual(dot.look, look, "the look of the creator's tab")
            try ScenarioCheckFailure.requireEqual(
                dot.toolTip,
                "waiting · 1 workspace · not seen: done",
                "the tooltip of the creator's dot"
            )
            _ = try s.ui.label("waiting · 1 workspace", in: window)
        }
        await s.shot("held-again-ringed", of: window)
    }

    /// Fails unless the dot of `tab` in the strip is `look.style`, ringed with `look.ring` or with none for
    /// `nil`, and a dot that looks the same stands in the sidebar too.
    ///
    /// - Returns: The dot of `tab` in the strip.
    @MainActor
    @discardableResult
    private static func requireDot(
        of tab: TabModel,
        _ look: (style: DotStyle, ring: DotStyle?),
        in project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) throws -> StatusDotView {
        let button = try AgentStatusScenario.stripTab(tab, of: project, in: window, s: s)
        let dot = try s.found(
            UIProbe.subtree(button).compactMap { $0 as? StatusDotView }.first,
            "a status dot on the creator's tab"
        )
        try ScenarioCheckFailure.requireEqual(dot.style, look.style, "the dot of the creator's tab")
        try ScenarioCheckFailure.requireEqual(dot.unseenRing, look.ring, "the ring of the creator's tab")
        let alike = s.ui.views(in: window).compactMap { $0 as? StatusDotView }.filter {
            $0 !== dot && $0.style == look.style && $0.unseenRing == look.ring && !$0.isHiddenOrHasHiddenAncestor
        }
        try s.check(!alike.isEmpty, "the creator's dot in the sidebar too", got: "none")
        return dot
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
            try s.check(
                s.app.store.agentRuns.waitsForReports(creator),
                "the creator's hook waiting",
                got: "not waiting"
            )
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
            try s.check(
                s.app.store.agentRuns.waitsForReports(creator),
                "the creator's hook waiting",
                got: "not waiting"
            )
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
            try s.check(!s.app.store.agentRuns.waitsForReports(creator), "the hook answered", got: "still waiting")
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
                [AgentStateNotice.Kind.finished],
                "the notices of the creator"
            )
            _ = try s.notice("Claude finished", saying: title, in: window)
        }
        await s.shot("answer-while-waiting", of: window)
        try await closeAnswerNotice(of: tab, in: project, window: window, s: s)
        try await s.prepare(
            "Another agent's message wakes the waiting claude (UserPromptSubmit of a task notification)"
        ) {
            send(.userPromptSubmit, from: creator, prompt: wakePrompt, s: s)
        }
        try await s.step("Look at the creator's tab: it works, ringed for the answer the user has not seen") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(creator.displayStatus, AgentStatus.working, "the creator's status")
            try requireDot(of: tab, (.working, .done), in: project, window: window, s: s)
        }
        try await s.prepare("claude ends that turn while cart's claude works (Stop)") {
            send(.stop, from: creator, s: s)
        }
        try await s.step("Look at the creator's tab: it waits again, still ringed, with no notice of that turn") {
            await s.app.launched.thisMac.engine.waitForQueued()
        } expect: {
            let waiting = AgentStatus.waiting(agents: 0, workspaces: 1)
            try ScenarioCheckFailure.requireEqual(creator.displayStatus, waiting, "the creator's status")
            try requireDot(of: tab, (waiting.dotStyle, .done), in: project, window: window, s: s)
            let own = s.app.store.notices.filter { $0.tabID == tab.id }
            try s.check(own.isEmpty, "no notice of the creator", got: "\(own.map(\.body))")
        }
    }

    @MainActor
    private static func closeAnswerNotice(
        of tab: TabModel,
        in project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let title = project.noticeTitle(of: tab)
        try await s.step("Click × on the notice") {
            try s.user.press(try s.noticeCloseButton(of: try s.notice("Claude finished", saying: title, in: window)))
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
            _ = try s.ui.label("Claude is waiting for 1 workspace", in: window, inside: dialog)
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

    /// Gives the agents sent reports two minutes to wake with them in this Mac's host: longer than the steps that follow.
    static func slowReportWakes(s: ScenarioContext) async {
        await s.app.launched.thisMac.engine.setReportWakeGrace(.seconds(120))
    }

    /// Sends the hook event `name` from the claude of `pane`, or from its subagent `subagent`, as the hook server
    /// hands it over: on `session`, the pane's own unless given, with the `source`, `reason`, `error`, last
    /// message, prompt, running background agents and shells (commands by id), the tool and the task its call started
    /// Claude Code gives.
    @MainActor
    static func send(
        _ name: ClaudeHookEvent.Name,
        from pane: PaneModel,
        subagent: String? = nil,
        running: Set<String>? = nil,
        session: String? = nil,
        source: String? = nil,
        reason: String? = nil,
        error: String? = nil,
        message: String? = nil,
        prompt: String? = nil,
        shells: [String: String]? = nil,
        tool: String? = nil,
        startedTask: String? = nil,
        s: ScenarioContext
    ) {
        s.app.store.handle(
            ClaudeHookEvent(
                name: name,
                sessionID: session ?? pane.sessionID ?? "session",
                agentID: pane.agentID,
                subagentID: subagent,
                toolName: tool,
                error: error,
                source: source,
                reason: reason,
                prompt: prompt,
                lastAssistantMessage: message,
                startedTaskID: startedTask,
                backgroundAgents: running ?? shells.map { _ in [] },
                backgroundTasks: shells?.mapValues { _ in .shell } ?? running.map { _ in [:] },
                backgroundCommands: shells
            )
        )
    }
}
#endif
