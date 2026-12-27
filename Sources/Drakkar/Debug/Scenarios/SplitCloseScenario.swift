#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import Foundation

/// ⌘W on a shell pane that runs a program, answered both ways.
///
/// The shell lives under the scenario's root, and a claude typed there is the stand-in. Close the pane?
/// asks; Cancel keeps the pane and the program, its header dragged onto claude swaps the two, and Close removes the pane
/// and ends the program.
enum SplitCloseScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Project/ProcessArguments.swift",
            "Sources/DrakkarTerminal/",
            "Sources/DrakkarUI/Dialogs/ProjectDialogs.swift",
            "Sources/DrakkarUI/Dialogs/RunningPrograms.swift",
            "Sources/DrakkarUI/Components/Dialog.swift",
            "Sources/DrakkarUI/Components/PopupMenu.swift",
            "Sources/DrakkarUI/Components/MenuItem.swift",
            "Sources/DrakkarUI/Components/MenuOutline.swift",
            "Sources/DrakkarUI/Components/MenuParts.swift",
            "Sources/DrakkarUI/Components/MenuRowView.swift",
            "Sources/DrakkarUI/Components/MenuSearchRow.swift",
            "Sources/DrakkarServices/Process/ShellIntegration.swift",
            "Sources/DrakkarHost/Claude/AgentFiles/ClaudeShim.swift",
            "Sources/Drakkar/ThisMacHost.swift",
            "Sources/DrakkarUI/Tabs/PaneMoving.swift",
            "Sources/DrakkarUI/Window/ProjectClosing.swift",
            "Sources/DrakkarState/Project/Tabs/ProjectTabs+Close.swift",
            "Sources/DrakkarUI/Tabs/PaneDropOverlay.swift",
            "Sources/DrakkarUI/Panes/PaneDropZone.swift",
        ).adding(Scenarios.tabs),
        summary:
            "Split a claude tab with a shell; claude typed there is the stand-in; with sleep 300 running ⌘W asks "
            + "Close the pane?, Cancel keeps it; under Add to Backlog ⌘W closes and asks nothing; its header dragged over claude lights Swap and the drop trades their "
            + "places, sleep still running; Close ends it; "
            + "⇧⌘W with the agent at work asks Close window?, Cancel keeps both, Close closes the window"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeRepository("shop")
        }
        let history = s.disk.userShellHistory
        let historyBefore = try await s.prepare("Note the size and time of the user's ~/.zsh_history (read only)") {
            s.disk.stamp(of: history)
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        var tab: TabModel?
        try await s.step("Choose File › New Claude Tab") {
            try s.user.choose("File", "New Claude Tab", in: window)
        } expect: {
            _ = try s.runningClaude(in: project)
            tab = project.activeTab
        }
        let splitTab = try s.found(tab, "the claude tab")

        try await s.step("Press ⌘D (Split Right…)") {
            try s.user.press("d", .command, in: window)
        } expect: {
            _ = try s.ui.menuItem("Shell", in: window)
        }

        var shell: PaneModel?
        try await s.step("Click Shell", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Shell", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(splitTab.orderedPanes.count, 2, "the panes of the tab")
            let pane = try s.found(splitTab.focusedPane, "a focused pane")
            try s.check(pane.kind == .shell, "the new shell pane focused", got: "the \(pane.kind) pane")
            try s.requireTyping(into: pane, in: window)
            // The shell marks its prompt (OSC 133) once its startup files ran: typing before that may be lost.
            try s.check(
                s.app.pool.foregrounds.ofFocusedPane(in: project) == .prompt,
                "the shell at its prompt",
                got: "the shell still starting"
            )
            shell = pane
        }
        let shellPane = try s.found(shell, "the shell pane")
        // At its prompt the shell itself is in front of the terminal.
        let shellPID = try s.found(try s.ui.terminal(of: shellPane).foregroundProcessID, "the pid of the shell")

        try await s.step("Ask the shell what it is and where its home and history are") {
            // The answer words are computed, so the typed line itself never matches them. zsh, whose history is the
            // ~/.zsh_history checked at the end.
            let test =
                #"[[ -n $ZSH_VERSION && $HOME == $DRAKKAR_SCENARIO_ROOT/* && $HISTFILE == $DRAKKAR_SCENARIO_ROOT/* ]]"#
            s.user.type(
                test
                    + " && echo shell-in-$((6*7)) || echo shell-out-$((6*7)) SHELL=$SHELL HOME=$HOME HISTFILE=${HISTFILE:-none} ZDOTDIR=${ZDOTDIR:-none}\n",
                in: window
            )
        } expect: {
            let screen = try s.ui.screen(of: shellPane)
            guard !screen.contains("shell-out-42") else {
                throw ScenarioCheckFailure(
                    expected: "zsh, with HOME and HISTFILE under the scenario's root",
                    actual: s.tail(screen)
                )
            }
            try s.check(screen.contains("shell-in-42"), "zsh, HOME and HISTFILE under the root", got: s.tail(screen))
            try s.check(
                s.app.pool.foregrounds.ofFocusedPane(in: project) == .prompt,
                "the shell back at its prompt",
                got: "still running"
            )
        }

        try await s.step("Type claude in the shell, reading from /dev/null so it ends at once") {
            s.user.type("claude </dev/null\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: shellPane)
            try s.check(
                screen.contains(FakeClaude.banner),
                "the stand-in's “\(FakeClaude.banner)”",
                got: s.tail(screen)
            )
            try s.check(
                s.app.pool.foregrounds.ofFocusedPane(in: project) == .prompt,
                "the shell back at its prompt",
                got: "still running"
            )
        }

        var sleeper: Int32?
        try await s.step("Type sleep 300 in the shell") {
            s.user.type("sleep 300\n", in: window)
        } expect: {
            guard case .program(let pid?) = s.app.pool.foregrounds.ofFocusedPane(in: project) else {
                throw ScenarioCheckFailure(
                    expected: "a program in front of the shell",
                    actual: s.tail(try s.ui.screen(of: shellPane))
                )
            }
            let command = s.disk.commandLine(of: pid)
            try s.check(command.hasSuffix("sleep 300"), "sleep 300 running", got: "pid \(pid): \(command)")
            sleeper = pid
        }
        let pid = try s.found(sleeper, "the pid of sleep")

        try await s.step("Press ⌘W") {
            try s.user.press("w", .command, in: window)
        } expect: {
            try requireCloseQuestion(project: project, window: window, s: s)
        }
        await s.shot("close-pane", of: window)

        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Close the pane?", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(project.dialog == nil, "no question left", got: "\(project.dialog as Any)")
            try s.check(s.ui.dialog("Close the pane?", in: window) == nil, "the dialog closed", got: "still open")
            try ScenarioCheckFailure.requireEqual(splitTab.orderedPanes.count, 2, "the panes of the tab")
            try s.check(s.disk.isRunning(pid), "sleep still running", got: "it ended")
        }

        try await closesNothingUnderDialog(splitTab, of: project, in: window, s: s)
        try await swapByHeader(shellPane, tab: splitTab, pid: pid, in: window, s: s)

        try await s.step("Press ⌘W again") {
            try s.user.press("w", .command, in: window)
        } expect: {
            try requireCloseQuestion(project: project, window: window, s: s)
        }

        try await s.step("Click Close") {
            let dialog = try s.ui.requireDialog("Close the pane?", in: window)
            try s.user.press(try s.ui.button("Close", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Close the pane?", in: window) == nil, "the dialog closed", got: "still open")
            try ScenarioCheckFailure.requireEqual(splitTab.orderedPanes.count, 1, "the panes of the tab")
            try s.check(!splitTab.orderedPanes.contains { $0 === shellPane }, "the shell pane gone", got: "still there")
            try s.check(!s.disk.isRunning(pid), "sleep ended", got: "pid \(pid) still running")
        }
        await s.shot("closed", of: window)

        try await s.step("Look at the user's ~/.zsh_history once the shell is gone") {
        } expect: {
            try s.check(!s.disk.isRunning(shellPID), "the shell ended", got: "pid \(shellPID) still running")
            let after = s.disk.stamp(of: history)
            let was = historyBefore.map(\.description) ?? "no file"
            try s.check(
                after == historyBefore,
                "~/.zsh_history as it was: \(was)",
                got: after.map(\.description) ?? "no file"
            )
        }
        try await closesWindow(with: splitTab, in: window, s: s)
    }

    private static func closesWindow(with tab: TabModel, in window: NSWindow, s: ScenarioContext) async throws {
        let question = "Close window?"
        let pane = try s.found(tab.agentPane, "the claude pane")
        try await s.prepare("The agent works") {
            for name in [ClaudeHookEvent.Name.sessionStart, .userPromptSubmit] {
                s.app.store.handle(
                    ClaudeHookEvent(name: name, sessionID: pane.sessionID ?? "session", agentID: pane.agentID)
                )
            }
        }
        try await s.step("Press ⇧⌘W (Close Window) while the agent works: it asks") {
            try s.user.press("W", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog(question, in: window)
            _ = try s.ui.button("Close", in: window, inside: dialog)
        }
        await s.shot("close-window", of: window)
        try await s.step("Click Cancel: the window and the agent stay") {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(question, in: window) == nil, "the question closed", got: "open")
            try s.check(window.isVisible, "the window open", got: "closed")
            try s.check(pane.exit == nil, "the agent running", got: "ended")
        }
        // The window takes the answer a turn of the main actor later, and a press before that asks nothing.
        try await s.prepare("Give the window its answer") { try await Task.sleep(for: .milliseconds(100)) }
        try await s.step("Press ⇧⌘W again") {
            try s.user.press("W", .command, in: window)
        } expect: {
            _ = try s.ui.requireDialog(question, in: window)
        }
        try await s.step("Click Close: the window closes") {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Close", in: window, inside: dialog))
        } expect: {
            try s.check(!window.isVisible, "the window closed", got: "open")
        }
    }

    private static func closesNothingUnderDialog(
        _ tab: TabModel,
        of project: ProjectStore,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let dialog = "Add to Backlog"
        try await s.step("Press ⇧⌘B (Add to Backlog…)") {
            try s.user.press("b", [.command, .shift], in: window)
        } expect: {
            _ = try s.ui.requireDialog(dialog, in: window)
        }
        try await s.step("Press ⌘W over the dialog: the pane under it stays, with no question") {
            try s.user.pressPastMenu("w", .command, in: window)
        } expect: {
            _ = try s.ui.requireDialog(dialog, in: window)
            try s.check(project.dialog == nil, "no question", got: "\(project.dialog as Any)")
            try ScenarioCheckFailure.requireEqual(tab.orderedPanes.count, 2, "the panes of the tab")
        }
        try await s.step("Click Cancel in the dialog") {
            let shown = try s.ui.requireDialog(dialog, in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: shown))
        } expect: {
            try s.check(s.ui.dialog(dialog, in: window) == nil, "the dialog closed", got: "open")
        }
    }

    /// Drags the shell's header onto the middle of claude: Swap lights there while it is held, and the drop puts the
    /// shell first with its program still running.
    private static func swapByHeader(
        _ shell: PaneModel,
        tab: TabModel,
        pid: Int32,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let claude = try s.found(tab.orderedPanes.first { $0 !== shell }, "the claude pane")
        var swapShown = false
        try await s.step("Drag the shell's header onto claude and let go") {
            let from = try paneView(of: shell, s: s)
            let to = try paneView(of: claude, s: s)
            let header = try s.found(
                from.subviews.first { String(describing: type(of: $0)) == "PaneHeader" && !$0.isHidden },
                "the shell's header"
            )
            let target = to.convert(to.bounds, to: nil)
            try s.user.dragTracked(
                header,
                from: header.convert(NSPoint(x: header.bounds.midX, y: header.bounds.midY), to: nil),
                to: NSPoint(x: target.midX, y: target.midY),
                in: window
            ) {
                swapShown = UIProbe.subtree(window.contentView ?? NSView()).contains { view in
                    guard (view as? NSTextField)?.stringValue == "Swap", !view.isHiddenOrHasHiddenAncestor else {
                        return false
                    }
                    return target.contains(view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil))
                }
            }
        } expect: {
            try s.check(swapShown, "Swap lit over claude while the header was held", got: "nothing lit")
            try s.check(
                tab.orderedPanes.first === shell,
                "the shell first, claude after it",
                got: "the order as before"
            )
            try ScenarioCheckFailure.requireEqual(tab.orderedPanes.count, 2, "the panes of the tab")
            try s.check(tab.focusedPane === shell, "the shell still focused", got: "another pane")
            try s.check(s.disk.isRunning(pid), "sleep still running", got: "it ended")
        }
        await s.shot("swapped", of: window)
    }

    /// The view of `pane`: the pane view that holds its terminal.
    private static func paneView(of pane: PaneModel, s: ScenarioContext) throws -> NSView {
        var view: NSView? = try s.ui.terminal(of: pane)
        while let current = view, String(describing: type(of: current)) != "PaneView" { view = current.superview }
        return try s.found(view, "the view of the \(pane.kind) pane")
    }

    private static func requireCloseQuestion(project: ProjectStore, window: NSWindow, s: ScenarioContext) throws {
        guard case .closePane(let request) = project.dialog else {
            throw ScenarioCheckFailure(expected: "Close the pane? asked", actual: "\(project.dialog as Any)")
        }
        try ScenarioCheckFailure.requireEqual(request.program, "sleep 300", "the program the question names")
        _ = try s.ui.requireDialog("Close the pane?", in: window)
    }
}
#endif
