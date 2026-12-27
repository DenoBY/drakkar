#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// The tabs of the Scratch window: a terminal and a second claude beside the first, none stopped by another.
///
/// Tabs move along the title bar. A tab of a busy agent asks before it closes, and nothing closes or hides under the
/// question; ⇧⌘T brings it back on its session. A closed session is in the history and opens in a new tab. Without
/// tabs the window offers new ones, ⌘W hides it, and it starts a claude as it shows again. The next launch has the
/// tabs back: only the one in front starts, another as it comes forward, a terminal clean.
enum ScratchTabsScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Scratch/",
            "Sources/DrakkarUI/Scratch/",
            "Sources/DrakkarUI/Tabs/TabStripRow.swift",
            "Sources/DrakkarUI/Tabs/TabStripButton.swift",
            "Sources/DrakkarUI/Tabs/NewTabMenu.swift",
            "Sources/DrakkarUI/Dialogs/BusyAgentsDialog.swift",
            "Sources/DrakkarServices/Persistence/AppStateStore.swift",
            "Sources/DrakkarServices/Persistence/ScratchTabsStep.swift",
            "Sources/Drakkar/Debug/Scenarios/ScratchProbes.swift",
        ),
        summary:
            "Scratch holds a terminal and a second claude beside the first; tabs are dragged; a busy agent's tab asks "
            + "before it closes and nothing closes or hides under the question; ⇧⌘T brings it back on its session; a "
            + "closed session is in the history and opens in a new tab; without tabs the window offers new ones, ⌘W "
            + "hides it and showing it starts a claude; the next launch has the tabs back, each started as it is shown",
        launches: 2
    ) { s in
        let run = try await ScratchRun.start(s)
        if s.launch == 1 {
            try await openBeside(run)
            try await drag(run)
            try await rename(run)
            try await closeBusy(run)
            try await history(run)
            try await emptyWindow(run)
            try await leaveTabs(run)
        } else {
            try await tabsAreBack(run)
        }
    }

    private static let closeQuestion = "Close this tab?"
    private static let shellOutput = "typed-in-the-shell"

    // MARK: - Beside each other

    private static func openBeside(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.scratchWindow)
        try await s.step("Press ⌘J: one tab with claude") {
            try s.user.press("j", .command, in: run.window)
        } expect: {
            _ = try run.agent()
            try ScenarioCheckFailure.requireEqual(try run.tabNames(), [ScratchStore.newSessionTitle], "the tabs")
        }
        let first = try run.agent()
        try await s.prepare("Its agent answers, and Claude Code writes the transcript") {
            try finishTurn(of: first, run)
        }

        try await s.step("Press ⌘T: + offers Claude and Shell, no machine named") {
            try s.user.press("t", .command, in: window)
        } expect: {
            _ = try s.ui.menuItem("Claude", in: window)
            _ = try s.ui.menuItem("Shell", in: window)
            try ScenarioCheckFailure.requireEqual(s.ui.menuItems(in: window).count, 2, "the rows")
        }
        await s.shot("new-tab-menu", of: window)

        try await s.step("Press 2: a terminal in the Scratch folder, claude as it was") {
            s.user.pressInFocus("2", [], in: window)
        } expect: {
            let shell = try s.found(run.scratch.activeTab?.pane, "the terminal")
            try ScenarioCheckFailure.requireEqual(shell.kind, .shell, "what it runs")
            try ScenarioCheckFailure.requireEqual(shell.directory, first.directory, "its folder")
            try s.requireTyping(into: shell, in: window)
            try s.check(first.exit == nil, "the first agent running", got: "ended")
            try ScenarioCheckFailure.requireEqual(try run.tabNames().count, 2, "the tabs")
        }
        try await s.step("Type a command") {
            s.user.type("echo \(shellOutput) && ls -a\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: try s.found(run.scratch.activeTab?.pane, "the terminal"))
            try s.check(screen.contains("\n\(shellOutput)\n"), "what it printed", got: s.tail(screen))
        }
        await s.shot("terminal", of: window)

        try await s.step("Press ⌘T and 1: a second claude, the first as it was") {
            try run.pickNewTab("1")
        } expect: {
            let agent = try run.agent()
            try s.check(agent !== first, "an agent of its own", got: "the first")
            try s.requireTyping(into: agent, in: window)
            try s.check(first.exit == nil, "the first agent running", got: "ended")
            try ScenarioCheckFailure.requireEqual(run.scratch.tabs.map(\.kind), [.agent, .shell, .agent], "the tabs")
        }
        let second = try run.agent()
        try await s.prepare("The second agent gets a task; the first rests") {
            run.send(.sessionStart, from: second)
            run.send(.userPromptSubmit, from: second)
        }
        try await s.prepare("Its status line reports the model and the context") {
            var usage = AgentUsage()
            usage.model = "Opus 5.6"
            usage.effort = "high"
            usage.context = AgentUsage.Context(usedTokens: 220_000, windowSize: 1_000_000, percent: 22)
            s.app.store.agentRuns.noteUsage(usage, by: .claude, ofAgent: second.agentID)
        }
        try await s.step("Look at the bar under the terminal: the model and the context of the tab in front") {
        } expect: {
            _ = try s.ui.label("Opus 5.6 · high · 22% of 1M", in: window, inside: try run.content())
        }
        await s.shot("three-tabs", of: window)
    }

    // MARK: - Order

    /// The drag is the row's preview, as the mouse's would hang the main thread.
    private static func drag(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.scratchWindow)
        let controller = try s.found(window.windowController as? ScratchWindowController, "the window's controller")
        let order = run.scratch.tabs.map(\.id)
        let last = try s.found(run.scratch.tabs.last, "the last tab")
        try await s.step("Drag the last tab to the start and let go") {
            controller.previewTabDrag(of: last, by: -window.frame.width)
            controller.endTabDrag(dropping: true)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                run.scratch.tabs.map(\.id),
                [order[2], order[0], order[1]],
                "the order of the tabs"
            )
            try s.check(run.scratch.activeTab === last, "the dragged tab in front", got: "another")
        }
        await s.shot("dragged", of: window)
    }

    // MARK: - Names

    /// The field keeps the keyboard while the agent's status changes under it, which draws the window again.
    private static func rename(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.scratchWindow)
        let agent = try run.agent()
        try await s.step("Right-click the tab in front") {
            try s.user.rightClick(try run.activeTabButton())
        } expect: {
            for title in ["Rename tab…", "Close tab", "Close other tabs"] { _ = try s.ui.menuItem(title, in: window) }
        }
        await s.shot("tab-menu", of: window)
        try await s.step("Click Rename tab…: the name turns into a field") {
            try s.user.press(try s.ui.menuItem("Rename tab…", in: window))
        } expect: {
            try requireNameField(run)
        }
        try await s.prepare("The agent asks to run Bash, then goes on, meanwhile") {
            run.send(.permissionRequest, from: agent, tool: "Bash")
            run.send(.userPromptSubmit, from: agent)
        }
        try await s.step("Type a name: the field still has the keyboard") {
            try requireNameField(run)
            s.user.type("Parsers", in: window)
        } expect: {
            try requireNameField(run)
        }
        try await s.step("Press Return: the tab has the name, its terminal the keyboard") {
            s.user.type("\n", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try run.tabNames().first, "Parsers", "its name")
            try s.requireTyping(into: agent, in: window)
        }
    }

    private static func requireNameField(_ run: ScratchRun) throws {
        let editor = run.scratchWindow.firstResponder as? NSTextView
        let tab = try run.activeTabButton()
        let focus = run.s.ui.focus(in: run.scratchWindow)
        try run.s.check(editor?.isDescendant(of: tab) == true, "the keyboard in the tab's name", got: focus)
    }

    // MARK: - Closing

    private static func closeBusy(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.scratchWindow)
        let agent = try run.agent()
        let session = try s.found(agent.sessionID, "its session")
        let process = try s.found(try s.ui.terminal(of: agent).foregroundProcessID, "its process")
        try await s.prepare("Claude Code writes its transcript") {
            try ScratchScenario.writeTranscript(session: session, in: agent.directory, s: s)
        }
        try await s.step("Press ⌘W while the agent works: it asks") {
            try s.user.press("w", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog(closeQuestion, in: window)
            let consequence = "This agent stops. Its session stays in the history, and you can resume it."
            _ = try s.ui.label(consequence, in: window, inside: dialog)
            try s.ui.statusDot("working", in: window, inside: dialog)
            _ = try s.ui.button("Close tab", in: window, inside: dialog)
        }
        await s.shot("close-question", of: window)

        // With the keyboard in the window ⌘J would hide it: only the question holds it now.
        try await run.windowHasKeyboard(true)
        let presses: [(String, () throws -> Void)] = [
            ("Press ⌘W", { try s.user.pressPastMenu("w", .command, in: window) }),
            ("Press ⌘J", { try s.user.press("j", .command, in: window) }),
            ("Click the red button", { try run.clickRed() }),
            (
                "Click the Scratch icon on the rail",
                { try s.user.press(try s.ui.railButton(ScratchStore.name, in: run.window)) }
            ),
        ]
        for (title, press) in presses {
            try await s.step("\(title) over the question: nothing closes", press) {
                _ = try s.ui.requireDialog(closeQuestion, in: window)
                try run.requireOpen()
                try ScenarioCheckFailure.requireEqual(run.scratch.tabs.count, 3, "the tabs")
            }
        }
        try await run.windowHasKeyboard(false)

        try await s.step("Click Cancel: the agent goes on") {
            let dialog = try s.ui.requireDialog(closeQuestion, in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(closeQuestion, in: window) == nil, "the question closed", got: "open")
            try s.check(run.scratch.activeTab?.pane === agent, "the same agent", got: "another")
            try s.requireTyping(into: agent, in: window)
        }

        try await s.step("Press ⌘W again") {
            try s.user.press("w", .command, in: window)
        } expect: {
            _ = try s.ui.requireDialog(closeQuestion, in: window)
        }
        try await s.step("Press Return: the tab closes, its agent stops, the next one comes forward") {
            s.user.type("\n", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(run.scratch.tabs.map(\.kind), [.agent, .shell], "the tabs left")
            try s.check(!s.disk.isRunning(process), "the agent's process gone", got: "still running")
            try s.check(run.scratch.activeTab === run.scratch.tabs.first, "the next tab in front", got: "another")
            try s.requireTyping(into: try run.agent(), in: window)
        }
        try await s.step("Press ⇧⌘T: the tab comes back in its place on its session") {
            try s.user.press("t", [.command, .shift], in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(run.scratch.tabs.map(\.kind), [.agent, .agent, .shell], "the tabs")
            let back = try run.agent()
            try ScenarioCheckFailure.requireEqual(back.sessionID, session, "its session")
            try s.check(run.scratch.activeTab === run.scratch.tabs.first, "the tab back in its place", got: "another")
        }
        try await s.prepare("Its agent rests") { run.send(.sessionStart, from: try run.agent()) }
    }

    // MARK: - History

    private static func history(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.scratchWindow)
        let session = try s.found(try run.agent().sessionID, "the session in front")
        try await s.step("Press ⌘W on an agent at rest: no question") {
            try s.user.press("w", .command, in: window)
        } expect: {
            try s.check(s.ui.dialog(closeQuestion, in: window) == nil, "no question", got: "“\(closeQuestion)”")
            try ScenarioCheckFailure.requireEqual(run.scratch.tabs.count, 2, "the tabs")
        }
        try await s.step("Click the earlier sessions: the closed one alone") {
            try s.user.press(try run.historyButton())
        } expect: {
            _ = try s.ui.menuItem(ScratchScenario.oldTitle, in: window)
            try ScenarioCheckFailure.requireEqual(s.ui.menuItems(in: window).count, 1, "the rows")
        }
        await s.shot("history", of: window)
        try await s.step("Click it: it goes on in a new tab") {
            try s.user.press(try s.ui.menuItem(ScratchScenario.oldTitle, in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(run.scratch.tabs.map(\.kind), [.agent, .shell, .agent], "the tabs")
            let agent = try run.agent()
            try ScenarioCheckFailure.requireEqual(agent.sessionID, session, "its session")
            try s.requireTyping(into: agent, in: window)
            // Both conversations ask the same: a number tells the second one.
            let title = "\(ScratchScenario.oldTitle) 2"
            _ = try s.ui.label(title, in: window, inside: try run.activeTabButton())
        }
        await s.shot("from-history", of: window)
    }

    // MARK: - No tabs

    private static func emptyWindow(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.scratchWindow)
        try await s.prepare("Every agent rests") {
            for pane in run.scratch.panes where pane.kind.isAgent { run.send(.sessionStart, from: pane) }
        }
        for left in [2, 1, 0] {
            try await s.step("Press ⌘W: \(left) left, the window stays") {
                try s.user.press("w", .command, in: window)
            } expect: {
                try ScenarioCheckFailure.requireEqual(run.scratch.tabs.count, left, "the tabs")
                try run.requireOpen()
            }
        }
        try await s.step("Look at the window without tabs") {
        } expect: {
            let content = try run.content()
            _ = try s.ui.label("No tab open", in: window, inside: content)
            _ = try s.ui.label(
                "Open a tab with + or ⌘T, or resume an earlier session.",
                in: window,
                inside: content
            )
            _ = try s.ui.button("New shell tab", in: window, inside: content)
            _ = try s.ui.button("New Claude tab", in: window, inside: content)
            try run.requireKeyboardInContent()
        }
        await s.shot("empty", of: window)
        try await run.requireWholeAtSmallest(["New shell tab", "New Claude tab"], shot: "empty-at-smallest")

        try await s.step("Press ⌘W without tabs: the window hides") {
            try s.user.press("w", .command, in: window)
        } expect: {
            try run.requireHidden()
        }
        try await s.step("Press ⌘J: a new claude at once") {
            try s.user.press("j", .command, in: run.window)
        } expect: {
            try run.requireOpen()
            let agent = try run.agent()
            try s.requireTyping(into: agent, in: window)
            try ScenarioCheckFailure.requireEqual(run.scratch.tabs.count, 1, "the tabs")
        }
    }

    // MARK: - The next launch

    private static func leaveTabs(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.scratchWindow)
        try await s.prepare("The agent answers, and Claude Code writes its transcript") {
            try finishTurn(of: try run.agent(), run)
        }
        try await s.step("Press ⌘T and 2: a terminal beside it") {
            try run.pickNewTab("2")
        } expect: {
            let shell = try s.found(run.scratch.activeTab?.pane, "the terminal")
            try s.requireTyping(into: shell, in: window)
        }
        try await s.step("Type a command in it") {
            s.user.type("echo \(shellOutput)\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: try s.found(run.scratch.activeTab?.pane, "the terminal"))
            try s.check(screen.contains("\n\(shellOutput)\n"), "what it printed", got: s.tail(screen))
        }
        try await s.quitForNextLaunch(from: run.window)
    }

    private static func tabsAreBack(_ run: ScratchRun) async throws {
        let (s, window) = (run.s, run.scratchWindow)
        try await s.step("Look at the tabs before the window shows: nothing runs") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(run.scratch.tabs.map(\.kind), [.agent, .shell], "the tabs")
            try s.check(run.scratch.panes.isEmpty, "no program", got: "\(run.scratch.panes.count)")
        }
        try await s.step("Press ⌘J: a clean terminal in front, the agent waits") {
            try s.user.press("j", .command, in: run.window)
        } expect: {
            let shell = try s.found(run.scratch.activeTab?.pane, "the terminal")
            try ScenarioCheckFailure.requireEqual(shell.kind, .shell, "what it runs")
            try s.requireTyping(into: shell, in: window)
            let screen = try s.ui.screen(of: shell)
            try s.check(!screen.contains(shellOutput), "nothing of the last launch", got: s.tail(screen))
            try s.check(run.scratch.tabs.first?.pane == nil, "the agent not started", got: "it runs")
        }
        await s.shot("next-launch", of: window)
        try await s.step("Click the agent's tab: it goes on with its session") {
            try s.user.press("{", .command, in: window)
        } expect: {
            let agent = try run.agent()
            let session = run.scratch.tabs.first?.session
            try ScenarioCheckFailure.requireEqual(agent.sessionID, session, "its session")
            try s.requireTyping(into: agent, in: window)
        }
    }

    private static func finishTurn(of pane: PaneModel, _ run: ScratchRun) throws {
        run.send(.sessionStart, from: pane)
        run.send(.userPromptSubmit, from: pane)
        run.send(.stop, from: pane)
        let session = try run.s.found(pane.sessionID, "its session")
        try ScratchScenario.writeTranscript(session: session, in: pane.directory, s: run.s)
    }
}
#endif
