import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// An agent's finish or failure in a tab out of sight rings the status dot of its row and of the project
/// tab, and the notice says where it came from (`AppDialogs.dc.html`, "Точка „не видели“").
///
/// The stand-in claude sends no hooks: its agents' events are sent as the hook server hands them over.
enum UnseenRingScenario {
    static let scenario = Scenario(
        summary:
            "Two claude tabs in main: one finishing out of sight rings its row and the project tab, × keeps the ring, "
            + "opening the tab takes it off; a failure gives Failed · rate limit, Go to tab takes its ring off"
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
        let first = try s.found(project.tab(of: claudes[0]), "the first claude tab")
        let second = try s.found(project.tab(of: claudes[1]), "the second claude tab")

        try await s.prepare("The user looks at the window: a scenario's app never becomes active by itself") {
            s.app.store.isActive = true
            s.app.store.keyWindowID = s.app.store.window(of: project)?.id
        }
        try await s.prepare("The claude of tab 1 works, then stops (UserPromptSubmit, Stop)") {
            send([.userPromptSubmit, .stop], to: claudes[0], s: s)
        }
        try await s.step("Look at the notice, the tab row and the project tab") {
        } expect: {
            let notice = try s.ui.label("backend · main · tab 1", in: window)
            _ = try s.ui.label("Finished", in: window, inside: notice.superview)
            try ScenarioCheckFailure.requireEqual(
                project.unseenEvent(of: first),
                AgentStatus.done,
                "the event of tab 1"
            )
            try ScenarioCheckFailure.requireEqual(project.unseenEvent, AgentStatus.done, "the event of the project tab")
            try requireRings(2, in: window, s: s)
        }
        await s.shot("finished-unseen", of: window)

        try await s.step("Click × on the notice") {
            let notice = try s.ui.label("backend · main · tab 1", in: window)
            try s.user.press(try closeButton(of: notice, in: window, s: s))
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
            send([.userPromptSubmit, .stopFailure], to: claudes[1], s: s)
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
    }

    /// Sends the hook events `names` from the claude of `pane`, as the hook server hands them over.
    @MainActor
    private static func send(_ names: [HookEvent.Name], to pane: PaneModel, s: ScenarioContext) {
        for name in names {
            let error = name == .stopFailure ? "rate_limit" : nil
            s.app.store.handle(
                HookEvent(name: name, sessionID: pane.sessionID ?? "session", agentID: pane.agentID, error: error)
            )
        }
    }

    /// Fails unless `count` status dots on screen in `window` wear the unseen ring.
    @MainActor
    static func requireRings(_ count: Int, in window: NSWindow, s: ScenarioContext) throws {
        let ringed = s.ui.views(in: window).compactMap { $0 as? StatusDotView }
            .filter { $0.showsUnseenRing && !$0.isHiddenOrHasHiddenAncestor }
        try ScenarioCheckFailure.requireEqual(ringed.count, count, "ringed status dots")
    }

    /// The × of the notice whose title is `title`.
    @MainActor
    private static func closeButton(of title: NSTextField, in window: NSWindow, s: ScenarioContext) throws
        -> ChromeButton
    {
        let notice = try s.found(
            sequence(first: title as NSView, next: \.superview).first { $0 is NoticeView },
            "the notice of “\(title.stringValue)”"
        )
        return try s.found(
            UIProbe.subtree(notice).compactMap { $0 as? ChromeButton }.first { $0.toolTip == "Dismiss" },
            "the × of the notice"
        )
    }
}
