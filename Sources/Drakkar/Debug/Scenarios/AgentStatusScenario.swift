#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// What a claude out of sight shows in its tab row, the dots and the notices.
///
/// An agent that answers the user while its background subagents run waits for them: `N agents ● waiting`
/// with a blue ring, one "Finished" for the answer and an unseen ring; the turns its subagents' reports wake it for
/// leave both and end with no notice until the last. A subagent's question needs the user at once and its notice tells the
/// question; a subagent waiting for its own background shell still counts as an agent, though only the shell
/// is listed; a background shell keeps it waiting the same way (`1 shell ● waiting`); another "Finished" when
/// the last is done. That finish rings the status dot of its tab in the
/// strip and of its row, not of the Workspaces item or the shown project's tab, until a click opens the tab; a failure does the same, and Go
/// to tab takes its ring off. An agent in sight that asks to run a command shows only `needs you` in its
/// pane's header, not the command. A failure out of sight whose agent works again loses its rings by itself. A
/// claude out of sight that runs into the usage limit shows a grey dot and `limit · 20:20`, with one notice that
/// tells when the limit resets and a grey ring, which its next work takes off.
/// A background shell that listens on a TCP port of its own, outside the temporary ports tests get, is a
/// server, which nobody waits for, once it has listened for a while: the turn that ends with only a server
/// running is done then, with one "Finished". A monitor with a time limit that a subagent armed before it
/// finished wakes nobody once it is stopped: the agent, whose answer is told, waits for it until its deadline, then
/// is done with no second "Finished". A claude that ends with `/exit` out of sight takes the idle ring, not the red dot: no unseen ring and
/// no failure in the status bar; its pane says exited over the strip with Restart, without a code.
///
/// The stand-in claude sends no hooks: its agents' events are sent as the hook server hands them over.
enum AgentStatusScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Components/AgentMark.swift",
            "Sources/DrakkarModel/Agents/",
            "Sources/DrakkarModel/Hooks/",
            "Sources/DrakkarModel/Project/AbsolutePath.swift",
            "Sources/DrakkarState/Agents/AgentRuns+TurnFacts.swift",
            "Sources/DrakkarState/Tabs/PaneModel+Turn.swift",
            "Sources/DrakkarHost/Agents/AgentTurns.swift",
            "Sources/DrakkarHost/Agents/EngineTurns.swift",
            "Sources/DrakkarHost/Agents/EngineTurns+Hooks.swift",
            "Sources/DrakkarHost/Agents/HostEngine+TurnEntries.swift",
            "Sources/DrakkarState/Tabs/PaneModel.swift",
            "Sources/DrakkarModel/Claude/Hooks/BackgroundTaskOwners.swift",
            "Sources/DrakkarModel/Claude/Hooks/ClaudeHookTranslator.swift",
            // The deadlines of an agent's background tasks.
            "Sources/DrakkarModel/Process/DurationSeconds.swift",
            "Sources/DrakkarModel/Process/ServerProbe.swift",
            "Sources/Drakkar/Debug/Scenarios/QuitBusyScenario.swift",
            "Sources/DrakkarState/Agents/AgentRuns+UsageLimit.swift",
        ).adding(Scenarios.tabs, Scenarios.agentNotices),
        summary:
            "The user asks the claude of a tab, goes to another one, and it answers with three background agents running: "
            + "3 agents ● waiting, a blue ring, one Finished, an unseen ring; one hands back its report — claude works, still "
            + "ringed, and stops with no second Finished, 2 agents ● waiting; one agent asks three questions — needs you at once, the notice says Claude asks you · the first +2; "
            + "it ends its turn waiting for its own tests in a background shell, and the agent stops with only that shell "
            + "listed — 1 agent ● waiting, no Finished; "
            + "the last one done, the agent stops with a background shell — 1 shell ● waiting, a blue ring, "
            + "no Finished; the shell done — one Finished that rings its tab in the strip and its row, not the Workspaces item, × keeps "
            + "the rings, a click on the tab takes them off; tab 1 stops with a session cron due — 1 cron ● waiting, no "
            + "Finished; the cron fires and the agent stops with none listed — done; a failure gives Claude failed · server error, Go to tab takes its "
            + "rings off; the claude in sight asks to run cd <repo> && swift test — its header says needs you, "
            + "without the command; tab 1 fails on a server error out of sight and works again — its rings go by themselves; "
            + "a background copy its claude forked starts, asks, stops and ends with tab 1's id — tab 1 works on in its own "
            + "session, no ring, no notice; "
            + "tab 1 runs into the usage limit out of sight — a grey dot, limit · HH:mm, Claude hit the usage limit · "
            + "resets at HH:mm, grey rings, which its next work takes off; a limit that starts over in 3 s turns "
            + "its dot idle on time, with no notice of that; ⇧⌘[ "
            + "goes back to tab 1; tab 2 stops with only a dev server running in the background, a real process "
            + "that listens on a port — done, one Finished, nothing waits; ⇧⌘] goes to tab 2, and tab 1 answers waiting "
            + "for the 3 s monitor its finished background agent a3 armed — 1 agent ● waiting, one Finished; past its "
            + "deadline — done, no second Finished; tab 1's background agent a4 asks to run a command — a yellow dot in a "
            + "yellow ring, needs you · not seen: needs you — and the session ends with the question open: the ring "
            + "goes though nobody answered or looked; ⇧⌘[ back to tab 1, and the claude of tab 2 ends with /exit out "
            + "of sight — "
            + "the idle ring on its tab with no unseen ring, exited, no failure in the status bar; ⇧⌘] shows its pane: "
            + "exited by an idle dot, Claude exited over Restart, no code"
    ) { s in
        let tabs = try await QuitBusyScenario.twoClaudeTabs(in: "backend", s: s)
        let (repo, window, project, claudes) = (tabs.repo, tabs.window, tabs.project, tabs.claudes)
        let agent = claudes[0]
        let first = try s.found(project.tab(of: agent), "the first claude tab")
        let second = try s.found(project.tab(of: claudes[1]), "the second claude tab")

        try await s.prepare("The user looks at the window: a scenario's app never becomes active by itself") {
            look(at: project, s: s)
        }
        try await s.prepare("The claude of tab 2 is up and idle (SessionStart)") {
            send(.sessionStart, from: claudes[1], s: s)
        }
        try await s.prepare(
            "The user asked the claude of tab 1 and went to tab 2; it starts three background agents and answers "
                + "(UserPromptSubmit, SubagentStart ×3, Stop)"
        ) {
            send(.userPromptSubmit, from: agent, s: s)
            for id in ["a0", "a1", "a2"] { send(.subagentStart, subagent: id, from: agent, s: s) }
            send(.stop, running: ["a0", "a1", "a2"], from: agent, s: s)
        }
        var sawAnswer = false
        try await s.step("Look at the notice, the tab row and the dots") {
        } expect: {
            if !sawAnswer {
                _ = try s.notice("Claude finished", saying: "backend · main · tab 1", in: window)
                sawAnswer = true
            }
            try ScenarioCheckFailure.requireEqual(agent.status, AgentStatus.waiting(agents: 3), "the agent's status")
            try tabRow(says: "3 agents", in: window, s: s)
            let rings = s.ui.views(in: window).compactMap { $0 as? StatusDotView }.filter { $0.style == .workingRing }
            // The tab in the strip, its row, the YOUR BRANCH row and the project tab; the rail's Workspaces has
            // no dot while the list of workspaces is on screen.
            try ScenarioCheckFailure.requireEqual(rings.count, 4, "blue rings")
            try ScenarioCheckFailure.requireEqual(
                project.unseenEvent(of: first),
                AgentStatus.done,
                "the event of tab 1"
            )
            let dot = try stripTab(first, of: project, in: window, s: s)
            try requireDot(on: dot, .workingRing, ringed: true, s: s)
        }
        await s.shot("waiting-three", of: window)

        try await s.prepare("a0 finishes; Claude Code wakes claude with its report (SubagentStop, UserPromptSubmit)") {
            send(.subagentStop, subagent: "a0", running: ["a0", "a1", "a2"], from: agent, s: s)
            send(.userPromptSubmit, prompt: wakeUp("a0"), from: agent, s: s)
        }
        try await s.step("Look at the dot of tab 1: claude works, ringed for the answer the user has not seen") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(agent.status, AgentStatus.working, "the agent's status")
            try ScenarioCheckFailure.requireEqual(
                project.unseenEvent(of: first),
                AgentStatus.done,
                "the event of tab 1"
            )
            try requireDot(on: stripTab(first, of: project, in: window, s: s), .working, ringed: true, s: s)
        }
        await s.shot("woken-unseen", of: window)
        try await s.prepare("claude takes up the report and stops with a1 and a2 running (Stop)") {
            send(.stop, running: ["a1", "a2"], from: agent, s: s)
        }
        try await s.step("Look at the tab row, the dot and the notices") {
            await hostTookEvents(s)
        } expect: {
            try tabRow(says: "2 agents", in: window, s: s)
            try requireDot(on: stripTab(first, of: project, in: window, s: s), .workingRing, ringed: true, s: s)
            let told = shownAndPastNotices(.finished, s)
            try ScenarioCheckFailure.requireEqual(told.count, 1, "Finished notices: \(told)")
        }

        try await s.prepare("Background agent a2 asks three questions (PreToolUse AskUserQuestion)") {
            let questions = ["Which port should the dev server use?", "Keep the old config?", "Run the migrations?"]
            send(
                .preToolUse,
                subagent: "a2",
                tool: "AskUserQuestion",
                input: ClaudeHookEvent.ToolInput(questions: questions),
                from: agent,
                s: s
            )
        }
        try await s.step("Look at the notice") {
        } expect: {
            _ = try s.notice(
                "Claude asks you",
                saying: "backend · main · tab 1 · Which port should the dev server use? +2",
                in: window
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
            try tabRow(says: "1 agent", in: window, s: s)
            try ScenarioCheckFailure.requireEqual(agent.status, AgentStatus.waiting(agents: 1), "the agent's status")
        }

        try await s.prepare(
            "a2 runs its tests in a background shell and ends its turn; Claude Code wakes claude, which stops with only "
                + "that shell listed (PostToolUse Bash, SubagentStop, UserPromptSubmit, Stop)"
        ) {
            send(.postToolUse, subagent: "a2", tool: "Bash", startedTask: "b2", from: agent, s: s)
            send(.subagentStop, subagent: "a2", running: ["a2"], tasks: ["b2": .shell], from: agent, s: s)
            send(.userPromptSubmit, prompt: wakeUp("a2"), from: agent, s: s)
            send(.stop, running: [], tasks: ["b2": .shell], commands: ["b2": "swift test"], from: agent, s: s)
        }
        try await s.step("Look at the tab row while a2 waits for its tests") {
            await hostTookEvents(s)
        } expect: {
            try await requireNoServerCheck(ofAgent: agent.agentID, s: s)
            try tabRow(says: "1 agent", in: window, s: s)
            try ScenarioCheckFailure.requireEqual(agent.status, AgentStatus.waiting(agents: 1), "the agent's status")
            let finished = s.ui.labels("Claude finished", in: window)
            try s.check(finished.isEmpty, "no Finished while a2 waits", got: "\(finished.count) notices")
        }

        try await s.prepare(
            "a2's tests are done: it starts again and finishes; claude takes up the results, starts the checks in a "
                + "background shell and stops (SubagentStart, SubagentStop, UserPromptSubmit, Stop)"
        ) {
            send(.subagentStart, subagent: "a2", from: agent, s: s)
            send(.subagentStop, subagent: "a2", running: ["a2"], tasks: [:], from: agent, s: s)
            send(.userPromptSubmit, prompt: wakeUp("a2"), from: agent, s: s)
            send(.stop, running: [], tasks: ["b1": .shell], from: agent, s: s)
        }
        try await s.step("Look at the tab row and the dots while the shell runs") {
        } expect: {
            try tabRow(says: "1 shell", in: window, s: s)
            try ScenarioCheckFailure.requireEqual(
                agent.status,
                AgentStatus.waiting(agents: 0, tasks: BackgroundTaskCounts(shells: 1)),
                "the agent's status"
            )
            let rings = s.ui.views(in: window).compactMap { $0 as? StatusDotView }.filter { $0.style == .workingRing }
            try ScenarioCheckFailure.requireEqual(rings.count, 4, "blue rings")
            let finished = s.ui.labels("Claude finished", in: window)
            try s.check(finished.isEmpty, "no Finished while the shell runs", got: "\(finished.count) notices")
            let unseen = project.unseenEvent(of: first)
            try s.check(unseen == nil, "no unseen event", got: "\(String(describing: unseen))")
        }
        await s.shot("waiting-shell", of: window)

        try await s.prepare("The shell is done; claude takes up its output and stops (UserPromptSubmit, Stop)") {
            send(.userPromptSubmit, prompt: wakeUp("b1"), from: agent, s: s)
            send(.stop, running: [], tasks: [:], from: agent, s: s)
        }
        // The notice leaves in 8 s; the other checks may take longer.
        var sawFinished = false
        try await s.step("Look at the notice and the tab row") {
        } expect: {
            if !sawFinished {
                _ = try s.notice("Claude finished", saying: "backend · main · tab 1", in: window)
                try ScenarioCheckFailure.requireEqual(
                    s.ui.labels("Claude finished", in: window).count,
                    1,
                    "Finished notices"
                )
                sawFinished = true
            }
            try ScenarioCheckFailure.requireEqual(
                project.unseenEvent(of: first),
                AgentStatus.done,
                "the event of tab 1"
            )
            try ScenarioCheckFailure.requireEqual(project.unseenEvent, AgentStatus.done, "the event of the project tab")
            try requireRings(2, in: window, s: s)
            try requireDot(on: stripTab(first, of: project, in: window, s: s), .done, ringed: true, s: s)
        }
        await s.shot("finished-unseen", of: window)

        try await s.step("Click × on the notice") {
            let notice = try s.notice("Claude finished", saying: "backend · main · tab 1", in: window)
            try s.user.press(try s.noticeCloseButton(of: notice))
        } expect: {
            try s.check(
                (try? s.notice("Claude finished", saying: "backend · main · tab 1", in: window)) == nil,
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

        try await s.step("Click tab 1 in the tab strip") {
            try s.user.press(try stripTab(first, of: project, in: window, s: s))
        } expect: {
            try s.check(
                project.activeTab === first,
                "tab 1 in front",
                got: project.activeTab.map { project.tabState.title(of: $0) } ?? "none"
            )
            try s.check(
                project.unseenEvent == nil,
                "no unseen event left",
                got: "\(String(describing: project.unseenEvent))"
            )
            try requireRings(0, in: window, s: s)
            try requireDot(on: stripTab(first, of: project, in: window, s: s), .done, ringed: false, s: s)
        }
        await s.shot("finished-seen", of: window)

        try await s.prepare("claude schedules a prompt for itself and stops with it listed (UserPromptSubmit, Stop)") {
            send(.userPromptSubmit, prompt: "Say bye in a minute", from: agent, s: s)
            send(.stop, running: [], tasks: [:], crons: ["c1": "say bye"], from: agent, s: s)
        }
        try await s.step("Look at the tab row while the cron is due") {
        } expect: {
            try tabRow(says: "1 cron", in: window, s: s)
            try ScenarioCheckFailure.requireEqual(
                agent.status,
                AgentStatus.waiting(agents: 0, tasks: BackgroundTaskCounts(crons: 1)),
                "the agent's status"
            )
            let finished = s.ui.labels("Claude finished", in: window)
            try s.check(finished.isEmpty, "no Finished while the cron is due", got: "\(finished.count) notices")
        }
        await s.shot("waiting-cron", of: window)

        try await s.prepare("The cron fires: its prompt, then a Stop with no cron listed (UserPromptSubmit, Stop)") {
            send(.userPromptSubmit, prompt: "say bye", from: agent, s: s)
            send(.stop, running: [], tasks: [:], crons: [:], from: agent, s: s)
        }
        try await s.step("Look at tab 1's status") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(agent.status, AgentStatus.done, "the agent's status")
            try s.check(tabRowLabels("1 cron", in: window, s: s).isEmpty, "no cron in the tab row", got: "still there")
        }

        try await s.prepare("The claude of tab 2 works, then fails on a server error (StopFailure)") {
            send(.userPromptSubmit, from: claudes[1], s: s)
            send(.stopFailure, error: "server_error", from: claudes[1], s: s)
        }
        try await s.step("Look at the red notice") {
        } expect: {
            _ = try s.notice("Claude failed", saying: "backend · main · tab 2 · server error", in: window)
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
            try requireDot(on: stripTab(second, of: project, in: window, s: s), .error, ringed: true, s: s)
        }
        await s.shot("failed-unseen", of: window)

        try await s.step("Click Go to tab") {
            let notice = try s.notice("Claude failed", saying: "backend · main · tab 2 · server error", in: window)
            try s.user.press(try s.ui.button("Go to tab", in: window, inside: notice))
        } expect: {
            try s.check(
                project.activeTab === second,
                "tab 2 in front",
                got: project.activeTab.map { project.tabState.title(of: $0) } ?? "none"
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
            let folder = PathKey.normalized(repo)
            send(.userPromptSubmit, from: claudes[1], s: s)
            send(
                .permissionRequest,
                tool: "Bash",
                input: ClaudeHookEvent.ToolInput(command: "cd \(folder) && swift test"),
                from: claudes[1],
                s: s
            )
        }
        try await s.step("Look at the pane's header") {
        } expect: {
            _ = try s.ui.label("needs you", in: window)
            let asked = s.ui.labels("· swift test", in: window)
            try s.check(asked.isEmpty, "the header does not repeat what the agent asks", got: "\(asked.count) labels")
            let bodies = s.app.store.notices.map(\.body)
            try s.check(bodies.isEmpty, "no notice for the tab in sight", got: "\(bodies)")
        }
        await s.shot("asks-header", of: window)

        try await s.prepare("The claude of tab 1 works, then fails on a server error (StopFailure)") {
            send(.userPromptSubmit, from: agent, s: s)
            send(.stopFailure, error: "server_error", from: agent, s: s)
        }
        try await s.step("Look at tab 1's dot") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                project.unseenEvent(of: first),
                AgentStatus.error,
                "the event of tab 1"
            )
            try requireRings(2, in: window, s: s)
        }
        try await s.prepare("The claude of tab 1 works again (UserPromptSubmit)") {
            send(.userPromptSubmit, from: agent, s: s)
        }
        try await s.step("Look at tab 1's dot once its claude works again") {
        } expect: {
            let unseen = project.unseenEvent(of: first)
            try s.check(unseen == nil, "no unseen event of tab 1", got: "\(String(describing: unseen))")
            try requireRings(0, in: window, s: s)
            try requireDot(on: stripTab(first, of: project, in: window, s: s), .working, ringed: false, s: s)
        }
        await s.shot("works-again", of: window)
        let own = try s.found(agent.sessionID, "tab 1's session")
        let fork = UUID().uuidString.lowercased()
        let noticesBefore = s.app.store.notices.count
        try await s.prepare(
            "A background copy tab 1's claude forked reports with its id (SessionStart fork, PermissionRequest, Stop, SessionEnd)"
        ) {
            send(.sessionStart, source: "fork", session: fork, from: agent, s: s)
            send(.permissionRequest, tool: "Bash", session: fork, from: agent, s: s)
            send(.stop, session: fork, from: agent, s: s)
            send(.sessionEnd, session: fork, from: agent, s: s)
        }
        try await s.step("Look at tab 1: it works on in its own session") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(agent.sessionID, own, "tab 1's session")
            try ScenarioCheckFailure.requireEqual(agent.status, .working, "tab 1's status")
            try s.check(project.unseenEvent(of: first) == nil, "no unseen event of tab 1", got: "one")
            try s.check(
                s.app.store.notices.count <= noticesBefore,
                "no new notice",
                got: "\(s.app.store.notices.map(\.body))"
            )
            try requireRings(0, in: window, s: s)
            try requireDot(on: stripTab(first, of: project, in: window, s: s), .working, ringed: false, s: s)
        }
        try await usageLimit(of: agent, in: first, of: project, window: window, s: s)

        try await s.step("Press ⇧⌘[ (Previous Tab)") {
            try s.user.press("{", .command, in: window)
        } expect: {
            try s.check(
                project.activeTab === first,
                "tab 1 in front",
                got: project.activeTab.map { project.tabState.title(of: $0) } ?? "none"
            )
        }

        let server = try await s.prepare(
            "The claude of tab 2 starts a dev server in the background; Claude Code lists its process in the registry"
        ) {
            try startServer(for: claudes[1], in: repo, s: s)
        }
        try await s.prepare(
            "The claude of tab 2 works and stops with the server and an endless caffeinate running (UserPromptSubmit, "
                + "Stop)"
        ) {
            send(.userPromptSubmit, from: claudes[1], s: s)
            send(
                .stop,
                running: [],
                tasks: ["b1": .shell, "b2": .shell],
                commands: ["b1": server, "b2": "caffeinate -d -i -s"],
                from: claudes[1],
                s: s
            )
        }
        var sawServerFinished = false
        try await s.step("Look at the notice and tab 2 once the server listens", within: .seconds(30)) {
        } expect: {
            if !sawServerFinished {
                _ = try s.notice("Claude finished", saying: "backend · main · tab 2", in: window)
                try ScenarioCheckFailure.requireEqual(
                    s.ui.labels("Claude finished", in: window).count,
                    1,
                    "Finished notices"
                )
                sawServerFinished = true
            }
            try ScenarioCheckFailure.requireEqual(claudes[1].displayStatus, AgentStatus.done, "the status of tab 2")
            try ScenarioCheckFailure.requireEqual(
                project.unseenEvent(of: second),
                AgentStatus.done,
                "the event of tab 2"
            )
            let waiting = tabRowLabels("1 shell", in: window, s: s)
            try s.check(waiting.isEmpty, "nothing waits for the server or caffeinate", got: "\(waiting.count) labels")
        }
        await s.shot("server-done", of: window)

        try await s.step("Press ⇧⌘] (Next Tab)") {
            try s.user.press("}", .command, in: window)
        } expect: {
            try s.check(
                project.activeTab === second,
                "tab 2 in front",
                got: project.activeTab.map { project.tabState.title(of: $0) } ?? "none"
            )
        }
        let before = shownAndPastNotices(.finished, s).count
        try await s.prepare(
            "The claude of tab 1 starts background agent a3, which arms a monitor with a 3 s limit and finishes; "
                + "Claude Code wakes claude, which stops with only the monitor listed (SubagentStart, PostToolUse "
                + "Monitor read as long ago as the deadline's margin, SubagentStop, UserPromptSubmit, Stop)"
        ) {
            let margin = Double(ClaudeHookTranslator.deadlineMargin.components.seconds)
            send(.subagentStart, subagent: "a3", from: agent, s: s)
            send(
                .postToolUse,
                subagent: "a3",
                tool: "Monitor",
                startedTask: "m3",
                timeLimit: .seconds(3),
                readAt: Date(timeIntervalSinceNow: -margin),
                from: agent,
                s: s
            )
            send(.subagentStop, subagent: "a3", running: ["a3"], tasks: ["m3": .shell], from: agent, s: s)
            send(.userPromptSubmit, prompt: wakeUp("a3"), from: agent, s: s)
            send(.stop, running: [], tasks: ["m3": .shell], from: agent, s: s)
        }
        var told: [String] = []
        try await s.step("Look at the notice and tab 1's row while a3's monitor runs") {
        } expect: {
            try tabRow(says: "1 agent", in: window, s: s)
            try ScenarioCheckFailure.requireEqual(agent.status, AgentStatus.waiting(agents: 1), "the agent's status")
            told = shownAndPastNotices(.finished, s)
            try ScenarioCheckFailure.requireEqual(told.count, before + 1, "Finished notices: \(told)")
        }
        try await s.step("Look at the notices and tab 1 past the monitor's deadline", within: .seconds(20)) {
        } expect: {
            try ScenarioCheckFailure.requireEqual(agent.displayStatus, AgentStatus.done, "the status of tab 1")
            await hostTookEvents(s)
            try ScenarioCheckFailure.requireEqual(shownAndPastNotices(.finished, s), told, "the Finished notices")
            let waiting = tabRowLabels("1 agent", in: window, s: s)
            try s.check(waiting.isEmpty, "nothing waits for the monitor", got: "\(waiting.count) labels")
        }
        await s.shot("monitor-deadline-done", of: window)

        try await abandonedQuestion(of: agent, in: first, of: project, window: window, s: s)
        try await cleanExit(of: tabs, s: s)
    }

    /// Has a background agent of the claude of `tab`, out of sight, ask to run a command: the dot needs you, ringed
    /// in its colour; the session then ends with the question open, and the ring goes with it, though the user
    /// never answered nor looked.
    @MainActor
    private static func abandonedQuestion(
        of agent: PaneModel,
        in tab: TabModel,
        of project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.prepare(
            "The claude of tab 1 starts background agent a4 and stops; a4 asks to run a command (UserPromptSubmit, "
                + "SubagentStart, Stop, PermissionRequest)"
        ) {
            send(.userPromptSubmit, from: agent, s: s)
            send(.subagentStart, subagent: "a4", from: agent, s: s)
            send(.stop, running: ["a4"], from: agent, s: s)
            send(.permissionRequest, subagent: "a4", tool: "Bash", from: agent, s: s)
        }
        try await s.step("Look at tab 1's dot in the strip") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(agent.displayStatus, AgentStatus.needsYou, "the status of tab 1")
            try ScenarioCheckFailure.requireEqual(project.unseenEvent(of: tab), AgentStatus.needsYou, "its event")
            let dot = try s.found(
                UIProbe.subtree(try stripTab(tab, of: project, in: window, s: s)).compactMap { $0 as? StatusDotView }
                    .first,
                "a status dot on tab 1"
            )
            let yellow = Theme.Color.statusWaiting
            try ScenarioCheckFailure.requireEqual(dot.look.middleColor, yellow, "the middle of tab 1's dot")
            try ScenarioCheckFailure.requireEqual(dot.look.ring, yellow, "the ring of tab 1's dot")
            try ScenarioCheckFailure.requireEqual(dot.toolTip, "needs you · not seen: needs you", "its tooltip")
        }
        await s.shot("question-unseen", of: window)
        try await s.prepare("The session of tab 1 ends with a4's question open (SessionEnd)") {
            send(.sessionEnd, from: agent, s: s)
        }
        try await s.step("Look at tab 1's dot: its question is gone, and so is the ring") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(agent.displayStatus, AgentStatus.idle, "the status of tab 1")
            try ScenarioCheckFailure.requireEqual(project.unseenEvent(of: tab), nil, "the event of tab 1")
            try requireRings(0, in: window, s: s)
            try requireDot(on: stripTab(tab, of: project, in: window, s: s), .idle, ringed: false, s: s)
        }
    }

    /// The claude of tab 2 of `tabs` ends with `/exit` out of sight, a code of 0 through its `login` wrapper.
    ///
    /// ⇧⌘[ goes to tab 1 first. The dots of tab 2 take the idle ring with no unseen ring and the status bar counts
    /// no failure; ⇧⌘] shows its pane saying exited by the idle dot, over the strip with Restart and no code.
    private static func cleanExit(of tabs: QuitBusyScenario.TwoClaudeTabs, s: ScenarioContext) async throws {
        let (window, project, pane) = (tabs.window, tabs.project, tabs.claudes[1])
        let back = try s.found(project.tab(of: tabs.claudes[0]), "the first claude tab")
        let tab = try s.found(project.tab(of: pane), "the second claude tab")
        try await s.step("Press ⇧⌘[ (Previous Tab)") {
            try s.user.press("{", .command, in: window)
        } expect: {
            try s.check(project.activeTab === back, "tab 1 in front", got: "another tab")
            try requireRings(0, in: window, s: s)
        }
        try await s.prepare("The claude of tab 2 ends out of sight (/exit)") {
            try s.ui.terminal(of: pane).sendText("/exit", submit: true)
        }
        try await s.step("Look at tab 2's dots and the status bar") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(pane.exit?.code, 0, "the code tab 2 exited with")
            try ScenarioCheckFailure.requireEqual(pane.displayStatus, AgentStatus.idle, "the status of tab 2")
            try ScenarioCheckFailure.requireEqual(pane.statusWord, "exited", "the word of tab 2")
            try ScenarioCheckFailure.requireEqual(project.unseenEvent(of: tab), nil, "the event of tab 2")
            try requireRings(0, in: window, s: s)
            try requireDot(on: stripTab(tab, of: project, in: window, s: s), .idle, ringed: false, s: s)
            let bar = try s.found(s.ui.views(in: window).first { $0 is StatusBarView }, "the status bar")
            let said = UIProbe.subtree(bar).compactMap { ($0 as? NSTextField)?.stringValue }
            try s.check(!said.contains { $0.contains("exited") }, "no exited in the status bar", got: "\(said)")
        }
        try await s.step("Press ⇧⌘] (Next Tab)") {
            try s.user.press("}", .command, in: window)
        } expect: {
            try s.check(project.activeTab === tab, "tab 2 in front", got: "another tab")
            let view = try s.found(
                sequence(first: try s.ui.terminal(of: pane) as NSView, next: \.superview).first { $0 is PaneView },
                "the pane of tab 2"
            )
            let word = try s.found(
                UIProbe.subtree(view).compactMap { $0 as? StatusWordView }.first { !$0.isHiddenOrHasHiddenAncestor },
                "the status in the pane's header"
            )
            _ = try s.ui.label("exited", in: window, inside: word)
            let dot = try s.found(UIProbe.subtree(word).compactMap { $0 as? StatusDotView }.first, "its dot")
            try ScenarioCheckFailure.requireEqual(dot.style, DotStyle.idle, "the dot in the pane's header")
            try s.check(!dot.showsUnseenRing, "no unseen ring in the header", got: "a ring")
            _ = try s.ui.label("Claude exited", in: window, inside: view)
            _ = try s.ui.button("Restart", in: window, inside: view)
            let texts = UIProbe.subtree(view).compactMap { ($0 as? NSTextField)?.stringValue }
            try s.check(!texts.contains { $0.contains("code") }, "no code on the strip", got: "\(texts)")
            try requireRings(0, in: window, s: s)
        }
        await s.shot("exited-clean", of: window)
    }

    /// Has the claude of `tab`, out of sight, run into the usage limit its status line shows used up: a grey dot and
    /// `limit · HH:mm`, one notice with the reset time and grey rings; its next work takes the rings off.
    @MainActor
    private static func usageLimit(
        of agent: PaneModel,
        in tab: TabModel,
        of project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let reset = Date().addingTimeInterval(2 * 3600)
        let time = UsageText.resetTime(reset, now: Date())
        try await s.prepare(
            "The status line of tab 1's claude shows its five-hour limit used up; it works, then runs into the "
                + "limit (status line, UserPromptSubmit, StopFailure rate_limit)"
        ) {
            let usage = AgentUsage(fiveHour: AgentUsage.Limit(percent: 100, resetsAt: reset))
            s.app.store.playUsage(usage, ofAgent: agent.agentID)
            send(.userPromptSubmit, from: agent, s: s)
            send(.stopFailure, error: "rate_limit", from: agent, s: s)
        }
        try await s.step("Look at the grey notice and tab 1") {
        } expect: {
            let saying = "\(project.noticeTitle(of: tab)) · resets at \(time)"
            _ = try s.notice("Claude hit the usage limit", saying: saying, in: window)
            try ScenarioCheckFailure.requireEqual(agent.statusWord, "limit · \(time)", "the word of tab 1")
            _ = try s.ui.label("limit · \(time)", in: window)
            try ScenarioCheckFailure.requireEqual(
                project.unseenEvent(of: tab),
                AgentStatus.limit(resetsAt: nil),
                "the event of tab 1"
            )
            try requireRings(2, in: window, s: s)
            try requireDot(on: stripTab(tab, of: project, in: window, s: s), .limit, ringed: true, s: s)
            let rings = s.ui.views(in: window).compactMap { $0 as? StatusDotView }.compactMap(\.unseenRing)
            try s.check(rings.allSatisfy { $0 == .limit }, "grey rings", got: "\(rings)")
        }
        await s.shot("limit-unseen", of: window)
        try await s.prepare("The user continues tab 1's claude (UserPromptSubmit)") {
            send(.userPromptSubmit, from: agent, s: s)
        }
        try await s.step("Look at tab 1's dot once its claude works again") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(agent.displayStatus, AgentStatus.working, "the status of tab 1")
            try requireRings(0, in: window, s: s)
        }
        let soon = Date().addingTimeInterval(3)
        let before = shownAndPastNotices(.limit, s).count
        try await s.prepare(
            "The status line shows the limit used up for 3 s more; tab 1's claude runs into it again (status line, "
                + "StopFailure rate_limit)"
        ) {
            let usage = AgentUsage(fiveHour: AgentUsage.Limit(percent: 100, resetsAt: soon))
            s.app.store.playUsage(usage, ofAgent: agent.agentID)
            send(.stopFailure, error: "rate_limit", from: agent, s: s)
        }
        var told: [String] = []
        try await s.step("Look at tab 1 at the limit, and its one new notice") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(agent.displayStatus, AgentStatus.limit(resetsAt: soon), "tab 1")
            // The notice comes after the status, from the host: the count is read once it is in.
            told = shownAndPastNotices(.limit, s)
            try ScenarioCheckFailure.requireEqual(told.count, before + 1, "the notices of the limit: \(told)")
        }
        try await s.step("Wait until the limit starts over: tab 1's dot is idle, with no notice of that") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(agent.displayStatus, AgentStatus.idle, "the status of tab 1")
            try requireDot(on: stripTab(tab, of: project, in: window, s: s), .idle, ringed: true, s: s)
            try ScenarioCheckFailure.requireEqual(shownAndPastNotices(.limit, s), told, "the notices of the limit")
        }
        await s.shot("limit-over", of: window)
        try await s.prepare("The user continues tab 1's claude (UserPromptSubmit)") {
            send(.userPromptSubmit, from: agent, s: s)
        }
        try await s.step("Look at tab 1's dot once its claude works again") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(agent.displayStatus, AgentStatus.working, "the status of tab 1")
            try requireRings(0, in: window, s: s)
        }
    }

    @MainActor
    private static func shownAndPastNotices(_ kind: AgentStateNotice.Kind, _ s: ScenarioContext) -> [String] {
        let center = s.app.store.noticeCenter
        return (Array(center.stacks.values.joined()) + center.history).compactMap { notice in
            guard case .agent(let state) = notice.content, state.kind == kind else { return nil }
            return "\(notice.id): \(state.body)"
        }
        .sorted()
    }

    /// The labels on a tab's row reading `text`.
    private static func tabRowLabels(_ text: String, in window: NSWindow, s: ScenarioContext) -> [NSTextField] {
        let rows = s.ui.views(in: window).compactMap { $0 as? TabRowView }
        return s.ui.labels(text, in: window).filter { label in rows.contains { label.isDescendant(of: $0) } }
    }

    /// Checks a tab's row shows `work` before its dot, which says `waiting` only in its tooltip.
    private static func tabRow(says work: String, in window: NSWindow, s: ScenarioContext) throws {
        let rows = s.ui.views(in: window).compactMap { $0 as? TabRowView }
        let saying = rows.filter { row in
            let status = UIProbe.subtree(row).compactMap { $0 as? StatusWordView }.first
            return !s.ui.labels(work, in: window).filter { $0.isDescendant(of: row) }.isEmpty
                && status?.toolTip?.hasPrefix("waiting") == true && status?.shownWord.isEmpty == true
        }
        try s.check(!saying.isEmpty, "a tab's row says waiting and \(work)", got: s.ui.summary(of: window))
    }

    /// Starts a stand-in for the claude of `pane` with a dev server in the background, and its registry file.
    ///
    /// The stand-in runs the server as Claude Code's Bash tool does, in a shell that `eval`s it; the registry
    /// file gives Drakkar its pid. The server listens on the first free port of 127.0.0.1 from 18000, as a dev
    /// server on its own port does, and ends with the stand-in.
    ///
    /// - Returns: The server's command, as `background_tasks` lists it.
    @MainActor
    private static func startServer(for pane: PaneModel, in repo: URL, s: ScenarioContext) throws -> String {
        let command = """
            /usr/bin/python3 -c 'import os, socket, time
            s = socket.socket()
            for p in range(18000, 19000):
                try:
                    s.bind(("127.0.0.1", p)); break
                except OSError:
                    pass
            s.listen()
            end = time.time() + 300
            while time.time() < end: os.kill(int(os.environ["AGENT_PID"]), 0); time.sleep(0.5)'
            """
        let quoted = "'" + command.replacing("'", with: #"'"'"'"#) + "'"
        let shell = "eval \(quoted) < /dev/null && pwd -P >| /dev/null"
        let pid = try ScenarioChildren.shared.start(
            ["/bin/sh", "-c", #"export AGENT_PID=$$; /bin/zsh -f -c "$1" & wait"#, "sh", shell],
            environment: ["PATH": "/usr/bin:/bin"],
            root: s.root.url
        ) { actions in
            for target in Int32(0)...2 {
                posix_spawn_file_actions_addopen(&actions, target, "/dev/null", target == 0 ? O_RDONLY : O_WRONLY, 0)
            }
        }
        let registry = s.root.home.appending(path: "claude/sessions", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: registry, withIntermediateDirectories: true)
        let entry: [String: Any] = [
            "pid": pid,
            "sessionId": pane.sessionID ?? "",
            "cwd": repo.path(percentEncoded: false),
            "kind": "interactive",
            "status": "idle",
        ]
        try JSONSerialization.data(withJSONObject: entry)
            .write(to: registry.appending(path: "\(pid).json"), options: .atomic)
        return command
    }

    /// The button of `tab` in the strip: by place, as the tabs of one workspace share its name.
    @MainActor
    static func stripTab(
        _ tab: TabModel,
        of project: ProjectStore,
        in window: NSWindow,
        s: ScenarioContext
    ) throws -> NSView {
        let strip = try s.ui.tabStrip(in: window)
        let index = try s.found(project.openTabs.firstIndex { $0 === tab }, "the tab among the open ones")
        return try s.found(
            strip.tabs.indices.contains(index) ? strip.tabs[index] : nil,
            "tab \(index + 1) in the strip",
            got: "\(strip.tabs.count) tabs"
        )
    }

    /// Fails unless the status dot of the strip's tab `button` is `style`, with or without the unseen ring.
    @MainActor
    private static func requireDot(on button: NSView, _ style: DotStyle, ringed: Bool, s: ScenarioContext) throws {
        let dot = try s.found(
            UIProbe.subtree(button).compactMap { $0 as? StatusDotView }.first,
            "a status dot on the tab"
        )
        try ScenarioCheckFailure.requireEqual(dot.style, style, "the dot of the tab")
        try ScenarioCheckFailure.requireEqual(dot.showsUnseenRing, ringed, "the ring on the tab")
    }

    /// Makes the window of `project` the one the user looks at, with Drakkar in front.
    @MainActor
    static func look(at project: ProjectStore, s: ScenarioContext) {
        s.app.store.appWindows.isActive = true
        s.app.store.appWindows.keyWindowID = s.app.store.appWindows.window(of: project)?.id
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
    /// `SubagentStop` list the background subagents (`running`) and other tasks (`tasks`, the shells'
    /// `commands`) in flight.
    @MainActor
    private static func send(
        _ name: ClaudeHookEvent.Name,
        subagent: String? = nil,
        tool: String? = nil,
        input: ClaudeHookEvent.ToolInput? = nil,
        error: String? = nil,
        running: Set<String>? = nil,
        tasks: [String: BackgroundTaskKind]? = nil,
        commands: [String: String]? = nil,
        crons: [String: String]? = nil,
        prompt: String? = nil,
        startedTask: String? = nil,
        timeLimit: Duration? = nil,
        readAt: Date? = nil,
        source: String? = nil,
        session: String? = nil,
        from pane: PaneModel,
        s: ScenarioContext
    ) {
        var event = ClaudeHookEvent(
            name: name,
            sessionID: session ?? pane.sessionID ?? "session",
            agentID: pane.agentID,
            subagentID: subagent,
            toolName: tool,
            toolInput: input,
            error: error,
            source: source,
            prompt: prompt,
            startedTaskID: startedTask,
            startedTaskTimeLimit: timeLimit,
            backgroundAgents: running,
            backgroundTasks: tasks,
            backgroundCommands: commands,
            sessionCrons: crons.map { $0.map { ClaudeHookEvent.SessionCron(id: $0.key, prompt: $0.value) } }
        )
        event.receivedAt = readAt
        s.app.store.handle(event)
    }

    /// Waits until this Mac's host took every hook event sent to it.
    private static func hostTookEvents(_ s: ScenarioContext) async {
        await s.app.launched.thisMac.engine.waitForQueued()
    }

    /// Fails unless the host holds the agent's subagent shell b2 and checks none of its shells for servers: a2's shell
    /// is waited for whatever it does.
    private static func requireNoServerCheck(ofAgent agentID: String, s: ScenarioContext) async throws {
        let engine = s.app.launched.thisMac.engine
        let turn = await engine.turn(ofAgent: agentID)
        try ScenarioCheckFailure.requireEqual(
            turn?.background.tasks["b2"],
            BackgroundTaskKind.shell,
            "the host's tasks of tab 1"
        )
        let checks = await engine.checksShells(ofAgent: agentID)
        try s.check(!checks, "no check for servers", got: "the host checks tab 1's shells")
    }

    /// The prompt Claude Code wakes the agent with when its background agent or shell `id` finished.
    private static func wakeUp(_ id: String) -> String {
        "<task-notification>\n<task-id>\(id)</task-id>\n<status>completed</status>\n</task-notification>"
    }
}
#endif
