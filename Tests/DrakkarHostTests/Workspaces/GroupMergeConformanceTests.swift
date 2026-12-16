import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

/// A workspace of several repositories on a host whose projects each have a commit of their own, with what a Merge of
/// it needs.
private struct GroupToMerge {
    var request: GroupMergeRequest
    var group: WorkspaceGroup
    /// Holds the folder while the test runs.
    var fixture: GitFixture
}

/// The Merge of a workspace of several repositories (`workspace.groupMerge.facts`, `workspace.groupMerge`): every host
/// reads it, checks every project again, merges each or none and runs the Delete after it, a server with no client too.
extension HostSuites.HostConformanceTests {
    private static let committer = ["-c", "user.name=t", "-c", "user.email=t@t"]

    /// A folder without git holding the repositories `api` and `web`, and a workspace of both made by `client` and kept
    /// among the host's records, a commit of its own in each project; `caller` asks for the Merge.
    private func groupToMerge(on host: any HostUnderTest, with client: HostClient, caller: String = "")
        async throws -> GroupToMerge
    {
        try await client.connect(over: try await host.connect())
        let git = HostGitClient(client: client)
        let fixture = try await GitFixture(on: host.disk)
        let root = fixture.root.appending(path: "folder", directoryHint: .isDirectory)
        let location = fixture.root.appending(path: "workspaces", directoryHint: .isDirectory)
        let maker = HostWorkspaceMaker(client: client)
        var projects: [GroupProjectOptions] = []
        for name in ["api", "web"] {
            let project = root.appending(path: name, directoryHint: .isDirectory)
            try await host.disk.makeFolders(project)
            try await git.initRepository(at: project)
            _ = try await host.disk.run(["git", "symbolic-ref", "HEAD", "refs/heads/main"], in: project)
            try await host.disk.write("\(name)\n", to: project.appending(path: "README.md"))
            try await git.add(paths: ["README.md"], in: project)
            _ = try await git.commit(message: "First", paths: [], amend: false, in: project)
            let layout = try await maker.layout(
                for: project,
                root: location,
                inRepositoryFolder: ".worktrees",
                isRepository: true
            )
            projects.append(
                GroupProjectOptions(
                    project: project,
                    layout: layout,
                    base: "main",
                    preferences: ProjectPreferences(root: project)
                )
            )
        }
        let options = GroupWorkspaceOptions(
            root: root,
            layout: try await maker.layout(
                for: root,
                root: location,
                inRepositoryFolder: ".worktrees",
                isRepository: false
            ),
            rootPreferences: ProjectPreferences(root: root),
            projects: projects,
            allProjects: projects.map(\.project)
        )
        let made = try await maker.createGroup(options, events: { _ in })
        let group = WorkspaceGroup(
            name: made.name,
            branch: made.branch,
            root: root,
            folder: made.folder,
            members: zip(projects, made.members).map { project, member in
                WorkspaceGroup.Member(project: project.project, worktree: member.workspace.path, base: "main")
            }
        )
        let records = HostWorkspaceGroups(client: client)
        records.keep(group)
        await records.flush()
        for member in group.members {
            let name = member.project.lastPathComponent
            try await host.disk.write([
                (file: member.worktree.appending(path: "work.txt"), data: Data("\(name)\n".utf8))
            ])
            _ = try await host.disk.run(["git", "add", "work.txt"], in: member.worktree)
            _ = try await host.disk.run(
                ["git"] + Self.committer + ["commit", "-qm", "Work in \(name)"],
                in: member.worktree
            )
        }
        let told = GroupDeleteTold(
            name: made.name,
            branchChoice: .ifMerged,
            rootIsRepository: false,
            rootProjects: projects.map(\.project),
            rootPreferences: ProjectPreferences(root: root),
            members: projects.map { project in
                GroupDeleteTold.Member(
                    project: project.project,
                    layout: project.layout,
                    preferences: project.preferences
                )
            }
        )
        let request = GroupMergeRequest(delete: GroupDeleteRequest(group: group.id, caller: caller, told: told))
        return GroupToMerge(request: request, group: group, fixture: fixture)
    }

    /// The tip of `main` in the project `project`.
    private func mainTip(of project: URL, on host: any HostUnderTest) async throws -> String {
        try await host.disk.run(["git", "rev-parse", "main"], in: project).output.trimming(.whitespacesAndNewlines)
    }

    @Test(arguments: HostKind.allCases)
    func theUsersGroupMergeGoesByWhatTheDialogShowedEveryProjectThenTheDelete(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await groupToMerge(on: host, with: client)
            let (request, group, fixture) = (made.request, made.group, made.fixture)
            let deletes = HostWorkspaceDeletes(client: client)
            guard case .facts(let shown) = try await deletes.groupMergeFacts(request) else {
                Issue.record("expected the dialog's facts")
                return
            }
            #expect(shown.projects.map(\.name) == ["api", "web"])
            #expect(shown.projects.map(\.into.branch) == ["main", "main"])
            #expect(shown.projects.map { $0.commits.map(\.subject) } == [["Work in api"], ["Work in web"]])
            #expect(shown.refusal == nil)
            let api = group.members[0].project
            let web = group.members[1].project
            let apiBefore = try await mainTip(of: api, on: host)
            // The agent commits in web once the dialog read it: nothing goes, api neither.
            _ = try await host.disk.run(
                ["git"] + Self.committer + ["commit", "-q", "--allow-empty", "-m", "Later"],
                in: group.members[1].worktree
            )
            var params = GroupMergeParams(
                request: request,
                way: .mergeCommit,
                deleteAfter: true,
                delete: UUID(),
                confirmed: shown
            )
            let stopped = try await deletes.groupMerge(params, undo: .seconds(60))
            let reason = "main or \(group.branch) in web changed since the dialog opened. Open it again."
            #expect(stopped.refusal == reason)
            #expect(stopped.projects.map(\.state) == [.notReached, .failed(reason)])
            #expect(stopped.deleted == nil)
            #expect(try await mainTip(of: api, on: host) == apiBefore)
            // Read again: every project goes into its own main, then the workspace with its branches and record.
            guard case .facts(let fresh) = try await deletes.groupMergeFacts(request) else {
                Issue.record("expected the dialog's facts again")
                return
            }
            params.confirmed = fresh
            let done = try await deletes.groupMerge(params, undo: .seconds(60))
            #expect(done.isMerged, "\(String(describing: done.refusal)) \(done.projects)")
            #expect(done.projects.map(\.state) == [.merged(commits: 1), .merged(commits: 2)])
            #expect(try await host.disk.size(of: web.appending(path: "work.txt")) != nil)
            guard case .removed(let removal)? = done.deleted?.outcome else {
                Issue.record("expected the Delete after it, got \(String(describing: done.deleted))")
                return
            }
            #expect(removal.parts.map(\.repository) == ["api", "web"])
            #expect(removal.group == nil)
            #expect(await HostWorkspaceGroups(client: client).load()?.contains { $0.id == group.id } == false)
            await client.disconnect()
            withExtendedLifetime(fixture) {}
        }
    }

    @Test(arguments: HostKind.allCases)
    func anAgentsGroupMergePutsBackWhatWentInWhenAProjectFails(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await groupToMerge(on: host, with: client, caller: "agent-1")
            let (request, group, fixture) = (made.request, made.group, made.fixture)
            let deletes = HostWorkspaceDeletes(client: client)
            let api = group.members[0].project
            let web = group.members[1].project
            let apiBefore = try await mainTip(of: api, on: host)
            // git refuses every merge commit in web.
            let hook = web.appending(path: ".git/hooks/pre-merge-commit")
            try await host.disk.write("#!/bin/sh\nexit 1\n", to: hook)
            try await host.disk.makeExecutable(hook)
            let params = GroupMergeParams(request: request, way: .mergeCommit, deleteAfter: false, delete: UUID())
            let failed = try await deletes.groupMerge(params, undo: .seconds(60))
            #expect(!failed.isMerged)
            #expect(failed.refusal == nil)
            #expect(failed.projects.first?.state == .putBack)
            #expect(failed.projects.last.map { if case .failed = $0.state { true } else { false } } == true)
            #expect(try await mainTip(of: api, on: host) == apiBefore)
            // An agent squashes nothing.
            var squash = params
            squash.way = .squash
            let refused = try await deletes.groupMerge(squash, undo: .seconds(60))
            #expect(refused.refusal == "Only the user squashes or rebases, in Review's Merge dialog.")
            _ = try await host.disk.run(["rm", hook.path(percentEncoded: false)], in: web)
            let done = try await deletes.groupMerge(params, undo: .seconds(60))
            #expect(done.isMerged, "\(String(describing: done.refusal)) \(done.projects)")
            #expect(try await mainTip(of: api, on: host) != apiBefore)
            await client.disconnect()
            withExtendedLifetime(fixture) {}
        }
    }

    @Test(arguments: HostKind.allCases)
    func anAgentsDeleteAfterItsGroupMergeGoesByTheChecksOfItsDelete(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await groupToMerge(on: host, with: client, caller: "agent-1")
            let (request, group, fixture) = (made.request, made.group, made.fixture)
            // A file of the folder no project holds: the user's Delete keeps it and goes, an agent's refuses.
            try await host.disk.write("notes\n", to: group.folder.appending(path: "notes.txt"))
            let params = GroupMergeParams(request: request, way: .mergeCommit, deleteAfter: true, delete: UUID())
            let done = try await HostWorkspaceDeletes(client: client).groupMerge(params, undo: .seconds(60))
            #expect(done.isMerged, "\(String(describing: done.refusal)) \(done.projects)")
            guard case .kept(let refusal)? = done.deleted?.outcome else {
                Issue.record("expected the Delete to keep the workspace, got \(String(describing: done.deleted))")
                return
            }
            #expect(refusal.reason.hasPrefix("Files no project holds are in its folder: notes.txt."))
            #expect(try await host.disk.exists(group.folder))
            await client.disconnect()
            withExtendedLifetime(fixture) {}
        }
    }
}
