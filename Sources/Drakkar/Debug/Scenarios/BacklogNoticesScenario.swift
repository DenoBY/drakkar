import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The agent's changes to the backlog, told in the window: nothing while the user looks at the agent's tab, then,
/// in the Backlog, one notice for two tasks added (Show selects the last), one for a task done, and one for two
/// tasks deleted, whose Undo brings both back.
///
/// The stand-in claude makes the calls (`mcp <tool> <arguments>`): typed while its tab is in front, sent to its
/// terminal while the Backlog is.
enum BacklogNoticesScenario {
    static let firstTitle = "Git log keeps the old branch after checkout"
    static let secondTitle = "Show the Todo count on the project tab"
    static let thirdTitle = "A workspace from a GitHub issue"

    static let scenario = Scenario(
        block: .backlog,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Backlog/",
            "Sources/DrakkarState/App/AgentNotice.swift",
            "Sources/DrakkarUI/Window/AgentNoticeStack.swift",
            "Sources/DrakkarUI/Backlog/BacklogMode.swift",
        ),
        summary:
            "The agent in main adds #1 with backlog_add while its tab is in front: Task added · main · its title, closed "
            + "with ×; in Backlog ⌘3 it adds #2 "
            + "and #3: one notice Tasks added: 2 · main · both titles, Show selects #3 with its card; backlog_update "
            + "puts #3 in Done: Task done · main · its title; backlog_delete of #2 and #1: one notice Tasks deleted: "
            + "2, the rows go, Undo brings both back in their places"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeGitRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let backlog = try s.found(project.rootBacklog, "the backlog of shop")
        let pane = try await startAgent(project: project, window: window, s: s)

        let windowID = try s.found(s.app.store.window(of: project)?.id, "the window of shop")
        try await s.prepare("Drakkar is in front, its window key") {
            s.app.store.isActive = true
            s.app.store.keyWindowID = windowID
        }
        try await s.step("The agent adds a task with backlog_add while its tab is in front", within: .seconds(30)) {
            s.user.type("mcp \(BacklogMCPTools.backlogAdd) \(addition(firstTitle))\n", in: window)
        } expect: {
            try requireAnswer("Added task #1 to the top of Todo.", of: pane, s: s)
            let notice = try notice("Task added", in: window, s: s)
            _ = try s.ui.label("main · \(firstTitle)", in: window, inside: notice)
        }
        try await s.step("Click × on the notice") {
            try s.user.press(try s.noticeCloseButton(of: try s.ui.label("Task added", in: window)))
        } expect: {
            try s.check(s.ui.labels("Task added", in: window).isEmpty, "the notice gone", got: "still there")
        }

        try await s.step("Press ⌘3 (Backlog)") {
            try s.user.press("3", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .backlog, "the mode")
            _ = try BacklogScenario.row(1, in: window, s: s)
        }

        try await added(backlog: backlog, pane: pane, window: window, s: s)
        try await done(backlog: backlog, pane: pane, window: window, s: s)
        try await deleted(backlog: backlog, pane: pane, window: window, s: s)
    }

    /// File › New Claude Tab in main: the stand-in claude, running.
    private static func startAgent(project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws
        -> PaneModel
    {
        let newAgentTab = "New \(AgentKind.defaultAgent.name.capitalized) Tab"
        var agent: PaneModel?
        try await s.step("Choose File › \(newAgentTab)", within: .seconds(30)) {
            try s.user.choose("File", newAgentTab, in: window)
        } expect: {
            let pane = try s.runningClaude(in: project)
            try s.requireTyping(into: pane, in: window)
            agent = pane
        }
        return try s.found(agent, "the agent pane in main")
    }

    /// The agent adds #2 and #3: one notice for both; Show selects #3.
    private static func added(backlog: BacklogStore, pane: PaneModel, window: NSWindow, s: ScenarioContext)
        async throws
    {
        try await s.prepare("The agent adds two tasks with backlog_add") {
            try call(BacklogMCPTools.backlogAdd, addition(secondTitle), by: pane, s: s)
            try call(BacklogMCPTools.backlogAdd, addition(thirdTitle), by: pane, s: s)
        }
        try await s.step("Look at the notice", within: .seconds(30)) {
        } expect: {
            try ScenarioCheckFailure.requireEqual(backlog.tasks.map(\.number), [3, 2, 1], "the tasks")
            let notice = try notice("Tasks added: 2", in: window, s: s)
            _ = try s.ui.label("main · \(secondTitle), \(thirdTitle)", in: window, inside: notice)
            _ = try s.ui.button("Show", in: window, inside: notice)
            try s.check(s.ui.labels("Task added", in: window).isEmpty, "one notice for both", got: "Task added")
        }
        await s.shot("tasks-added", of: window)

        try await s.step("Click Show on the notice") {
            let notice = try notice("Tasks added: 2", in: window, s: s)
            try s.user.press(try s.ui.button("Show", in: window, inside: notice))
        } expect: {
            try BacklogScenario.requireSelected(3, title: thirdTitle, in: window, s: s)
            try s.check(s.ui.labels("Tasks added: 2", in: window).isEmpty, "the notice gone", got: "still there")
        }
    }

    /// The agent puts #3 in Done: `Task done`.
    private static func done(backlog: BacklogStore, pane: PaneModel, window: NSWindow, s: ScenarioContext)
        async throws
    {
        try await s.prepare("The agent puts #3 in Done with backlog_update") {
            try call(BacklogMCPTools.backlogUpdate, #"{"number":3,"status":"done"}"#, by: pane, s: s)
        }
        // The notice fades in 6 s; it is looked at once.
        var sawDone = false
        try await s.step("Look at the notice", within: .seconds(30)) {
        } expect: {
            if !sawDone {
                let notice = try notice("Task done", in: window, s: s)
                _ = try s.ui.label("main · \(thirdTitle)", in: window, inside: notice)
                _ = try s.ui.button("Show", in: window, inside: notice)
                sawDone = true
            }
            try ScenarioCheckFailure.requireEqual(backlog.task(3)?.status, .done, "the status of #3")
        }
    }

    /// The agent deletes #2 and #1: one notice; its Undo brings both back where they were.
    private static func deleted(backlog: BacklogStore, pane: PaneModel, window: NSWindow, s: ScenarioContext)
        async throws
    {
        try await s.prepare("The agent deletes #2 and #1 with backlog_delete") {
            try call(BacklogMCPTools.backlogDelete, #"{"number":2}"#, by: pane, s: s)
            try call(BacklogMCPTools.backlogDelete, #"{"number":1}"#, by: pane, s: s)
        }
        try await s.step("Look at the notice and the list", within: .seconds(30)) {
        } expect: {
            try ScenarioCheckFailure.requireEqual(backlog.tasks.map(\.number), [3], "the tasks")
            let notice = try notice("Tasks deleted: 2", in: window, s: s)
            _ = try s.ui.label("main · \(secondTitle), \(firstTitle)", in: window, inside: notice)
            _ = try s.ui.button("Undo", in: window, inside: notice)
            try s.check((try? BacklogScenario.row(2, in: window, s: s)) == nil, "#2 gone", got: "shown")
            try s.check((try? BacklogScenario.row(1, in: window, s: s)) == nil, "#1 gone", got: "shown")
        }
        await s.shot("tasks-deleted", of: window)

        try await s.step("Click Undo on the notice") {
            let notice = try notice("Tasks deleted: 2", in: window, s: s)
            try s.user.press(try s.ui.button("Undo", in: window, inside: notice))
        } expect: {
            try ScenarioCheckFailure.requireEqual(backlog.tasks.map(\.number), [3, 2, 1], "the tasks")
            _ = try BacklogScenario.row(2, in: window, s: s)
            _ = try BacklogScenario.row(1, in: window, s: s)
            try s.check(s.ui.labels("Tasks deleted: 2", in: window).isEmpty, "the notice gone", got: "still there")
        }
    }

    /// The arguments of `backlog_add` for a feature titled `title`.
    private static func addition(_ title: String) -> String {
        #"{"title":"\#(title)","label":"feature"}"#
    }

    /// Sends the stand-in claude a call of `tool`, while its terminal is off screen.
    private static func call(_ tool: String, _ arguments: String, by pane: PaneModel, s: ScenarioContext) throws {
        try s.ui.terminal(of: pane).sendText("mcp \(tool) \(arguments)", submit: true)
    }

    /// Fails unless the agent's terminal shows `answer`.
    private static func requireAnswer(_ answer: String, of pane: PaneModel, s: ScenarioContext) throws {
        let screen = try s.ui.screen(of: pane).replacingOccurrences(of: "\n", with: "")
        try s.check(screen.contains(answer), "the answer “\(answer)”", got: s.tail(screen))
    }

    /// The notice titled `title`.
    private static func notice(_ title: String, in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let label = try s.ui.label(title, in: window)
        return try s.found(
            sequence(first: label as NSView, next: \.superview).first { $0 is NoticeView },
            "the notice “\(title)”"
        )
    }
}
