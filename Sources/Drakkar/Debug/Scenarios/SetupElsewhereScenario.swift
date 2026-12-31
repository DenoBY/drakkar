#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

enum SetupElsewhereScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarHost/Projects/EngineSetups.swift",
            "Sources/DrakkarHost/Tools/WorkspaceCreations+SetupNews.swift",
            "Sources/DrakkarProtocol/Projects/WorkspaceSetup.swift",
            "Sources/DrakkarState/App/OpenTabsTelling.swift",
            "Sources/DrakkarState/App/SetupsTelling.swift",
            "Sources/DrakkarState/Project/Creation/WorkspaceCreation+Awaited.swift",
            "Sources/DrakkarState/Project/Setup/WorkspaceSetups+Held.swift",
            "Sources/DrakkarState/Project/Setup/WorkspaceSetups+Told.swift",
            "Sources/DrakkarState/Project/Tabs/ProjectTabs+NewAgents.swift"
        ),
        summary:
            "A second client of the app's engine begins a workspace whose setup fails: it is told so without the "
            + "command, among the open tabs too, and the window shows Setup failed. Run again asked there runs it; "
            + "Drakkar is closed meanwhile. "
            + "The next launch shows the strip again and tells of it, and the agent started elsewhere takes the task "
            + "it was begun with, behind the tab in front",
        launches: 2
    ) { s in
        switch s.launch {
        case 1: try await first(s)
        default: try await second(s)
        }
    }

    private static let task = "Fix the cart"
    private static let secret = "cart-secret"

    private struct Stage {
        let s: ScenarioContext
        let window: NSWindow
        let project: ProjectStore
        let client: HostClient

        func told() async throws -> [SetupOfWorkspace] {
            for await delivery in client.follow([.setups], afterLag: .fromSnapshots) {
                guard case .snapshot(_, let snapshots) = delivery, let payload = snapshots.first?.payload else {
                    return []
                }
                let encoded = String(bytes: try JSONEncoder().encode(payload), encoding: .utf8)
                let words = try s.found(encoded, "the setups told, as text")
                try s.check(!words.contains(secret), "nothing of the command", got: words)
                return try payload.decode([SetupOfWorkspace].self)
            }
            return []
        }

        func require(_ state: WorkspaceSetup.State, _ agent: WorkspaceSetup.AwaitedAgent?) async throws
            -> SetupOfWorkspace
        {
            let told = try await told()
            let setup = try s.found(told.first, "a setup told")
            try s.check(
                told.count == 1 && setup.setup.state == state && setup.setup.agent == agent,
                "\(state.rawValue), its agent \(agent?.rawValue ?? "begun")",
                got: "\(told.map(\.setup))"
            )
            return setup
        }

        private func place(of setup: SetupOfWorkspace) async throws -> OpenPlace? {
            for await delivery in client.follow([.openTabs], afterLag: .fromSnapshots) {
                guard case .snapshot(_, let snapshots) = delivery, let payload = snapshots.first?.payload else {
                    return nil
                }
                return try payload.decode(OpenTabs?.self)?.places.first { $0.address == setup.address }
            }
            return nil
        }

        func requireHeld() async throws {
            let setup = try await require(.failed, .held)
            let place = try s.found(try await place(of: setup), "its place among the open tabs")
            try s.check(place.tabs.isEmpty && place.note == "setup failed", "setup failed, no tab", got: "\(place)")
            _ = try s.ui.label("Setup failed", in: window)
            let workspace = try s.found(project.workspaces.first, "the workspace")
            try s.check(
                !project.tabs(for: workspace).contains { $0.agentPane != nil },
                "no agent there",
                got: "an agent"
            )
        }

        func act(_ action: WorkspaceSetup.Action) async throws {
            let address = try s.found(try await told().first?.address, "the workspace told")
            try await HostProjects(client: client).act(action, onSetupOf: address)
        }
    }

    private static func stage(_ s: ScenarioContext, _ window: NSWindow, _ repo: URL) async throws -> Stage {
        let client = HostClient(
            identity: HostClient.Identity(
                build: AppBuild.build,
                client: ClientInfo(kind: .ios, id: "scenario-waiter", name: "Waiter"),
                requiresExactBuild: true
            )
        )
        try await s.pairAPhone()
        try await s.prepare("Somebody away from the window connects") {
            let transport = await s.app.launched.thisMac.engine.connectInMemory(as: .responder)
            let handshake = try await client.connect(over: transport)
            try s.check(handshake.capabilities.contains(.workspaceSetups), "a host that tells setups", got: "another")
        }
        return Stage(s: s, window: window, project: try s.ui.project(at: repo), client: client)
    }

    private static func slow(_ s: ScenarioContext) -> URL { s.root.url.appending(path: "slow") }

    // MARK: - First launch

    private static func first(_ s: ScenarioContext) async throws {
        let repo = try await s.prepare("Make shop") { try await s.disk.makeGitRepository("shop") }
        let stage = try await stage(s, try await s.openProject(repo), repo)
        let project = stage.project
        try await s.prepare("shop's setup fails, or never ends") {
            let wait = "test -e '\(slow(s).path(percentEncoded: false))' && sleep 600"
            let shown = project.settings.snapshot()
            let isSaved = project.settings.saveWorkspaceSettings(
                setup: "\(wait); echo \(secret); exit 7",
                teardown: nil,
                copy: shown.copy,
                shown: shown
            )
            try s.check(isSaved, "the setup saved", got: "refused")
            project.settings.markWorkspaceSetupAnswered()
        }
        try await s.step("They begin a workspace: “\(task)”", within: .seconds(40)) {
            let projects = try await HostProjects(client: stage.client).list().projects
            let id = try s.found(projects.first { MultiRepoScenario.same($0.path, repo) }?.id, "the id of shop")
            let what = AgentBeginning.newWorkspace(project: id)
            _ = try await stage.client.call(.agentBegin, AgentBeginParams(what: what, text: task))
        } expect: {
            let told = try await stage.require(.failed, .held)
            try ScenarioCheckFailure.requireEqual(told.setup.reason, "It exited with code 7.", "why")
        }
        try await s.step("Click the workspace's row") {
            let name = try s.found(project.workspaces.first?.name, "the workspace")
            try s.user.press(try s.ui.workspaceRow(name, in: stage.window))
        } expect: {
            try await stage.requireHeld()
        }
        await s.shot("failed-elsewhere", of: stage.window)
        try await s.step("They run the setup again; now it never ends", within: .seconds(30)) {
            try Data().write(to: slow(s))
            try await stage.act(.runAgain)
        } expect: {
            let told = try await stage.require(.running, .comes)
            try s.check(told.setup.actions == [.stop], "Stop offered", got: "\(told.setup.actions)")
        }
        try await s.quitForNextLaunch(from: stage.window)
    }

    // MARK: - Second launch

    private static func second(_ s: ScenarioContext) async throws {
        let repo = s.disk.repos.appending(path: "shop", directoryHint: .isDirectory)
        var opened: NSWindow?
        try await s.step("Look at the window Drakkar opens") {
        } expect: {
            opened = try s.ui.projectWindow(of: repo)
            _ = try s.ui.label("Setup failed", in: try s.found(opened, "the window"))
        }
        let stage = try await stage(s, try s.found(opened, "the window"), repo)
        try await s.step("They look at the setup again") {
        } expect: {
            try await stage.requireHeld()
        }
        await s.shot("held-after-relaunch", of: stage.window)
        try await s.step("Right-click the row of main") {
            try s.user.rightClick(try s.ui.workspaceRow(stage.project.mainName, in: stage.window))
        } expect: {
            _ = try s.ui.menuItem("Open tab", in: stage.window)
        }
        try await s.step("Click Open tab", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Open tab", in: stage.window))
        } expect: {
            let tab = try s.found(stage.project.activeTab, "a tab in front")
            try s.check(stage.project.workspace(of: tab).isMain, "a tab of main", got: tab.workspacePath.path())
        }
        let front = stage.project.activeTab?.id
        try await s.step("They start the agent without the setup", within: .seconds(40)) {
            try await stage.act(.startAgent)
        } expect: {
            _ = try await stage.require(.failed, nil)
            let workspace = try s.found(stage.project.workspaces.first, "the workspace")
            let pane = try s.found(stage.project.tabs(for: workspace).first?.agentPane, "its agent")
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains(FakeClaude.banner), "claude running", got: s.tail(screen))
            let command = pane.command?.command ?? ""
            try s.check(command.contains(task), "the task it was begun with", got: command)
            try s.check(stage.project.activeTab?.id == front, "the tab in front as it was", got: "another")
        }
    }
}
#endif
