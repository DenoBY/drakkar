import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// `create_workspaces` and `add_workspace_project` of a server's agent in a folder of several repositories: the engine
/// makes the workspace's folder and a worktree of each project its task names, keeps its record, runs each project's
/// setup as the Mac allowed it, and starts the agent in the folder.
@Suite("Workspaces of several repositories a server's agent creates")
struct WorkspaceGroupToolTests {
    private static let task = #"[{"task":"Add the endpoint.","name":"endpoint","projects":["api"]}]"#

    @Test("A workspace takes the projects its task names, its record is kept, its agent starts in its folder")
    func groupChildStarts() async throws {
        let server = try await ToolServer(projects: ["api": nil, "web": nil])
        let api = server.repository.appending(path: "api", directoryHint: .isDirectory)
        let web = server.repository.appending(path: "web", directoryHint: .isDirectory)
        try await server.tell(also: [ProjectPreferences(root: api), ProjectPreferences(root: web)])
        let answer = await server.create(Self.task)
        #expect(!answer.isError, "\(answer.text)")
        #expect(answer.text.contains(#""branch":"feature/endpoint""#), "\(answer.text)")
        // Its record is kept before the answer, while its copies may go on: the agent's next call finds it.
        let status = await server.call(DrakkarMCPTools.workspaceStatus, #"{"workspace":"endpoint"}"#)
        #expect(!status.isError, "\(status.text)")
        let started = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.started.values.first } }
        )
        let group = try #require(await server.engine.groups.load().first)
        #expect(group.members.map(\.project.lastPathComponent) == ["api"])
        #expect(group.createdBy == .agent && group.task == "Add the endpoint.")
        #expect(PathKey.normalized(group.folder) == PathKey.normalized(URL(filePath: started.workspace.folder)))
        #expect(FileManager.default.fileExists(atPath: group.members[0].worktree.path(percentEncoded: false)))
        let opened = try #require(server.terminals.opened.withLock { $0.first })
        #expect(opened.environment[WorkspaceEnvironment.projects] == "api")
        #expect(opened.environment[WorkspaceEnvironment.group] == WorkspaceEnvironment.path(of: group.folder))
        #expect(opened.environment[WorkspaceEnvironment.groupProject]?.isEmpty == false)
        #expect(opened.placement?.workspace?.addedFolders?.map(PathKey.normalized) == [PathKey.normalized(web)])
        // The main checkout's agent adds a project to it, as Add project does.
        let tool = DrakkarMCPTools.addWorkspaceProject
        let added = await server.call(tool, #"{"project":"web","workspace":"endpoint"}"#)
        #expect(!added.isError && added.text.hasPrefix("Added web to endpoint at "), "\(added.text)")
        #expect(added.text.contains("It has no setup."), "\(added.text)")
        let record = try #require(await server.engine.groups.load().first)
        #expect(record.members.map(\.project.lastPathComponent) == ["api", "web"])
        #expect(FileManager.default.fileExists(atPath: record.members[1].worktree.path(percentEncoded: false)))
        let again = await server.call(tool, #"{"project":"web","workspace":"endpoint"}"#)
        #expect(again.isError && again.text.hasPrefix("web is in endpoint already"), "\(again.text)")
        await server.finish()
    }

    @Test("The user's Delete after a merge keeps the workspace while an agent adds a project to it; the merge goes")
    func deleteAfterMergeWaitsForAnAdd() async throws {
        let server = try await ToolServer(projects: ["api": nil, "web": nil])
        let api = server.repository.appending(path: "api", directoryHint: .isDirectory)
        let web = server.repository.appending(path: "web", directoryHint: .isDirectory)
        try await server.tell(also: [ProjectPreferences(root: api), ProjectPreferences(root: web)])
        let answer = await server.create(Self.task)
        #expect(!answer.isError, "\(answer.text)")
        let group = try #require(await server.engine.groups.load().first)
        let worktree = group.members[0].worktree
        try Data("work\n".utf8).write(to: worktree.appending(path: "work.txt"))
        for line in [["add", "work.txt"], ["commit", "-qm", "Work"]] {
            let git = ["/usr/bin/env", "git", "-C", worktree.path(percentEncoded: false)]
            let ran = try await runToEnd(git + ["-c", "user.name=t", "-c", "user.email=t@t"] + line)
            #expect(ran.status == 0, "\(ran.errors)")
        }
        let held = server.root.appending(path: "held").path(percentEncoded: false)
        let go = server.root.appending(path: "go").path(percentEncoded: false)
        try ProcessStarts.writeProgram(
            "#!/bin/sh\ntouch '\(held)'\nwhile [ ! -e '\(go)' ]; do sleep 0.05; done\n",
            to: web.appending(path: ".git/hooks/post-checkout")
        )
        let adding = Task {
            await server.call(DrakkarMCPTools.addWorkspaceProject, #"{"project":"web","workspace":"endpoint"}"#)
        }
        defer { _ = FileManager.default.createFile(atPath: go, contents: nil) }
        #expect(await eventually { FileManager.default.fileExists(atPath: held) })
        let maker = HostWorkspaceMaker(client: server.client)
        let workspaces = server.root.appending(path: "workspaces", directoryHint: .isDirectory)
        let layout = try await maker.layout(
            for: api,
            root: workspaces,
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        let told = GroupDeleteTold(
            name: group.name,
            branchChoice: .ifMerged,
            rootIsRepository: false,
            rootProjects: [api, web],
            rootPreferences: ProjectPreferences(root: server.repository),
            members: [GroupDeleteTold.Member(project: api, layout: layout, preferences: ProjectPreferences(root: api))]
        )
        let request = GroupMergeRequest(delete: GroupDeleteRequest(group: group.id, caller: "", told: told))
        let deletes = HostWorkspaceDeletes(client: server.client)
        guard case .facts(let shown) = try await deletes.groupMergeFacts(request) else {
            Issue.record("expected the dialog's facts")
            return
        }
        let params = GroupMergeParams(
            request: request,
            way: .mergeCommit,
            deleteAfter: true,
            delete: UUID(),
            confirmed: shown
        )

        let done = try await deletes.groupMerge(params, undo: .seconds(60))

        #expect(done.isMerged, "\(String(describing: done.refusal)) \(done.projects)")
        guard case .kept(let refusal)? = done.deleted?.outcome else {
            Issue.record("expected the Delete to keep the workspace, got \(String(describing: done.deleted))")
            return
        }
        #expect(refusal.reason == WorkspaceHold.addingProject.sentence(of: group.name))
        #expect(FileManager.default.createFile(atPath: go, contents: nil))
        let added = await adding.value
        #expect(!added.isError, "\(added.text)")
        #expect(FileManager.default.fileExists(atPath: group.folder.path(percentEncoded: false)))
        await server.finish()
    }

    @Test("A project's setup the user has not approved holds the agent; the answer runs it and starts the agent")
    func groupSetupWaits() async throws {
        let setup = #"{"setup":"echo ready > setup-ran.txt"}"#
        let server = try await ToolServer(projects: ["api": setup, "web": nil])
        let api = server.repository.appending(path: "api", directoryHint: .isDirectory)
        try await server.tell(also: [ProjectPreferences(root: api)])
        let answer = await server.create(Self.task)
        #expect(answer.text.contains(#""status":"waiting_for_setup_approval""#), "\(answer.text)")
        let wait = try #require(
            await eventuallyRead { await server.engine.isolated { $0.creations.starts.waiting.values.first?.wait } }
        )
        let group = try #require(await server.engine.groups.load().first)
        #expect(wait.group == group.folder.path(percentEncoded: false))
        #expect(PathKey.normalized(URL(filePath: wait.project)) == PathKey.normalized(api))
        #expect(await server.engine.isolated { $0.creations.starts.started.isEmpty })
        var approved = ProjectPreferences(root: api)
        approved.approvedCommands = [wait.commands]
        try await server.tell(also: [approved])
        #expect(await eventually { await !server.engine.isolated { $0.creations.starts.started.isEmpty } })
        let ran = group.members[0].worktree.appending(path: "setup-ran.txt")
        #expect(FileManager.default.fileExists(atPath: ran.path(percentEncoded: false)))
        let repeated = await server.create(Self.task)
        #expect(repeated.text.contains(#""status":"created""#), "\(repeated.text)")
        await server.finish()
    }

    @Test("A task names at least one project, and the parent must be a workspace of the folder's projects")
    func groupRefusals() async throws {
        let server = try await ToolServer(projects: ["api": nil])
        try await server.tell()
        let none = await server.create(#"[{"task":"T.","name":"t"}]"#)
        #expect(none.isError && none.text.contains("projects is required"), "\(none.text)")
        let single = await server.call(DrakkarMCPTools.addWorkspaceProject, #"{"project":"nope"}"#)
        #expect(single.isError && single.text.contains("which is no project here"), "\(single.text)")
        await server.finish()
    }
}
