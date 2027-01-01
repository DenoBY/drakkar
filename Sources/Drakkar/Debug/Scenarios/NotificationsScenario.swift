#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The history behind the bell: the user's own delete that goes by unanswered is not missed, and its Undo still works
/// in the history; a program in a tab out of sight tells twice, with OSC 9 and OSC 777, one notice ×2, missed once it
/// goes by unanswered; a command past half a minute there tells its end; Settings › Notifications has ▶ after each
/// sound, off for A server without one; with In window off for terminals, the next one goes straight to the history,
/// missed; the history opened from the bell zeroes the count.
///
/// libghostty passes on at most one notification a second, and the same words once in five seconds: the two
/// a build tells differ and come a little over a second apart.
enum NotificationsScenario {
    static let taskTitle = "Show the Todo count on the project tab"
    static let built = "Build done"
    static let terminalsInWindow = "A program in a terminal: In window"

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Settings/SettingsNotificationsPage.swift",
            "Sources/DrakkarCore/Settings/NotificationSettings.swift",
            "Sources/DrakkarTerminal/",
        ).adding(Scenarios.notices),
        summary:
            "⌘⌫ in the Backlog: Task deleted with Undo; unanswered it leaves and the bell has nothing missed; the bell "
            + "opens the history, Undo there brings the task back and the row says Undone; a shell tab "
            + "out of sight tells Build done with OSC 9, then with OSC 777 and its text: one notice ×2, 1 missed once "
            + "it leaves unanswered; sleep 31 there "
            + "tells “sleep 31 finished in 31s” with Go to tab, × closes it; Settings › Notifications has ▶ after "
            + "each sound, off for A server; with In "
            + "window off for terminals in Settings › Notifications, the next Build done goes to the history, "
            + "missed: the bell has 2 missed, nothing in the window; the bell opens the history and the count goes"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeGitRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let backlog = try s.found(project.rootBacklog, "the backlog of shop")
        let windowID = try s.found(s.app.store.appWindows.window(of: project)?.id, "the window of shop")
        try await s.step("Look at the window until shop's backlog is read") {
        } expect: {
            try s.check(backlog.isLoaded, "the backlog read", got: "not yet")
        }
        try await s.prepare(
            "Drakkar is in front, its window key; the backlog holds one task; a build script tells its end with OSC 9"
        ) {
            s.app.store.appWindows.isActive = true
            s.app.store.appWindows.keyWindowID = windowID
            try backlog.add(title: taskTitle)
            try Data(buildScriptText.utf8).write(to: buildScript(s))
        }

        try await undoFromHistory(backlog: backlog, project: project, window: window, s: s)
        let shell = try await shellOutOfSight(project: project, window: window, s: s)
        try await joinedTwice(shell, window: window, s: s)
        try await longCommand(shell, window: window, s: s)
        try await turnTerminalsOff(in: window, s: s)
        try await straightToHistory(shell, window: window, s: s)
    }

    // MARK: - Undo from the history

    /// ⌘⌫ on the task, its notice left unanswered, then Undo from the history the bell opens.
    private static func undoFromHistory(
        backlog: BacklogStore,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Press ⌘3 (Backlog)") {
            try s.user.press("3", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .backlog, "the mode")
            _ = try BacklogScenario.row(1, in: window, s: s)
        }
        try await s.step("Click the #1 row") {
            try s.user.press(try BacklogScenario.row(1, in: window, s: s))
        } expect: {
            try BacklogScenario.requireSelected(1, title: taskTitle, in: window, s: s)
        }
        try await s.step("Press ⌘⌫ (Delete)") {
            try s.user.press("\u{7f}", .command, in: window)
        } expect: {
            try s.check(backlog.task(1) == nil, "#1 deleted", got: "still there")
            let notice = try s.notice("Task deleted", saying: "shop · Backlog · \(taskTitle)", in: window)
            _ = try s.ui.button("Undo", in: window, inside: notice)
        }
        await s.shot("stack", of: window)

        try await s.step("Leave the notice unanswered until it goes", within: .seconds(20)) {
        } expect: {
            try s.check((try? s.notice("Task deleted", in: window)) == nil, "the notice gone", got: "still there")
            try ScenarioCheckFailure.requireEqual(try missed(in: window, s: s), "", "the bell's count")
        }

        try await s.step("Click the bell") {
            try s.user.press(try bell(in: window, s: s))
        } expect: {
            let row = try historyRow("Task deleted", in: window, s: s)
            _ = try s.ui.label("shop · Backlog · \(taskTitle)", in: window, inside: row)
            _ = try s.ui.button("Undo", in: window, inside: row)
            try ScenarioCheckFailure.requireEqual(try missed(in: window, s: s), "", "the bell's count")
        }
        await s.shot("history", of: window)

        try await s.step("Click Undo in the history") {
            let row = try historyRow("Task deleted", in: window, s: s)
            try s.user.press(try s.ui.button("Undo", in: window, inside: row))
        } expect: {
            try ScenarioCheckFailure.requireEqual(backlog.tasks.map(\.number), [1], "the tasks")
            let row = try historyRow("Task deleted", in: window, s: s)
            _ = try s.ui.label("Undone", in: window, inside: row)
            try ScenarioCheckFailure.requireEqual(s.app.store.noticeCenter.missedCount, 0, "the missed count")
        }

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(historyRows(in: window, s: s).isEmpty, "the history closed", got: "still open")
        }
    }

    // MARK: - A program in a terminal

    /// Two shell tabs from File › New Shell Tab: the first, at its prompt, goes out of sight behind the second.
    private static func shellOutOfSight(project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws
        -> PaneModel
    {
        try await s.step("Press ⌘1 (Workspaces)") {
            try s.user.press("1", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .workspaces, "the mode")
        }
        var first: PaneModel?
        try await s.step("Choose File › New Shell Tab", within: .seconds(30)) {
            try s.user.choose("File", "New Shell Tab", in: window)
        } expect: {
            let pane = try s.found(project.activeTab?.focusedPane, "a focused pane")
            try s.check(pane.kind == .shell, "a shell tab in front", got: "a \(pane.kind) pane")
            try s.requireTyping(into: pane, in: window)
            // Typed before its prompt, the line may be lost.
            try s.check(
                s.app.pool.foregrounds.ofFocusedPane(in: project) == .prompt,
                "the shell at its prompt",
                got: "the shell still starting"
            )
            first = pane
        }
        let shell = try s.found(first, "the first shell")
        try await s.step("Choose File › New Shell Tab again", within: .seconds(30)) {
            try s.user.choose("File", "New Shell Tab", in: window)
        } expect: {
            let pane = try s.found(project.activeTab?.focusedPane, "a focused pane")
            try s.check(pane !== shell && pane.kind == .shell, "another shell tab in front", got: "the first")
        }
        return shell
    }

    /// The tab out of sight tells Build done twice: one notice, ×2.
    private static func joinedTwice(_ shell: PaneModel, window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("The shell out of sight tells “\(built)” with OSC 9, then with OSC 777 and its text") {
            try runBuild(["", testsDone], in: shell, s: s)
        } expect: {
            let tab = try s.found(s.app.store.appWindows.projects.first?.tab(of: shell), "the first shell's tab")
            let place = try s.found(s.app.store.appWindows.projects.first?.noticeTitle(of: tab), "where it comes from")
            let notice = try s.notice(built, saying: "\(place) · \(testsDone)", in: window)
            _ = try s.ui.label("×2", in: window, inside: notice)
        }
        await s.shot("terminal-joined", of: window)
        try await s.step("Leave it unanswered until it goes", within: .seconds(20)) {
        } expect: {
            try s.check((try? s.notice(built, in: window)) == nil, "the notice gone", got: "still there")
            try ScenarioCheckFailure.requireEqual(try missed(in: window, s: s), "1 missed", "the bell's count")
        }
    }

    /// The shell out of sight runs a command past half a minute: its end tells the command line and its time; ×
    /// closes the notice, so it does not count as missed.
    private static func longCommand(_ shell: PaneModel, window: NSWindow, s: ScenarioContext) async throws {
        var shown: NoticeView?
        try await s.step("The shell out of sight runs “\(longCommand)”", within: .seconds(60)) {
            try s.ui.terminal(of: shell).sendText(longCommand, submit: true)
        } expect: {
            let told = s.app.store.noticeCenter.stacks.values.joined().compactMap { notice -> FinishedCommand? in
                if case .command(let command) = notice.content { command } else { nil }
            }
            let command = try s.found(told.first, "the notice of the command's end")
            try s.check(command.command == longCommand, "the command line", got: command.command)
            try s.check(!command.failed && command.duration >= FinishedCommand.longRun, "a pass", got: command.title)
            let notice = try s.notice(command.title, in: window)
            _ = try s.ui.button("Go to tab", in: window, inside: notice)
            shown = notice
        }
        await s.shot("long-command", of: window)
        let notice = try s.found(shown, "the notice of the command's end")
        try await s.step("Click × of “\(longCommand) finished in …”") {
            let close = UIProbe.subtree(notice).compactMap { $0 as? ChromeButton }.first { $0.toolTip == "Dismiss" }
            try s.user.press(try s.found(close, "the notice's ×"))
        } expect: {
            let left = s.app.store.noticeCenter.stacks.values.joined().contains { notice in
                if case .command = notice.content { true } else { false }
            }
            try s.check(!left, "the notice closed", got: "still there")
            try ScenarioCheckFailure.requireEqual(try missed(in: window, s: s), "1 missed", "the bell's count")
        }
    }

    /// A command that runs just past ``FinishedCommand/longRun``.
    static let longCommand = "sleep 31"

    /// Settings › Notifications: In window off for a program in a terminal.
    private static func turnTerminalsOff(in window: NSWindow, s: ScenarioContext) async throws {
        var opened: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: window)
        } expect: {
            opened = try s.ui.settingsWindow()
        }
        let settings = try s.found(opened, "the Settings window")
        s.ui.exposeSwiftUIAccessibility()
        try await s.step("Click Notifications in the list") {
            try s.user.press(try s.ui.accessibleButton("Notifications", in: settings))
        } expect: {
            try s.ui.requireSettingsPage("Notifications", in: settings)
            try ScenarioCheckFailure.requireEqual(try terminalsSwitch(in: settings, s: s).isOn, true, "the switch")
            // ▶ plays a row's sound: Ping of An agent needs you, none of A server, which has no sound.
            let needsYou = try s.ui.accessibleButton("An agent needs you: Play", in: settings)
            try s.check(needsYou.isEnabled, "▶ of An agent needs you on", got: "off")
            let server = try s.ui.accessibleButton("A server: Play", in: settings)
            try s.check(!server.isEnabled, "▶ of A server off with no sound", got: "on")
        }
        await s.shot("settings", of: settings)
        try await s.step("Click In window of A program in a terminal") {
            try s.user.press(try terminalsSwitch(in: settings, s: s))
        } expect: {
            try ScenarioCheckFailure.requireEqual(try terminalsSwitch(in: settings, s: s).isOn, false, "the switch")
            let shown = s.app.store.settings.notifications[.terminal]
            try s.check(!shown.inWindow, "terminals off in the window", got: "still on")
        }
        try await s.step("Press ⇧⌘W (Close Window)") {
            try s.user.press("W", .command, in: settings)
        } expect: {
            try s.check(!settings.isVisible, "the Settings window closed", got: "still open")
        }
    }

    /// With In window off, the next Build done goes to the history, missed, and nothing to the window.
    private static func straightToHistory(_ shell: PaneModel, window: NSWindow, s: ScenarioContext) async throws {
        let center = s.app.store.noticeCenter
        try await s.step("The shell out of sight tells “\(built)” once more") {
            try runBuild([""], in: shell, s: s)
        } expect: {
            let row = try s.found(center.history.first, "a row in the history")
            try s.check(row.content == .terminal(title: built, body: ""), "Build done on top", got: "\(row.content)")
            try s.check(row.isMissed, "the row missed", got: "not missed")
            try ScenarioCheckFailure.requireEqual(try missed(in: window, s: s), "2 missed", "the bell's count")
            try s.check((try? s.notice(built, in: window)) == nil, "nothing in the window", got: "a notice")
        }
        try await s.step("Click the bell with 2 missed") {
            try s.user.press(try bell(in: window, s: s))
        } expect: {
            _ = try historyRow(built, in: window, s: s)
            try ScenarioCheckFailure.requireEqual(try missed(in: window, s: s), "", "the bell's count")
            try ScenarioCheckFailure.requireEqual(center.missedCount, 0, "the missed count")
        }
    }

    /// What the second Build done of a run says, with OSC 777.
    static let testsDone = "swift test · 12 s"

    /// Prints `Build done` with OSC 9, or with OSC 777 and the text it is given.
    private static let buildScriptText = #"""
        if [ -n "$1" ]; then printf '\033]777;notify;Build done;%s\007' "$1"; else printf '\033]9;Build done\007'; fi

        """#

    /// Has `shell` run the build script once for each text, an empty one for OSC 9, a little over a second apart.
    private static func runBuild(_ texts: [String], in shell: PaneModel, s: ScenarioContext) throws {
        let script = buildScript(s).path(percentEncoded: false)
        let line = texts.map { "sh '\(script)' '\($0)'" }.joined(separator: "; sleep 1.2; ")
        try s.ui.terminal(of: shell).sendText(line, submit: true)
    }

    /// The build script in the scenario's root; typed escapes would reach the shell's line editor instead.
    private static func buildScript(_ s: ScenarioContext) -> URL {
        s.root.url.appending(path: "build.sh")
    }

    /// The switch In window of A program in a terminal, whatever role SwiftUI gives it.
    private static func terminalsSwitch(in settings: NSWindow, s: ScenarioContext) throws -> AccessibleElement {
        let elements = s.ui.accessibleElements(in: settings)
        return try s.found(
            elements.first { $0.name == terminalsInWindow },
            "the switch “\(terminalsInWindow)”",
            got: elements.map { "\($0.role?.rawValue ?? "") \($0.name)" }.joined(separator: " | ")
        )
    }

    // MARK: - The bell and its history

    /// The bell in the title bar of `window`.
    static func bell(in window: NSWindow, s: ScenarioContext) throws -> ChromeButton {
        let bell = s.ui.views(in: window).compactMap { $0 as? ChromeButton }.first {
            $0.accessibilityIdentifier() == TitleBarView.bellIdentifier
        }
        return try s.found(bell, "the bell in the title bar")
    }

    /// The missed count the bell of `window` speaks, `3 missed`; empty when nothing went missed.
    static func missed(in window: NSWindow, s: ScenarioContext) throws -> String {
        try bell(in: window, s: s).accessibilityValue() as? String ?? ""
    }

    /// The rows of the open history: notices without ×.
    static func historyRows(in window: NSWindow, s: ScenarioContext) -> [NoticeView] {
        s.ui.views(in: window).compactMap { $0 as? NoticeView }.filter { notice in
            !UIProbe.subtree(notice).contains { ($0 as? ChromeButton)?.toolTip == "Dismiss" && !$0.isHidden }
        }
    }

    /// The row of the open history titled `title`.
    static func historyRow(_ title: String, in window: NSWindow, s: ScenarioContext) throws -> NoticeView {
        let rows = historyRows(in: window, s: s)
        let titled = rows.first { row in
            UIProbe.subtree(row).contains { ($0 as? NSTextField)?.stringValue == title }
        }
        return try s.found(titled, "the row “\(title)” in the history")
    }
}
#endif
