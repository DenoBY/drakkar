#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// ⌘Q while two claude tabs work on your branch and two background tasks run: Drakkar asks first, listing the place
/// and under it the tasks with what quitting does to each, and Cancel keeps the app, both agents and the tasks.
///
/// Quit itself is not run: the scenario runs inside the app's own process, which the quit ends before the
/// report is written, and a second launch (`second-launch`) is a process the scenario cannot drive.
enum QuitBusyScenario {
    static let question = "Quit Drakkar?"

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Dialogs/BusyAgentsDialog.swift",
            "Sources/DrakkarState/App/AppStore+Welcome.swift",
            "Sources/DrakkarState/App/ActivityCenter.swift",
            "Sources/DrakkarState/App/QuitConfirmation.swift",
            "Sources/DrakkarUI/Components/Dialog.swift",
        ).adding(Scenarios.tabs),
        summary:
            "⌘Q with two claude tabs busy on your branch and two background tasks: “Quit Drakkar?” fits and lists "
            + "the place once under the project's header, 2 agents, needs you, then the tasks with starts over and "
            + "catches up on launch; Cancel keeps the app, both agents and the tasks running"
    ) { s in
        let tabs = try await twoClaudeTabs(in: "shop", s: s)
        let (repo, window, project, claudes) = (tabs.repo, tabs.window, tabs.project, tabs.claudes)
        try await s.prepare("The user gives both claudes a task; the second asks to run Bash") {
            for pane in claudes {
                s.app.store.handle(
                    ClaudeHookEvent(
                        name: .userPromptSubmit,
                        sessionID: pane.sessionID ?? "session",
                        agentID: pane.agentID
                    )
                )
            }
            s.app.store.handle(
                ClaudeHookEvent(
                    name: .permissionRequest,
                    sessionID: claudes[1].sessionID ?? "session",
                    agentID: claudes[1].agentID,
                    toolName: "Bash"
                )
            )
        }

        var tasks: [ActivityHandle] = []
        try await s.prepare("Add to HardBox at 42% and a sync of docs/ to HardBox run in the background") {
            let center = s.app.store.activities
            tasks = [
                center.begin(
                    "Adding \(repo.lastPathComponent) to HardBox",
                    on: .server("HardBox"),
                    place: repo.lastPathComponent,
                    progress: .share(0.42),
                    by: .user,
                    afterQuit: .startsOver
                ),
                center.begin(
                    "Syncing docs/ to HardBox",
                    on: .server("HardBox"),
                    place: repo.lastPathComponent,
                    by: .automatic,
                    afterQuit: .catchesUpOnLaunch
                ),
            ]
        }
        try await s.step("Look at the right corner of the status bar") {
        } expect: {
            _ = try s.ui.label("2 tasks", in: window, inside: try s.ui.activityCorner(in: window))
        }

        try await pressQuit("Press ⌘Q", in: window, s: s) {
            let dialog = try s.ui.requireDialog(question, in: window)
            _ = try s.ui.label(
                "2 agents are still working or waiting for you. 2 tasks are still running. Quitting stops them; "
                    + "their sessions can be resumed later.",
                in: window,
                inside: dialog
            )
            for text in ["Adding \(repo.lastPathComponent) to HardBox", "42%", "starts over"] {
                _ = try s.ui.label(text, in: window, inside: dialog)
            }
            for text in ["Syncing docs/ to HardBox", "catches up on launch"] {
                _ = try s.ui.label(text, in: window, inside: dialog)
            }
            let place = try s.ui.label(project.mainName, in: window, inside: dialog)
            let task = try s.ui.label("Syncing docs/ to HardBox", in: window, inside: dialog)
            try s.check(
                // Window coordinates grow upward.
                place.convert(place.bounds, to: nil).minY > task.convert(task.bounds, to: nil).maxY,
                "the tasks under the agents",
                got: "above them"
            )
            // Both tabs run on your branch: one row for the place, its most important status.
            _ = try s.ui.label(project.mainName, in: window, inside: dialog)
            _ = try s.ui.label("your branch", in: window, inside: dialog)
            _ = try s.ui.label("2 agents", in: window, inside: dialog)
            _ = try s.ui.label("needs you", in: window, inside: dialog)
            // One project still names it: a lone `main` does not say whose it is.
            let header = try s.ui.label(repo.lastPathComponent.uppercased(), in: window, inside: dialog)
            try s.check(
                header.convert(header.bounds, to: nil).minY > place.convert(place.bounds, to: nil).maxY,
                "the project header over its place",
                got: "under it"
            )
            _ = try s.ui.button("Quit", in: window, inside: dialog)
        }
        await s.shot("quit-question", of: window)

        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(question, in: window) == nil, "the question closed", got: "still open")
            try s.check(window.isVisible, "the window still open", got: "closed")
            for pane in claudes {
                try s.check(pane.exit == nil, "both claudes running", got: "one ended")
                try s.check(pane.displayStatus.isBusy, "both still busy", got: "\(pane.displayStatus)")
            }
            try ScenarioCheckFailure.requireEqual(s.app.store.busyPlaces.map(\.agents), [2], "busy agents by place")
            try ScenarioCheckFailure.requireEqual(s.app.store.activities.running.count, 2, "the tasks still running")
        }
        try await s.prepare("The tasks end") {
            for task in tasks { task.end() }
        }

        try await s.step("Type to the claude of the second tab: it answers") {
            s.user.type("still there?\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: claudes[1])
            try s.check(screen.contains(FakeClaude.reply), "“\(FakeClaude.reply)” in its pane", got: s.tail(screen))
        }
    }

    /// An open repository with two claude tabs.
    struct TwoClaudeTabs {
        let repo: URL
        let window: NSWindow
        let project: ProjectStore
        let claudes: [PaneModel]
    }

    /// Makes the repository `name`, opens it and starts two claude tabs in it.
    static func twoClaudeTabs(in name: String, s: ScenarioContext) async throws -> TwoClaudeTabs {
        let repo = try await s.prepare("Make the repository \(name) on main") {
            try await s.disk.makeGitRepository(name)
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
        return TwoClaudeTabs(repo: repo, window: window, project: project, claudes: claudes)
    }

    /// Presses ⌘Q in the step `title`, then waits for `expect`.
    ///
    /// The quit waits in AppKit's terminate, in a run loop of its own, until the question is answered. The
    /// press goes from the run loop, not the main queue: a main queue block waiting there would hold back
    /// the rest of the scenario, which answers it.
    static func pressQuit(
        _ title: String,
        in window: NSWindow,
        s: ScenarioContext,
        fromMenu: Bool = false,
        within limit: Duration = ScenarioContext.stepLimit,
        expect: () async throws -> Void
    ) async throws {
        var pressed: (any Error)?
        try await s.step(title, within: limit) {
            RunLoop.main.perform(inModes: [.default]) {
                MainActor.assumeIsolated {
                    do {
                        if fromMenu {
                            try s.user.choose("Drakkar", "Quit Drakkar", in: window)
                        } else {
                            try s.user.press("q", .command, in: window)
                        }
                    } catch { pressed = error }
                }
            }
        } expect: {
            if let pressed { throw pressed }
            try await expect()
        }
    }
}
#endif
