#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import Foundation

/// ⌘W on a shell pane that runs a program, answered both ways.
///
/// The shell lives under the scenario's root, and a claude typed there is the stand-in. Close the pane?
/// asks; Cancel keeps the pane and the program, Close removes the pane and ends the program.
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
            "Sources/DrakkarServices/Process/ShellIntegration.swift",
            "Sources/DrakkarHost/Claude/AgentFiles/ClaudeShim.swift",
            "Sources/Drakkar/ThisMacHost.swift",
        ).adding(Scenarios.tabs),
        summary:
            "Split a claude tab with a shell; claude typed there is the stand-in; with sleep 300 running ⌘W asks "
            + "Close the pane?, Cancel keeps it, Close ends it"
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
                s.app.pool.foregroundOfFocusedPane(in: project) == .prompt,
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
                s.app.pool.foregroundOfFocusedPane(in: project) == .prompt,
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
                s.app.pool.foregroundOfFocusedPane(in: project) == .prompt,
                "the shell back at its prompt",
                got: "still running"
            )
        }

        var sleeper: Int32?
        try await s.step("Type sleep 300 in the shell") {
            s.user.type("sleep 300\n", in: window)
        } expect: {
            guard case .program(let pid?) = s.app.pool.foregroundOfFocusedPane(in: project) else {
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
