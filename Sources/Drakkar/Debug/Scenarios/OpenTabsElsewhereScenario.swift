#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

enum OpenTabsElsewhereScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarHost/Conversations/ConversationLists.swift",
            "Sources/DrakkarHost/Projects/EngineOpenTabs.swift",
            "Sources/DrakkarModel/Sessions/SessionNaming.swift",
            "Sources/DrakkarProtocol/Projects/OpenTabs.swift",
            "Sources/DrakkarState/App/OpenTabsTelling.swift",
            "Sources/DrakkarState/Sessions/ProjectStore+Sessions.swift",
            "Sources/DrakkarState/Tabs/SessionNames.swift"
        ),
        summary:
            "A second client of the app's engine is told the rows of the sidebar: as many tabs of agents, in their "
            + "order, by their titles and the second lines of their workspaces, after a rename too. A tab whose agent "
            + "exited stays there; its conversation is read elsewhere, and begun again it goes on in the same tab"
    ) { s in
        let stage = try await stage(s)
        let first = try await claudeTab(stage)
        try await told("Look at the row of the only tab", stage)
        let second = try await claudeTab(stage)
        try await told("Look at the rows of two tabs", stage)
        try await workspaceBegun(stage)
        try await titled(first, stage)
        await s.shot("told-elsewhere", of: stage.window)
        try await countedAsInTheRow(stage)
        try await goesOn(second, stage)
    }

    private struct Stage {
        let s: ScenarioContext
        let window: NSWindow
        let project: ProjectStore
        let client: HostClient

        func tabs() async throws -> OpenTabs? {
            for await delivery in client.follow([.openTabs], afterLag: .fromSnapshots) {
                guard case .snapshot(_, let snapshots) = delivery, let payload = snapshots.first?.payload,
                    payload != .null
                else { return nil }
                return try payload.decode(OpenTabs.self)
            }
            return nil
        }

        private var rows: [[String]] {
            s.ui.views(in: window)
                .filter { ($0 is WorkspaceRowView || $0 is TabRowView) && !$0.isHiddenOrHasHiddenAncestor }
                .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
                .map { row in
                    UIProbe.subtree(row).compactMap { $0 as? NSTextField }
                        .filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
                }
        }

        func requireSame() async throws {
            let places = try s.found(try await tabs(), "the open tabs told").places
            let told = places.flatMap { place in
                [[place.name] + [place.note].compactMap(\.self)]
                    + (place.tabs.count > 1 ? place.tabs.map { [$0.title] } : [])
            }
            let rows = rows
            let isSame =
                rows.count == told.count && zip(rows, told).allSatisfy { row, words in words.allSatisfy(row.contains) }
            try s.check(isSame, "the rows of the sidebar, \(rows)", got: "\(told)")
            let titles = places.flatMap(\.tabs).map(\.title)
            let strip = try s.ui.tabStrip(in: window).tabs.map { tab in
                UIProbe.subtree(tab).compactMap { ($0 as? NSTextField)?.stringValue }
            }
            try s.check(
                strip.count == titles.count && zip(strip, titles).allSatisfy { $0.contains($1) },
                "the titles of the strip, \(strip)",
                got: "\(titles)"
            )
        }
    }

    private static func stage(_ s: ScenarioContext) async throws -> Stage {
        let repo = try await s.prepare("Make shop") { try await s.disk.makeGitRepository("shop") }
        let window = try await s.openProject(repo)
        return Stage(s: s, window: window, project: try s.ui.project(at: repo), client: try await client(s))
    }

    private static func workspaceBegun(_ stage: Stage) async throws {
        let s = stage.s
        try await s.step("They begin a workspace: “Fix the cart”", within: .seconds(40)) {
            let id = try s.found(try await stage.tabs()?.places.first?.address, "the address of shop")
            guard case .main(let shop) = id else { return }
            let what = AgentBeginning.newWorkspace(project: shop)
            _ = try await stage.client.call(.agentBegin, AgentBeginParams(what: what, text: "Fix the cart"))
        } expect: {
            try await stage.requireSame()
            let places = try await stage.tabs()?.places.map(\.name) ?? []
            try ScenarioCheckFailure.requireEqual(places, [stage.project.mainName, "fix-the-cart"], "the places")
        }
    }

    private static func titled(_ first: PaneModel, _ stage: Stage) async throws {
        let s = stage.s
        try await s.prepare("The first claude titles its session") {
            let session = try s.found(first.sessionID, "its session")
            let store = s.app.store
            store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: first.agentID))
            store.handle(
                ClaudeHookEvent(
                    name: .userPromptSubmit,
                    sessionID: session,
                    agentID: first.agentID,
                    sessionTitle: "Totals",
                    prompt: "Fix the totals"
                )
            )
        }
        try await told("Look at the rows again", stage, title: "Totals")
    }

    private static func countedAsInTheRow(_ stage: Stage) async throws {
        let s = stage.s
        let workspace = try s.found(stage.project.workspaces.first, "the workspace")
        let place = try s.found(try await stage.tabs()?.places.last?.address, "its address")
        try await s.step("In the workspace a file of two lines is added to git, another is not") {
            for name in ["cart.txt", "notes.txt"] {
                try Data("one\ntwo\n".utf8).write(to: workspace.path.appending(path: name))
            }
            _ = try await s.disk.git(["add", "cart.txt"], in: workspace.path)
        } expect: {
            try s.check(workspace.additions == 2, "+2 on the row", got: "+\(workspace.additions)")
            let changes = try await HostChanges(client: stage.client).summary(of: place)
            try ScenarioCheckFailure.requireEqual(changes.added, workspace.additions, "the lines added")
            try ScenarioCheckFailure.requireEqual(changes.files, workspace.changedFiles, "the files")
        }
    }

    private static func client(_ s: ScenarioContext) async throws -> HostClient {
        let client = HostClient(
            identity: HostClient.Identity(
                build: AppBuild.build,
                client: ClientInfo(kind: .ios, id: "scenario-reader", name: "Reader"),
                requiresExactBuild: true
            )
        )
        try await s.pairAPhone()
        try await s.prepare("Somebody away from the window connects") {
            let transport = await s.app.launched.thisMac.engine.connectInMemory(as: .responder)
            let handshake = try await client.connect(over: transport)
            try s.check(handshake.capabilities.contains(.openTabs), "a host that tells the open tabs", got: "another")
        }
        return client
    }

    private static func claudeTab(_ stage: Stage) async throws -> PaneModel {
        let s = stage.s
        let shown = stage.project.activeTab?.agentPane
        var claude: PaneModel?
        try await s.step("Choose File › New Claude Tab") {
            try s.user.choose("File", "New Claude Tab", in: stage.window)
        } expect: {
            let pane = try s.runningClaude(in: stage.project)
            try s.check(pane !== shown, "a new claude", got: "the one before")
            claude = pane
        }
        return try s.found(claude, "the claude pane")
    }

    private static func told(_ step: String, _ stage: Stage, title: String? = nil) async throws {
        try await stage.s.step(step) {
        } expect: {
            try await stage.requireSame()
            guard let title else { return }
            let titles = try await stage.tabs()?.places.first?.tabs.map(\.title) ?? []
            try stage.s.check(titles.first == title, "“\(title)” first", got: "\(titles)")
        }
    }

    private static func goesOn(_ agent: PaneModel, _ stage: Stage) async throws {
        let s = stage.s
        let session = try s.found(agent.sessionID, "the session of the second claude")
        try await s.prepare("The second claude has a conversation") {
            let claude = ClaudeFolders(root: s.root.home.appending(path: "claude", directoryHint: .isDirectory))
            try WorkspaceScenario.writeTranscript(session, cwd: stage.project.project.root, in: claude)
            for name in [ClaudeHookEvent.Name.sessionStart, .userPromptSubmit, .stop] {
                s.app.store.handle(ClaudeHookEvent(name: name, sessionID: session, agentID: agent.agentID))
            }
        }
        try await s.step("Type /exit in the second claude") {
            try s.ui.terminal(of: agent).sendText("/exit", submit: true)
        } expect: {
            try await stage.requireSame()
            let told = try await stage.tabs()?.agent(agent.agentID)
            try s.check(
                told?.isRunning == false && told?.session == session,
                "the tab of an agent that is gone, with its session",
                got: "\(String(describing: told))"
            )
        }
        let place = try s.found(try await stage.tabs()?.places.first?.address, "the address of shop")
        var copy: ConversationCopy?
        try await s.step("They open its conversation") {
            for await shown in HostConversations(client: stage.client).follow(.agent(agent.agentID)).updates {
                copy = shown
                if shown.items.count == 2 { return }
            }
        } expect: {
            try ScenarioCheckFailure.requireEqual(copy?.items.count, 2, "its prompt and its answer")
        }
        let tabs = stage.project.tabs.count
        var begun: BegunAgent?
        try await s.step("They go on with it") {
            let what = AgentBeginning.session(AgentSession(agent: .claude, id: session), in: .workspace(place))
            let answer = try await stage.client.call(.agentBegin, AgentBeginParams(what: what))
            if case .begun(let agent) = answer { begun = agent }
        } expect: {
            try ScenarioCheckFailure.requireEqual(begun?.agentID, agent.agentID, "the agent of the same pane")
            try ScenarioCheckFailure.requireEqual(stage.project.tabs.count, tabs, "the tabs of shop")
            try s.check(agent.exit == nil, "an agent that runs", got: "one that exited")
            let screen = try s.ui.screen(of: agent)
            try s.check(screen.contains(FakeClaude.banner), "claude in the pane", got: s.tail(screen))
            try await stage.requireSame()
        }
    }
}
#endif
