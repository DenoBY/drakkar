import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// What a claude out of sight shows in its tab row, the status bar, the dots and the notices.
///
/// An agent that ends its turn while its background subagents run waits for them: `waiting · N agents`
/// with a blue ring, no notice; a subagent's question needs the user at once and its notice tells the
/// question; one "Finished" when the last is done. That finish rings the status dot of its row and of the project tab until the tab is
/// opened; a failure does the same, and Go to tab takes its ring off. An agent in sight that asks to run
/// a command shows it after `needs you` in its pane's header.
///
/// The stand-in claude sends no hooks: its agents' events are sent as the hook server hands them over.
enum AgentStatusScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Window/AgentNoticeStack.swift",
            "Sources/DrakkarCore/Hooks/AgentAsk.swift",
        ).adding(Scenarios.tabs, Scenarios.agentNotices),
        summary:
            "A claude tab out of sight stops with two background agents: waiting · 2 agents, a blue ring, ○ 1 waiting, "
            + "no notice; one agent asks three questions — needs you at once, the notice says Asks you · the first +2; "
            + "the last one done — one Finished that rings its row and the project tab, × keeps the ring, opening the "
            + "tab takes it off; a failure gives Failed · rate limit, Go to tab takes its ring off; the claude in "
            + "sight asks to run cd <repo> && swift test — its header says needs you · swift test"
    ) { s in
        let repo = try await s.prepare("Make the repository backend on main") {
            try await s.disk.makeGitRepository("backend")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        var claudes: [PaneModel] = []
        for count in 1...2 {
            try await s.step("Choose File › New Claude Tab (tab \(count))", within: .seconds(30)) {
                try s.user.choose("File", "New Claude Tab", in: window)
            } expect: {
                let pane = try s.runningClaude(in: project)
                try s.check(!claudes.contains { $0 === pane }, "a new claude pane", got: "the one before")
                if claudes.count < count { claudes.append(pane) }
            }
        }
        let agent = claudes[0]
        let first = try s.found(project.tab(of: agent), "the first claude tab")
        let second = try s.found(project.tab(of: claudes[1]), "the second claude tab")

        try await s.prepare("The user looks at the window: a scenario's app never becomes active by itself") {
            s.app.store.isActive = true
            s.app.store.keyWindowID = s.app.store.window(of: project)?.id
        }
        try await s.prepare("The claude of tab 2 is up and idle (SessionStart)") {
            send(.sessionStart, from: claudes[1], s: s)
        }
        try await s.prepare("The claude of tab 1 starts two background agents and stops (SubagentStart ×2, Stop)") {
            send(.userPromptSubmit, from: agent, s: s)
            send(.subagentStart, subagent: "a1", from: agent, s: s)
            send(.subagentStart, subagent: "a2", from: agent, s: s)
            send(.stop, running: ["a1", "a2"], from: agent, s: s)
        }
        try await s.step("Look at the tab row, the status bar and the dots") {
        } expect: {
            _ = try s.ui.label("waiting · 2 agents", in: window)
            _ = try s.ui.label("○ 1 waiting", in: window)
            let rings = s.ui.views(in: window).compactMap { $0 as? StatusDotView }.filter { $0.style == .workingRing }
            // The tab in the strip, its row, the YOUR BRANCH row, the project tab and Workspaces.
            try ScenarioCheckFailure.requireEqual(rings.count, 5, "blue rings")
            try s.check(s.app.store.notices.isEmpty, "no notice", got: "\(s.app.store.notices.map(\.body))")
            let unseen = project.unseenEvent(of: first)
            try s.check(unseen == nil, "no unseen event", got: "\(String(describing: unseen))")
        }
        await s.shot("waiting-two", of: window)

        try await s.prepare("Background agent a2 asks three questions (PreToolUse AskUserQuestion)") {
            let questions = ["Which port should the dev server use?", "Keep the old config?", "Run the migrations?"]
            send(
                .preToolUse,
                subagent: "a2",
                tool: "AskUserQuestion",
                input: HookEvent.ToolInput(questions: questions),
                from: agent,
                s: s
            )
        }
        try await s.step("Look at the notice") {
        } expect: {
            let notice = try s.ui.label("backend · main · tab 1", in: window)
            _ = try s.ui.label(
                "Asks you · Which port should the dev server use? +2",
                in: window,
                inside: notice.superview
            )
            try ScenarioCheckFailure.requireEqual(agent.status, AgentStatus.needsYou, "the agent's status")
        }
        await s.shot("question-notice", of: window)

        try await s.prepare("The user answers; a2 goes on, a1 finishes (PostToolUse, SubagentStop)") {
            send(.postToolUse, subagent: "a2", tool: "AskUserQuestion", from: agent, s: s)
            send(.subagentStop, subagent: "a1", running: ["a1", "a2"], from: agent, s: s)
        }
        try await s.step("Look at the tab row") {
        } expect: {
            _ = try s.ui.label("waiting · 1 agent", in: window)
            try ScenarioCheckFailure.requireEqual(agent.status, AgentStatus.waitingForAgents(1), "the agent's status")
        }

        try await s.prepare(
            "a2 finishes; claude takes up the results and stops (SubagentStop, UserPromptSubmit, Stop)"
        ) {
            send(.subagentStop, subagent: "a2", running: ["a2"], from: agent, s: s)
            send(.userPromptSubmit, prompt: wakeUp("a2"), from: agent, s: s)
            send(.stop, running: [], from: agent, s: s)
        }
        try await s.step("Look at the notice, the tab row and the project tab") {
        } expect: {
            let notice = try s.ui.label("backend · main · tab 1", in: window)
            _ = try s.ui.label("Finished", in: window, inside: notice.superview)
            try ScenarioCheckFailure.requireEqual(s.ui.labels("Finished", in: window).count, 1, "Finished notices")
            try ScenarioCheckFailure.requireEqual(
                project.unseenEvent(of: first),
                AgentStatus.done,
                "the event of tab 1"
            )
            try ScenarioCheckFailure.requireEqual(project.unseenEvent, AgentStatus.done, "the event of the project tab")
            try s.check(
                s.ui.labels("○ 1 waiting", in: window).isEmpty,
                "no waiting count in the status bar",
                got: "still there"
            )
            try requireRings(2, in: window, s: s)
        }
        await s.shot("finished-unseen", of: window)

        try await s.step("Click × on the notice") {
            let notice = try s.ui.label("backend · main · tab 1", in: window)
            try s.user.press(try s.noticeCloseButton(of: notice))
        } expect: {
            try s.check(
                s.ui.labels("backend · main · tab 1", in: window).isEmpty,
                "the notice gone",
                got: "still on screen"
            )
            try ScenarioCheckFailure.requireEqual(
                project.unseenEvent(of: first),
                AgentStatus.done,
                "the event of tab 1"
            )
            try requireRings(2, in: window, s: s)
        }

        try await s.step("Press ⇧⌘[ (Previous Tab)") {
            try s.user.press("{", .command, in: window)
        } expect: {
            try s.check(
                project.activeTab === first,
                "tab 1 in front",
                got: project.activeTab.map { project.title(of: $0) } ?? "none"
            )
            try s.check(
                project.unseenEvent == nil,
                "no unseen event left",
                got: "\(String(describing: project.unseenEvent))"
            )
            try requireRings(0, in: window, s: s)
        }

        try await s.prepare("The claude of tab 2 works, then fails on a rate limit (StopFailure)") {
            send(.userPromptSubmit, from: claudes[1], s: s)
            send(.stopFailure, error: "rate_limit", from: claudes[1], s: s)
        }
        try await s.step("Look at the red notice") {
        } expect: {
            let notice = try s.ui.label("backend · main · tab 2", in: window)
            _ = try s.ui.label("Failed · rate limit", in: window, inside: notice.superview)
            try ScenarioCheckFailure.requireEqual(
                project.unseenEvent(of: second),
                AgentStatus.error,
                "the event of tab 2"
            )
            try ScenarioCheckFailure.requireEqual(
                project.unseenEvent,
                AgentStatus.error,
                "the event of the project tab"
            )
            try requireRings(2, in: window, s: s)
        }
        await s.shot("failed-unseen", of: window)

        try await s.step("Click Go to tab") {
            try s.user.press(try s.ui.button("Go to tab", in: window))
        } expect: {
            try s.check(
                project.activeTab === second,
                "tab 2 in front",
                got: project.activeTab.map { project.title(of: $0) } ?? "none"
            )
            try s.check(
                project.unseenEvent == nil,
                "no unseen event left",
                got: "\(String(describing: project.unseenEvent))"
            )
            try requireRings(0, in: window, s: s)
        }
        await s.shot("seen", of: window)

        try await s.prepare("The claude of tab 2 asks to run cd <repo> && swift test (PermissionRequest Bash)") {
            let folder = repo.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
            send(.userPromptSubmit, from: claudes[1], s: s)
            send(
                .permissionRequest,
                tool: "Bash",
                input: HookEvent.ToolInput(command: "cd \(folder) && swift test"),
                from: claudes[1],
                s: s
            )
        }
        try await s.step("Look at the pane's header") {
        } expect: {
            _ = try s.ui.label("needs you", in: window)
            _ = try s.ui.label("· swift test", in: window)
            let bodies = s.app.store.notices.map(\.body)
            try s.check(bodies.isEmpty, "no notice for the tab in sight", got: "\(bodies)")
        }
        await s.shot("asks-header", of: window)
    }

    /// Fails unless `count` status dots on screen in `window` wear the unseen ring.
    @MainActor
    static func requireRings(_ count: Int, in window: NSWindow, s: ScenarioContext) throws {
        let ringed = s.ui.views(in: window).compactMap { $0 as? StatusDotView }
            .filter { $0.showsUnseenRing && !$0.isHiddenOrHasHiddenAncestor }
        try ScenarioCheckFailure.requireEqual(ringed.count, count, "ringed status dots")
    }

    /// Sends the hook event `name` from the claude of `pane`, or from its subagent `subagent`, as the hook
    /// server hands it over: as Claude Code 2.1.303 sends it, a prompt has no `source`, and `Stop` and
    /// `SubagentStop` list the background subagents in flight (`running`).
    @MainActor
    private static func send(
        _ name: HookEvent.Name,
        subagent: String? = nil,
        tool: String? = nil,
        input: HookEvent.ToolInput? = nil,
        error: String? = nil,
        running: Set<String>? = nil,
        prompt: String? = nil,
        from pane: PaneModel,
        s: ScenarioContext
    ) {
        s.app.store.handle(
            HookEvent(
                name: name,
                sessionID: pane.sessionID ?? "session",
                agentID: pane.agentID,
                subagentID: subagent,
                toolName: tool,
                toolInput: input,
                error: error,
                prompt: prompt,
                backgroundAgents: running
            )
        )
    }

    /// The prompt Claude Code wakes the agent with when its background agent `id` finished.
    private static func wakeUp(_ id: String) -> String {
        "<task-notification>\n<task-id>\(id)</task-id>\n<status>completed</status>\n</task-notification>"
    }
}
