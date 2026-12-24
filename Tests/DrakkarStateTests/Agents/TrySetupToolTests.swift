import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// `try_workspace_setup` on temporary repositories: a trial workspace made without an agent, its setup run and
/// the workspace deleted as Delete does; a second call while one runs waits for it.
@Suite("try_workspace_setup", .serialized, .hangGuard)
@MainActor
struct TrySetupToolTests {
    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let tools: DrakkarTools
        /// The pane of the agent in the main checkout.
        let agent: String

        func trial(_ arguments: [String: JSONValue] = [:]) async -> MCPToolResult {
            await tools.call(tool: WorkspaceSettingsMCPTools.tryWorkspaceSetup, arguments: arguments, agentID: agent)
        }

        /// Has a trial that outlasts this long answer that it still runs.
        func answerWithin(_ limit: Duration) async throws {
            try await #require(disk.played.engine.withLock { $0 }).setSetupAnswerLimit(limit)
        }
    }

    /// The repository `repo`, or the folder `ivroshe` of `api`, `web` and `docs`, opened with a shell pane in
    /// its main checkout standing for its agent.
    private func fixture(folder: Bool = false) async throws -> Fixture {
        // This Mac's host keeps the preferences and the last runs, as the app's does: it decides the trial by them.
        let disk = try await DiskWorkspaces(
            repositories: folder ? ["ivroshe/api", "ivroshe/web", "ivroshe/docs"] : ["repo"],
            hostPreferences: true,
            hostRunLog: true
        )
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(folder ? disk.repo("ivroshe") : disk.repo())
        let pane = try #require(
            project.tabState.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first
        )
        let fixture = Fixture(disk: disk, project: project, tools: DrakkarTools(app: disk.app), agent: pane.agentID)
        try await fixture.answerWithin(Self.outcomeLimit)
        return fixture
    }

    private func setUp(_ store: ProjectStore, setup: String) {
        store.updatePreferences { entry in
            entry.setupCommand = setup
            entry.workspaceSetupAnswered = true
        }
    }

    /// A setup that prints `output` once the file `release` exists: it outlasts the answer limit however loaded
    /// the machine is, and ends only when the test lets it.
    private static func held(_ output: String, until release: URL) -> String {
        "until [ -e '\(release.path(percentEncoded: false))' ]; do sleep 0.05; done; echo \(output)"
    }

    /// The answer limit of a call that waits for a trial's outcome: the trial makes and deletes its worktree with
    /// git, which under load outlasts a minute; a hang is the hang guard's to catch.
    private static let outcomeLimit = Duration.seconds(3600)

    private func json(_ result: MCPToolResult) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8))
    }

    @Test("A trial runs the setup in setup-trial-1 without an agent and deletes it; a second trial is made again")
    func trialsInARow() async throws {
        let fixture = try await fixture()
        setUp(fixture.project, setup: #"echo "trial $DRAKKAR_WORKSPACE_KEY""#)
        let tabs = fixture.project.tabs.count

        let first = await fixture.trial()
        #expect(!first.isError, "\(first.text)")
        let answer = try json(first)
        #expect(answer["workspace"] == "setup-trial-1")
        #expect(answer["setup"]?["result"] == "succeeded")
        #expect(answer["setup"]?["output"]?.stringValue?.hasPrefix("trial ") == true)
        #expect(answer["deleted"]?.stringValue?.hasPrefix("Deleted setup-trial-1") == true, "\(first.text)")
        #expect(fixture.project.creations.pending.isEmpty)
        #expect(answer["deleted"]?.stringValue?.contains("Its teardown runs when the trash is emptied") == true)
        #expect(fixture.project.workspaces.isEmpty)
        #expect(fixture.project.tabs.count == tabs)

        let second = await fixture.trial()
        #expect(!second.isError, "\(second.text)")
        let again = try json(second)
        #expect(again["workspace"]?.stringValue?.hasPrefix("setup-trial-") == true)
        #expect(again["setup"]?["result"] == "succeeded")
        #expect(again["deleted"]?.stringValue?.hasPrefix("Deleted setup-trial-") == true)
        #expect(fixture.project.workspaces.isEmpty)
        #expect(fixture.project.tabs.count == tabs)
    }

    @Test("A removal waiting for Allow refuses nothing: the trial runs the setup that still runs")
    func removalWaitingRuns() async throws {
        let fixture = try await fixture()
        setUp(fixture.project, setup: "echo mine")
        fixture.project.updatePreferences { $0.ask([.setup: nil]) }
        let trial = await fixture.trial()
        #expect(!trial.isError, "\(trial.text)")
        #expect(try json(trial)["setup"]?["output"]?.stringValue?.hasPrefix("mine") == true)
    }

    @Test("Commands waiting for the user's Allow are refused, and nothing is made")
    func refusedWithoutAllow() async throws {
        let fixture = try await fixture()
        let saved = await fixture.tools.call(
            tool: WorkspaceSettingsMCPTools.saveWorkspaceSettings,
            arguments: ["setup": "echo agent"],
            agentID: fixture.agent
        )
        #expect(!saved.isError, "\(saved.text)")
        let trial = await fixture.trial()
        #expect(trial.isError)
        #expect(
            trial.text
                == "Not tried: the setup you, the agent, saved for repo waits for the user's Allow in Workspace "
                + "settings; "
                + "nothing runs until then. Tell the user."
        )
        #expect(fixture.project.workspaces.isEmpty && fixture.project.creations.pending.isEmpty)

        // With a setup of the user's own the trial would try that one, not the agent's.
        fixture.project.updatePreferences { $0.setupCommand = "echo mine" }
        let old = await fixture.trial()
        #expect(old.isError && old.text.contains("until then this would run the old commands"), "\(old.text)")
        #expect(fixture.project.workspaces.isEmpty)

        let none = try await self.fixture()
        let nothing = await none.trial()
        #expect(nothing.isError && nothing.text.hasPrefix("repo has no setup command"), "\(nothing.text)")
    }

    @Test("A script changed since the Allow is refused naming it and both places the user allows it")
    func refusedAfterScriptChanged() async throws {
        let fixture = try await fixture()
        let repo = fixture.disk.repo()
        try fixture.disk.write(".drakkar/workspace/setup.sh", "echo one\n", in: repo)
        await fixture.project.settings.reload()
        let saved = await fixture.tools.call(
            tool: WorkspaceSettingsMCPTools.saveWorkspaceSettings,
            arguments: ["setup": "sh .drakkar/workspace/setup.sh"],
            agentID: fixture.agent
        )
        #expect(!saved.isError, "\(saved.text)")
        #expect(await fixture.project.settings.answerAllow(try #require(fixture.project.settings.snapshot().asked)))
        #expect(fixture.project.settings.snapshot().runsWithoutAsking)

        try fixture.disk.write(".drakkar/workspace/setup.sh", "echo two\n", in: repo)
        await fixture.project.settings.reload()
        let settings = fixture.project.settings.snapshot()
        #expect(settings.pending == nil && !settings.runsWithoutAsking)
        let trial = await fixture.trial()
        #expect(trial.isError)
        #expect(trial.text.contains(".drakkar/workspace/setup.sh changed since the user allowed them"), "\(trial.text)")
        #expect(trial.text.contains("the user's Allow in Workspace settings or Run this setup?"), "\(trial.text)")
        #expect(!trial.text.contains("waits for the user's Allow"), "\(trial.text)")
        #expect(fixture.project.workspaces.isEmpty && fixture.project.creations.pending.isEmpty)
    }

    @Test("A name taken by a branch that is no trial is left alone: the trial takes the next one")
    func takenNameLeftAlone() async throws {
        let fixture = try await fixture()
        setUp(fixture.project, setup: "echo ok")
        try await fixture.disk.git("branch", "test/setup-trial-1", in: fixture.disk.repo())
        let result = await fixture.trial()
        #expect(!result.isError, "\(result.text)")
        #expect(try json(result)["workspace"] == "setup-trial-2")
        #expect(try await fixture.disk.git("branch", "--list", "test/setup-trial-1", in: fixture.disk.repo()) != "")
    }

    @Test("A trial longer than the answer may wait goes on; the next call finds it, starts none and gets its outcome")
    func stillRunning() async throws {
        let fixture = try await fixture()
        try await fixture.answerWithin(.milliseconds(300))
        let release = fixture.disk.base.appending(path: "release-slow")
        setUp(fixture.project, setup: Self.held("slow", until: release))

        let first = await fixture.trial()
        #expect(!first.isError)
        #expect(first.text.hasPrefix("The trial still runs after 0 s: call try_workspace_setup again"))
        // It is still being made while its setup runs; under load the answer comes before git named the trial.
        #expect(await eventually { fixture.project.creations.pending.count == 1 })

        try Data().write(to: release)
        try await fixture.answerWithin(Self.outcomeLimit)
        let second = await fixture.trial()
        #expect(!second.isError, "\(second.text)")
        let answer = try json(second)
        #expect(answer["workspace"] == "setup-trial-1")
        #expect(answer["setup"]?["output"] == "slow")
        // The window that made it shows its Delete as the host answers it, a moment after this call may be told.
        #expect(await eventually { fixture.project.workspaces.isEmpty })
    }

    @Test("In a folder of several the trial takes every project with a setup, or the one named, and deletes it whole")
    func folderTrial() async throws {
        let fixture = try await fixture(folder: true)
        for name in ["api", "web"] {
            setUp(try #require(fixture.project.members.first { $0.project.name == name }), setup: "echo $PORT")
        }
        let all = await fixture.trial()
        #expect(!all.isError, "\(all.text)")
        let answer = try json(all)
        #expect(answer["workspace"] == "setup-trial-1")
        #expect(answer["projects"]?.arrayValue?.map { $0["project"] } == ["api", "web"])
        #expect(answer["projects"]?.arrayValue?.map { $0["setup"]?["result"] } == ["succeeded", "succeeded"])
        #expect(answer["deleted"]?.stringValue?.hasPrefix("Deleted setup-trial-1") == true, "\(all.text)")
        #expect(fixture.disk.app.workspaceGroups.all.isEmpty)

        let one = await fixture.trial(["project": "web"])
        #expect(!one.isError, "\(one.text)")
        #expect(try json(one)["projects"]?.arrayValue?.map { $0["project"] } == ["web"])

        let bare = await fixture.trial(["project": "docs"])
        #expect(bare.isError && bare.text.hasPrefix("docs has no setup command"), "\(bare.text)")
        let unknown = await fixture.trial(["project": "shop"])
        #expect(unknown.text == "shop is not a project of ivroshe: its projects are api, docs and web.")
    }

    @Test(
        "A trial of one project running, a call for another gets its outcome with a line that its project was not tried"
    )
    func otherProjectNotTried() async throws {
        let fixture = try await fixture(folder: true)
        try await fixture.answerWithin(.milliseconds(300))
        let release = fixture.disk.base.appending(path: "release-api")
        let api = try #require(fixture.project.members.first { $0.project.name == "api" })
        setUp(api, setup: Self.held("api", until: release))
        setUp(try #require(fixture.project.members.first { $0.project.name == "web" }), setup: "echo web")
        let first = await fixture.trial(["project": "api"])
        #expect(first.text.hasPrefix("The trial still runs"), "\(first.text)")

        try Data().write(to: release)
        try await fixture.answerWithin(Self.outcomeLimit)
        let other = await fixture.trial(["project": "web"])
        #expect(!other.isError, "\(other.text)")
        let lines = other.text.split(separator: "\n", maxSplits: 1).map(String.init)
        let answer = try JSONDecoder().decode(JSONValue.self, from: Data(lines[0].utf8))
        #expect(answer["projects"]?.arrayValue?.map { $0["project"] } == ["api"])
        #expect(
            lines.last
                == "That trial, started by an earlier call, tries api: web was not tried. Call try_workspace_setup with "
                + "project web again for its own trial."
        )

        let own = await fixture.trial(["project": "web"])
        #expect(!own.isError, "\(own.text)")
        #expect(try json(own)["projects"]?.arrayValue?.map { $0["project"] } == ["web"])
    }

    @Test("An agent in a folder that is no listed workspace, as an agent's copy, is refused and nothing is made")
    func unlistedCallerRefused() async throws {
        let fixture = try await fixture()
        setUp(fixture.project, setup: "echo ok")
        let elsewhere = fixture.disk.base.appending(path: "elsewhere", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let tab = fixture.project.tabState.addTab(in: elsewhere, kind: .shell, start: nil)
        let agent = try #require(tab.orderedPanes.first).agentID

        let result = await fixture.tools.call(
            tool: WorkspaceSettingsMCPTools.tryWorkspaceSetup,
            arguments: [:],
            agentID: agent
        )
        #expect(result.isError, "\(result.text)")
        #expect(result.text.hasSuffix("(an agent's copy or another worktree): it cannot try a workspace's setup."))
        #expect(fixture.project.workspaces.isEmpty && fixture.project.creations.pending.isEmpty)
    }
}
