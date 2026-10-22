import AppKit
import DrakkarCore
import DrakkarState

/// Opening a repository: its window, a claude tab that runs the stand-in claude, branch main in the
/// sidebar.
enum OpenProjectScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarTerminal/",
            "Sources/DrakkarUI/Welcome/",
            "Sources/DrakkarState/App/WelcomeStore.swift",
            "Sources/DrakkarState/App/AppStore+Welcome.swift",
            "Sources/DrakkarState/App/FoundProject.swift",
        ).adding(Scenarios.tabs),
        summary: "Open a repository: project window, a claude tab with the stand-in claude, branch main"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        await s.shot("opened", of: window)

        var claude: PaneModel?
        try await s.step("Click New claude tab") {
            try s.user.press(try s.ui.button("New claude tab", in: window))
        } expect: {
            let pane = try s.runningClaude(in: project)
            try s.requireTyping(into: pane, in: window)
            claude = pane
        }

        try await s.step("Type a prompt to claude") {
            s.user.type("hello\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: try s.found(claude, "the claude pane"))
            try s.check(screen.contains("hello"), "the prompt on screen", got: s.tail(screen))
            try s.check(screen.contains(FakeClaude.reply), "claude's answer on screen", got: s.tail(screen))
        }

        try await s.step("Look at the branch in the sidebar") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.main.branch, "main", "the branch of the main checkout")
            _ = try s.ui.label("main", in: window)
            let current = try await s.disk.git(["branch", "--show-current"], in: repo)
            try ScenarioCheckFailure.requireEqual(current, "main", "git's current branch")
        }
        await s.shot("claude-tab", of: window)
    }
}
