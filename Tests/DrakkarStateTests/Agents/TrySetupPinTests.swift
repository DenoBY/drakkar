import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The exact answers of `try_workspace_setup` to the agents of this Mac: the refusals of its arguments, of the caller
/// and of the commands, a trial whose setup passed or failed, a trial of a workspace of several repositories, a call
/// that joins a running trial, a trial that outlasts the answer, and what the trial's Delete shows.
@Suite("Try setup answers", .serialized, .hangGuard)
@MainActor
struct TrySetupPinTests {
    private struct Fixture {
        let disk: DiskWorkspaces
        let project: ProjectStore
        let tools: DrakkarTools
        /// The pane of the agent in the main checkout.
        let agent: String

        func trial(_ arguments: [String: JSONValue] = [:], agent: String? = nil) async -> MCPToolResult {
            await tools.call(
                tool: WorkspaceSettingsMCPTools.tryWorkspaceSetup,
                arguments: arguments,
                agentID: agent ?? self.agent
            )
        }

        /// The pane of a shell tab opened in `folder`.
        func agent(in folder: URL) throws -> String {
            try #require(project.tabState.addTab(in: folder, kind: .shell, start: nil).orderedPanes.first).agentID
        }

        /// Has a trial that outlasts this long answer that it still runs.
        func answerWithin(_ limit: Duration) async throws {
            try await #require(disk.played.engine.withLock { $0 }).setSetupAnswerLimit(limit)
        }

        func member(_ name: String) throws -> ProjectStore {
            try #require(project.members.first { $0.project.name == name })
        }
    }

    /// The answer limit of a call that waits for a trial's outcome: the trial makes and deletes its worktree with
    /// git, which under load outlasts a minute; a hang is the hang guard's to catch.
    private static let outcomeLimit = Duration.seconds(3600)

    private static let undoLongerThanTheMacSleeps = Duration.seconds(86_400)

    private func fixture(
        repositories: [String] = ["repo"],
        folder: String = "repo",
        prepare: (DiskWorkspaces) async throws -> Void = { _ in }
    ) async throws -> Fixture {
        let disk = try await DiskWorkspaces(
            repositories: repositories,
            gitThroughHost: true,
            hostPreferences: true,
            hostRunLog: true
        )
        try await prepare(disk)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo(folder))
        let pane = try #require(
            project.tabState.addTab(in: project.main.path, kind: .shell, start: nil).orderedPanes.first
        )
        let fixture = Fixture(disk: disk, project: project, tools: DrakkarTools(app: disk.app), agent: pane.agentID)
        try await fixture.answerWithin(Self.outcomeLimit)
        disk.app.trashUndoWindow = Self.undoLongerThanTheMacSleeps
        return fixture
    }

    /// The folder `ivroshe` of `api`, `web` and `docs`, a repository itself with `rootIsRepository`.
    private func folderFixture(rootIsRepository: Bool = false) async throws -> Fixture {
        let projects = ["ivroshe/api", "ivroshe/web", "ivroshe/docs"]
        return try await fixture(
            repositories: (rootIsRepository ? ["ivroshe"] : []) + projects,
            folder: "ivroshe"
        ) { disk in
            guard rootIsRepository else { return }
            try disk.write(".gitignore", "api/\nweb/\ndocs/\n", in: disk.repo("ivroshe"))
            _ = try await disk.commitAll("Ignore the projects", in: disk.repo("ivroshe"))
        }
    }

    private static func allow(_ store: ProjectStore, setup: String?) {
        store.updatePreferences { entry in
            entry.setupCommand = setup
            entry.workspaceSetupAnswered = true
        }
    }

    /// A setup that prints `output` once the file `release` exists: it outlasts the answer limit however loaded the
    /// machine is, and ends only when the test lets it.
    private static func held(_ output: String, until release: URL) -> String {
        "until [ -e '\(release.path(percentEncoded: false))' ]; do sleep 0.05; done; echo \(output)"
    }

    /// Expects exactly the error `text`.
    private func refusal(_ result: MCPToolResult, _ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(result.isError, "\(result.text)", sourceLocation: sourceLocation)
        #expect(result.text == text, sourceLocation: sourceLocation)
    }

    /// Expects exactly `text`, no error, with each run's start and duration as `…`.
    private func pin(_ result: MCPToolResult, _ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!result.isError, "\(result.text)", sourceLocation: sourceLocation)
        #expect(Self.timeless(result.text) == text, sourceLocation: sourceLocation)
    }

    /// `text` with each run's start and duration as `…`, which differ from run to run.
    private static func timeless(_ text: String) -> String {
        text.replacing(/"started":"[^"]*"/, with: #""started":"…""#)
            .replacing(/"duration_seconds":[0-9.]+/, with: #""duration_seconds":"…""#)
    }

    /// The line of an answer's `deleted` for the trial `name` of one repository the Delete took.
    private static func deleted(_ name: String) -> String {
        "Deleted \(name) with its branch; the user can undo it in Drakkar for 2 minutes. Its teardown runs when the "
            + "trash is emptied, a couple of minutes from now: workspace_settings then shows it as the last teardown "
            + "of a deleted workspace."
    }

    /// Expects the Delete notice of the trial `name`, with Undo while the trash holds what it took, and nothing of
    /// the trial left in the window; the notice of a trial that outlasted its call may come just after the answer.
    private func expectDeleted(
        _ name: String,
        in fixture: Fixture,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let project = fixture.project
        let review = try #require(project.review, sourceLocation: sourceLocation)
        let shown = {
            guard case .deleted? = review.notice else { return false }
            return true
        }
        #expect(await eventually(shown), sourceLocation: sourceLocation)
        guard case .deleted(let title, let detail, let teardownFailed, _, let undo)? = review.notice else {
            Issue.record("No Delete notice: \(String(describing: review.notice))", sourceLocation: sourceLocation)
            return
        }
        #expect(title == "\(name) deleted", sourceLocation: sourceLocation)
        #expect(detail.isEmpty && !teardownFailed, sourceLocation: sourceLocation)
        let batch = try #require(undo, sourceLocation: sourceLocation)
        #expect(batch.name == name, sourceLocation: sourceLocation)
        #expect(fixture.disk.app.workspaceTrash.trash.holds(batch.batch), sourceLocation: sourceLocation)
        #expect(project.workspaces.isEmpty && project.creations.pending.isEmpty, sourceLocation: sourceLocation)
    }

    // MARK: - Refusals

    @Test("The refusals of the arguments and of a caller in no listed workspace")
    func arguments() async throws {
        let fixture = try await fixture()
        Self.allow(fixture.project, setup: "echo ok")
        refusal(
            await fixture.trial(["fast": true]),
            "`fast` is not an argument: try_workspace_setup takes only project."
        )
        refusal(
            await fixture.trial(["project": 3]),
            "`project` must be a string: a project's name, as workspace_info lists it."
        )
        refusal(
            await fixture.trial(["project": "shop"]),
            "`project` is only for a folder of several repositories; repo is one repository: leave it out."
        )
        let elsewhere = fixture.disk.base.appending(path: "elsewhere", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        refusal(
            await fixture.trial(agent: try fixture.agent(in: elsewhere)),
            "This agent runs in \(WorkspaceEnvironment.path(of: elsewhere)), which is not a workspace of repo (an "
                + "agent's copy or another worktree): it cannot try a workspace's setup."
        )
        #expect(fixture.project.workspaces.isEmpty && fixture.project.creations.pending.isEmpty)
    }

    @Test("The refusals of the commands: none, the agent's waiting for Allow, a script changed since the Allow")
    func commands() async throws {
        let fixture = try await fixture()
        let (disk, project) = (fixture.disk, fixture.project)
        refusal(
            await fixture.trial(),
            "repo has no setup command, so there is nothing to try. Save one with save_workspace_settings first."
        )
        try disk.write(".drakkar/workspace/s.sh", "echo one\n", in: disk.repo())
        let saved = await fixture.tools.call(
            tool: WorkspaceSettingsMCPTools.saveWorkspaceSettings,
            arguments: ["setup": "sh .drakkar/workspace/s.sh"],
            agentID: fixture.agent
        )
        #expect(!saved.isError, "\(saved.text)")
        refusal(
            await fixture.trial(),
            "Not tried: repo's commands are waiting for the user's Allow in Workspace settings: they do not run until "
                + "then. Tell the user; Drakkar tries only commands the user allowed."
        )
        let shown = try #require(project.settings.snapshot().pending)
        #expect(await project.settings.allowWorkspaceCommands(shown: shown.commands))
        try disk.write(".drakkar/workspace/s.sh", "echo two\n", in: disk.repo())
        await project.settings.reload()
        refusal(
            await fixture.trial(),
            "Not tried: repo's commands are not allowed as they are: .drakkar/workspace/s.sh changed since the user "
                + "allowed them; they do not run until the user's Allow in Workspace settings or Run this setup?. "
                + "Tell the user; Drakkar tries only commands the user allowed."
        )
        #expect(project.workspaces.isEmpty && project.creations.pending.isEmpty)
    }

    @Test("The refusals in a folder: no project with a setup, an unknown one, one with none, one not read yet")
    func folderRefusals() async throws {
        let fixture = try await folderFixture()
        refusal(
            await fixture.trial(),
            "No project of ivroshe has a setup command, so there is nothing to try. Save one with "
                + "save_workspace_settings and project first."
        )
        refusal(
            await fixture.trial(["project": "shop"]),
            "shop is not a project of ivroshe: its projects are api, docs and web."
        )
        Self.allow(try fixture.member("api"), setup: "echo api")
        refusal(
            await fixture.trial(["project": "docs"]),
            "docs has no setup command, so there is nothing to try. Save one with save_workspace_settings first."
        )
        let web = try fixture.member("web")
        fixture.project.members.removeAll { $0 === web }
        refusal(await fixture.trial(), "Drakkar is still reading web; try again in a moment.")
        #expect(fixture.project.workspaces.isEmpty && fixture.project.creations.pending.isEmpty)
    }

    @Test("The folder's own repository is no project a trial tries")
    func folderItself() async throws {
        let fixture = try await folderFixture(rootIsRepository: true)
        Self.allow(try fixture.member("api"), setup: "echo api")
        refusal(
            await fixture.trial(["project": "ivroshe"]),
            "ivroshe is the folder itself: its worktree is each workspace's folder, where no setup runs. Name one of "
                + "its projects."
        )
    }

    // MARK: - Trials

    @Test("A trial whose setup passed, then one whose setup failed: the run, and the trial deleted with Undo")
    func passedAndFailed() async throws {
        let fixture = try await fixture()
        Self.allow(fixture.project, setup: "echo trial")
        let tabs = fixture.project.tabs.count
        pin(
            await fixture.trial(),
            #"{"deleted":"\#(Self.deleted("setup-trial-1"))","setup":{"command":"echo trial","#
                + #""duration_seconds":"…","exit_status":0,"output":"trial","result":"succeeded","started":"…"},"#
                + #""workspace":"setup-trial-1"}"#
        )
        try await expectDeleted("setup-trial-1", in: fixture)
        #expect(fixture.project.tabs.count == tabs)

        Self.allow(fixture.project, setup: "echo broke >&2; exit 3")
        pin(
            await fixture.trial(),
            #"{"deleted":"\#(Self.deleted("setup-trial-2"))","setup":{"command":"echo broke >&2; exit 3","#
                + #""duration_seconds":"…","exit_status":3,"output":"broke","result":"failed with exit status 3","#
                + #""started":"…"},"workspace":"setup-trial-2"}"#
        )
        try await expectDeleted("setup-trial-2", in: fixture)
        #expect(fixture.project.tabs.count == tabs)
    }

    @Test("A trial in a folder takes every project with a setup, or the one named, and deletes it whole")
    func folderTrial() async throws {
        let fixture = try await folderFixture()
        Self.allow(try fixture.member("api"), setup: "echo api")
        Self.allow(try fixture.member("web"), setup: "echo web")
        pin(
            await fixture.trial(),
            #"{"deleted":"Deleted setup-trial-1 with its branch in each of its projects, api and web; the user can "#
                + #"undo it in Drakkar for 2 minutes. Its teardown runs when the trash is emptied, a couple of "#
                + #"minutes from now: workspace_settings then shows it as the last teardown of a deleted workspace.","#
                + #""projects":[{"project":"api","setup":{"command":"echo api","duration_seconds":"…","#
                + #""exit_status":0,"output":"api","result":"succeeded","started":"…"}},{"project":"web","setup":{"#
                + #""command":"echo web","duration_seconds":"…","exit_status":0,"output":"web","result":"succeeded","#
                + #""started":"…"}}],"workspace":"setup-trial-1"}"#
        )
        #expect(fixture.disk.app.workspaceGroups.all.isEmpty)
        #expect(fixture.project.workspaces.isEmpty && fixture.project.creations.pending.isEmpty)
        let notice = try #require(fixture.project.review).notice
        guard case .deleted(let title, _, _, _, let undo)? = notice else {
            Issue.record("No Delete notice: \(String(describing: notice))")
            return
        }
        #expect(title == "setup-trial-1 deleted")
        #expect(undo.map { fixture.disk.app.workspaceTrash.trash.holds($0.batch) } == true)

        pin(
            await fixture.trial(["project": "WEB"]),
            #"{"deleted":"Deleted setup-trial-2 with its branch in each of its projects, web; the user can "#
                + #"undo it in Drakkar for 2 minutes. Its teardown runs when the trash is emptied, a couple of "#
                + #"minutes from now: workspace_settings then shows it as the last teardown of a deleted workspace.","#
                + #""projects":[{"project":"web","setup":{"command":"echo web","duration_seconds":"…","#
                + #""exit_status":0,"output":"web","result":"succeeded","started":"…"}}],"workspace":"setup-trial-2"}"#
        )
    }

    @Test("A trial that outlasts the answer still runs; the next call starts none and gets its outcome")
    func stillRuns() async throws {
        let fixture = try await fixture()
        let release = fixture.disk.base.appending(path: "release-slow")
        Self.allow(fixture.project, setup: Self.held("slow", until: release))
        try await fixture.answerWithin(.milliseconds(300))

        let first = await fixture.trial()
        #expect(!first.isError, "\(first.text)")
        #expect(
            first.text
                == "The trial still runs after 0 s: call try_workspace_setup again for its outcome; it starts no "
                + "second trial."
        )
        #expect(await eventually { fixture.project.creations.pending.count == 1 })
        #expect(
            await fixture.trial().text
                == "The trial still runs after 0 s: call try_workspace_setup again for its outcome; it starts no "
                + "second trial."
        )
        #expect(fixture.project.creations.pending.count == 1)

        try Data().write(to: release)
        try await fixture.answerWithin(Self.outcomeLimit)
        pin(
            await fixture.trial(),
            #"{"deleted":"\#(Self.deleted("setup-trial-1"))","setup":{"command":"\#(Self.held("slow", until: release))","#
                + #""duration_seconds":"…","exit_status":0,"output":"slow","result":"succeeded","started":"…"},"#
                + #""workspace":"setup-trial-1"}"#
        )
        try await expectDeleted("setup-trial-1", in: fixture)
    }

    @Test("A call for another project while a trial runs gets that trial's outcome and that its project was not tried")
    func joinsRunningTrial() async throws {
        let fixture = try await folderFixture()
        let release = fixture.disk.base.appending(path: "release-api")
        Self.allow(try fixture.member("api"), setup: Self.held("api", until: release))
        Self.allow(try fixture.member("web"), setup: "echo web")
        try await fixture.answerWithin(.milliseconds(300))
        #expect(
            await fixture.trial(["project": "api"]).text
                == "The trial still runs after 0 s: call try_workspace_setup again for its outcome; it starts no "
                + "second trial."
        )
        #expect(
            await fixture.trial(["project": "web"]).text
                == "The trial still runs after 0 s: call try_workspace_setup again for its outcome; it starts no "
                + "second trial.\nThat trial, started by an earlier call, tries api: web was not tried. Call "
                + "try_workspace_setup with project web again for its own trial."
        )

        try Data().write(to: release)
        try await fixture.answerWithin(Self.outcomeLimit)
        pin(
            await fixture.trial(),
            #"{"deleted":"Deleted setup-trial-1 with its branch in each of its projects, api; the user can "#
                + #"undo it in Drakkar for 2 minutes. Its teardown runs when the trash is emptied, a couple of "#
                + #"minutes from now: workspace_settings then shows it as the last teardown of a deleted workspace.","#
                + #""projects":[{"project":"api","setup":{"command":"\#(Self.held("api", until: release))","#
                + #""duration_seconds":"…","exit_status":0,"output":"api","result":"succeeded","started":"…"}}],"#
                + #""workspace":"setup-trial-1"}"#
                + "\nThat trial, started by an earlier call, tries only api: the other projects were not tried. Call "
                + "try_workspace_setup without project again for a trial of every project."
        )
    }
}
