import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// The workspace settings tools of a server's agent in a folder of several repositories, and what they tell of each
/// line of a copy list: the engine reads each project's settings by the Mac's preferences of it, runs the setups of a
/// workspace's projects and a trial of them, as the Mac's window does for its own agents.
@Suite("Workspace settings tools of a server's agent in a folder of several repositories")
struct GroupSettingsToolTests {
    private static let setup = #"{"setup":"echo ran >> setup-ran.txt"}"#

    /// A setup that leaves nothing a Delete would keep the worktree for.
    private static let quietSetup = #"{"setup":"true"}"#

    /// Tells the engine the Mac's settings of the folder's projects, the commands of `api` approved as they are.
    private static func tellApproved(_ server: ToolServer, branch: BranchChoice? = nil) async throws {
        let api = server.repository.appending(path: "api", directoryHint: .isDirectory)
        let web = server.repository.appending(path: "web", directoryHint: .isDirectory)
        var approved = ProjectPreferences(root: api)
        let settings = await server.engine.maker.settings(of: api, preferences: approved)
        approved.approvedCommands = [try #require(settings.commandSource.approvable)]
        try await server.tell(also: [approved, ProjectPreferences(root: web)], branch: branch)
    }

    @Test("workspace_settings sums up the folder's projects, and tells one project's settings when named")
    func readsTheFolder() async throws {
        let server = try await ToolServer(projects: ["api": Self.setup, "web": nil])
        try await Self.tellApproved(server)

        let summary = await server.call(WorkspaceSettingsMCPTools.workspaceSettings)
        let api = await server.call(WorkspaceSettingsMCPTools.workspaceSettings, #"{"project":"api"}"#)
        let unknown = await server.call(WorkspaceSettingsMCPTools.workspaceSettings, #"{"project":"nope"}"#)

        #expect(!summary.isError, "\(summary.text)")
        #expect(summary.text.contains(#""project":"api""#) && summary.text.contains(#""project":"web""#))
        #expect(summary.text.contains(WorkspaceSettingsWords.portsLine(place: 0)), "\(summary.text)")
        #expect(summary.text.contains(#""folder":"#), "\(summary.text)")
        #expect(!api.isError && api.text.contains("echo ran >> setup-ran.txt"), "\(api.text)")
        #expect(api.text.contains(#""stored_in":"Project: .drakkar/workspace/workspace.json, Committed"#))
        #expect(unknown.isError && unknown.text.hasPrefix("nope is not a project of shop"), "\(unknown.text)")
        await server.finish()
    }

    @Test("workspace_settings of one project lists its worktrees in the folder's workspaces by their names")
    func namedProjectListsItsWorktrees() async throws {
        let server = try await ToolServer(projects: ["api": Self.setup, "web": nil])
        try await Self.tellApproved(server)
        let made = await server.create(#"[{"task":"T.","name":"endpoint","projects":["api"]}]"#)
        #expect(!made.isError, "\(made.text)")
        _ = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.started.values.first } }
        )

        let api = await server.call(WorkspaceSettingsMCPTools.workspaceSettings, #"{"project":"api"}"#)
        let web = await server.call(WorkspaceSettingsMCPTools.workspaceSettings, #"{"project":"web"}"#)

        #expect(api.text.contains(#""workspaces":[{"#) && api.text.contains(#""workspace":"endpoint""#), "\(api.text)")
        #expect(api.text.contains(#""command":"echo ran >> setup-ran.txt""#), "\(api.text)")
        #expect(web.text.contains(#""workspaces":[]"#), "\(web.text)")
        await server.finish()
    }

    @Test("run_workspace_setup runs the setups of a workspace's projects; a project not in it is refused")
    func runsAGroupsSetups() async throws {
        let server = try await ToolServer(projects: ["api": Self.setup, "web": nil])
        try await Self.tellApproved(server)
        let made = await server.create(#"[{"task":"T.","name":"endpoint","projects":["api"]}]"#)
        #expect(!made.isError, "\(made.text)")
        _ = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.started.values.first } }
        )
        let group = try #require(await server.engine.groups.load().first)
        let ran = group.members[0].worktree.appending(path: "setup-ran.txt")

        let again = await server.call(WorkspaceSettingsMCPTools.runWorkspaceSetup, #"{"workspace":"endpoint"}"#)
        let web = await server.call(
            WorkspaceSettingsMCPTools.runWorkspaceSetup,
            #"{"workspace":"endpoint","project":"web"}"#
        )

        #expect(!again.isError && again.text.contains(#""project":"api""#), "\(again.text)")
        #expect(try String(contentsOf: ran, encoding: .utf8) == "ran\nran\n")
        #expect(web.isError && web.text.hasPrefix("web is not in endpoint"), "\(web.text)")
        await server.finish()
    }

    @Test("try_workspace_setup in a folder makes a trial of the projects with a setup, runs them and deletes it")
    func triesTheFolder() async throws {
        let server = try await ToolServer(projects: ["api": Self.quietSetup, "web": nil])
        try await Self.tellApproved(server, branch: .keep)

        let trial = await server.call(WorkspaceSettingsMCPTools.tryWorkspaceSetup)

        #expect(!trial.isError, "\(trial.text)")
        #expect(trial.text.contains(#""workspace":"setup-trial-1""#), "\(trial.text)")
        #expect(trial.text.contains(#""project":"api""#) && !trial.text.contains(#""project":"web""#))
        #expect(trial.text.contains(WorkspaceSettingsWords.trialTeardown), "\(trial.text)")
        #expect(trial.text.contains("Deleted setup-trial-1 with its branch"), "\(trial.text)")
        #expect(await server.engine.groups.load().isEmpty)
        let web = await server.call(WorkspaceSettingsMCPTools.tryWorkspaceSetup, #"{"project":"web"}"#)
        #expect(web.isError && web.text == WorkspaceSettingsWords.nothingToTry("web"), "\(web.text)")
        await server.finish()
    }

    @Test("Each line of a server's copy list says what git makes of it, and what Drakkar brings itself is told")
    func linesAndBrought() async throws {
        let config = #"{"setup":"sh .drakkar/workspace/lib.sh","sync":["notes.md"],"copy":[".env"]}"#
        let server = try await ToolServer(setupFile: config, ignored: [".env"])
        // A script beside the file, which git does not track.
        let scripts = server.repository.appending(path: ".drakkar/workspace", directoryHint: .isDirectory)
        try Data("true\n".utf8).write(to: scripts.appending(path: "lib.sh"))
        try await server.tell()

        let read = await server.call(WorkspaceSettingsMCPTools.workspaceSettings)

        #expect(!read.isError, "\(read.text)")
        #expect(read.text.contains("git does not ignore it here, so new workspaces do not sync it"), "\(read.text)")
        #expect(read.text.contains(#""brought_by_drakkar":[".drakkar/workspace/ (lib.sh)"#), "\(read.text)")
        await server.finish()
    }
}
