import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// A workspace of several repositories on a host, with what a Delete of it needs.
private struct GroupToDelete {
    var request: GroupDeleteRequest
    var group: WorkspaceGroup
    /// Holds the folder while the test runs.
    var fixture: GitFixture
}

/// The Delete of a workspace of several repositories (`workspace.groupDelete`): every host reads and runs it from its
/// own disk and records, a server with no client too — every project's worktree, then the folder, and the record goes.
extension HostSuites.HostConformanceTests {
    /// A folder without git holding the repositories `api` and `web`, and a workspace of both made by `client` and
    /// kept among the host's records, with what a Delete of it asked by `caller` needs.
    private func groupToDelete(
        on host: any HostUnderTest,
        with client: HostClient,
        caller: String = "",
        createdBy: WorkspaceCreator = .user
    ) async throws -> GroupToDelete {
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
        var options = GroupWorkspaceOptions(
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
        options.createdBy = createdBy
        let made = try await maker.createGroup(options, events: { _ in })
        let group = WorkspaceGroup(
            id: options.id,
            name: made.name,
            branch: made.branch,
            root: root,
            folder: made.folder,
            members: zip(projects, made.members).map { project, member in
                WorkspaceGroup.Member(project: project.project, worktree: member.workspace.path, base: "main")
            },
            createdBy: createdBy
        )
        let records = HostWorkspaceGroups(client: client)
        records.keep(group)
        await records.flush()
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
        return GroupToDelete(
            request: GroupDeleteRequest(group: group.id, caller: caller, told: told),
            group: group,
            fixture: fixture
        )
    }

    @Test(arguments: HostKind.allCases)
    func theUsersDeleteOfAWorkspaceOfSeveralRepositoriesRunsOnlyWhileNoRiskier(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await groupToDelete(on: host, with: client)
            let (request, group, fixture) = (made.request, made.group, made.fixture)
            let deletes = HostWorkspaceDeletes(client: client)
            guard case .facts(let shown) = try await deletes.groupFacts(request) else {
                Issue.record("expected the dialog's facts")
                return
            }
            #expect(shown.read.members.map(\.repository) == ["api", "web"])
            #expect(shown.read.root == nil)
            #expect(shown.read.keptFiles.isEmpty)
            #expect(shown.read.outcome(shown.defaultChoice) == .ready)
            // A file written in a project once the dialog read it: nothing goes, and the host tells what it reads now.
            let api = try #require(group.member(of: request.told.members[0].project)?.worktree)
            try await host.disk.write([(file: api.appending(path: "draft.txt"), data: Data("draft\n".utf8))])
            let confirmed = GroupDeleteConfirmation(key: shown.key, read: shown.read, choice: shown.defaultChoice)
            let changed = try await deletes.groupDelete(request, id: UUID(), undo: .seconds(60), confirmed: confirmed)
            let approval = try #require(changed.approval)
            #expect(approval.change.hasPrefix("api: "), "\(approval.change)")
            #expect(try await host.disk.size(of: api.appending(path: "README.md")) != nil)
            // What the client says it showed is not what the host read for that key: nothing goes.
            var forged = confirmed
            forged.read = approval.facts.read
            let refused = try await deletes.groupDelete(request, id: UUID(), undo: .seconds(60), confirmed: forged)
            #expect(refused.outcome == .kept(DeleteRefusal(reason: "It changed while the Delete started. Try again.")))
            // Agreed to what it reads now: every project goes, then the folder, and the record with them.
            let fresh = approval.facts
            let agreed = GroupDeleteConfirmation(
                key: fresh.key,
                read: fresh.read,
                choice: fresh.read.members[0].snapshot.confirmingOwnWork(fresh.defaultChoice)
            )
            let done = try await deletes.groupDelete(request, id: UUID(), undo: .seconds(60), confirmed: agreed)
            guard case .removed(let removal) = done.outcome else {
                Issue.record("expected the removal, got \(done.outcome)")
                return
            }
            #expect(removal.parts.map(\.repository) == ["api", "web"])
            #expect(removal.folder == .emptied(gone: true))
            #expect(removal.group == nil)
            #expect(try await host.disk.size(of: group.folder.appending(path: "web/README.md")) == nil)
            #expect(await HostWorkspaceGroups(client: client).load()?.contains { $0.id == group.id } == false)
            await client.disconnect()
            withExtendedLifetime(fixture) {}
        }
    }

    private static func copy(_ group: WorkspaceGroup, to folder: URL, on host: any HostUnderTest) async throws {
        for member in group.members {
            let project = member.project.lastPathComponent
            let copy = folder.appending(path: project, directoryHint: .isDirectory)
            let path = copy.path(percentEncoded: false)
            _ = try await host.disk.run(["git", "worktree", "add", "-b", "agent-1", path], in: member.worktree)
            let marker = DrakkarWorktreeMarker(
                id: UUID(),
                projectRoot: PathKey.plain(member.project),
                name: "agent-1",
                branch: "agent-1",
                base: "main",
                root: PathKey.plain(member.worktree),
                groupID: group.id,
                createdBy: .subagent
            )
            try await TestMarkers(git: TempRepository.client).write(marker, in: copy)
        }
    }

    @Test(arguments: [HostEngine.Role.userMac, .server])
    func aDeviceDeletesAWorkspaceOfSeveralRepositoriesAndBringsItBack(role: HostEngine.Role) async throws {
        let host = InProcessHost(role: role, agents: AgentDefinitions.known.registry)
        let asker = client(of: host)
        let made = try await groupToDelete(on: host, with: asker)
        let group = made.group
        let note = group.root.appending(path: "NOTES.md")
        try await host.disk.write("notes\n", to: note)
        let window = try await host.client(as: .window)
        let entry = WindowProjects.Entry(
            id: ProjectID(),
            name: "Shop",
            path: group.root,
            lastOpened: nil,
            isOpen: true
        )
        try await HostProjects(client: window).tell(WindowProjects(projects: [entry], agents: [.claude]))
        let projects = HostProjects(
            client: try await host.client(as: .device(HostEngine.DeviceID(rawValue: "one")))
        )
        let address = WorkspaceAddress.workspace(project: entry.id, id: group.id)
        guard case .facts(let shown) = try await projects.deleteFacts(of: address) else {
            Issue.record("expected what the Delete takes")
            return
        }
        #expect(shown.repositories.map(\.name) == ["api", "web"] && shown.repositories.allSatisfy(\.isMerged))
        let answer = try await projects.delete(address, agreed: WorkspaceDeleteAgreement(key: shown.key))
        guard case .deleted(let gone) = answer else {
            Issue.record("expected the removal, got \(answer)")
            return
        }
        let web = group.folder.appending(path: "web/README.md")
        #expect(gone.leftover == nil && gone.undoSeconds != nil)
        #expect(try await host.disk.size(of: web) == nil)
        #expect(try await projects.workspaces(of: entry.id).count == 1)

        #expect(try await projects.undoDelete(gone.id) == .restored)
        #expect(try await host.disk.size(of: web) != nil)
        #expect(try await host.disk.size(of: group.folder.appending(path: "NOTES.md")) != nil)
        #expect(try await projects.workspaces(of: entry.id).last?.id == group.id)
        #expect(await HostWorkspaceGroups(client: asker).load()?.contains { $0.id == group.id } == true)

        try await Self.copy(group, to: made.fixture.root.appending(path: "copies/agent-1"), on: host)
        #expect(try await projects.workspaces(of: entry.id).map(\.agentWorktrees) == [0, 1])
        let copies = try await projects.agentWorktrees(under: address)
        #expect(copies.map(\.name) == ["agent-1"])
        #expect(copies.allSatisfy { $0.isOfSeveralRepositories && $0.state == .clean })
        await asker.disconnect()
        withExtendedLifetime(made.fixture) {}
    }

    @Test(arguments: HostKind.allCases)
    func anAgentsDeleteOfAWorkspaceOfSeveralRepositoriesKeepsWorkTheDialogWouldAskAbout(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await groupToDelete(on: host, with: client, caller: "main")
            let (request, group, fixture) = (made.request, made.group, made.fixture)
            let deletes = HostWorkspaceDeletes(client: client)
            let web = try #require(group.member(of: request.told.members[1].project)?.worktree)
            try await host.disk.write([(file: web.appending(path: "draft.txt"), data: Data("draft\n".utf8))])
            let kept = try await deletes.groupDelete(request, id: UUID(), undo: .seconds(60))
            #expect(kept.outcome == .kept(DeleteRefusal(reason: "Uncommitted files in web: draft.txt.")))
            #expect(try await host.disk.size(of: web.appending(path: "README.md")) != nil)
            _ = try await host.disk.run(["rm", web.appending(path: "draft.txt").path(percentEncoded: false)], in: web)
            let done = try await deletes.groupDelete(request, id: UUID(), undo: .seconds(60))
            guard case .removed(let removal) = done.outcome else {
                Issue.record("expected the removal, got \(done.outcome)")
                return
            }
            #expect(removal.parts.allSatisfy { !$0.result.failedToRemove })
            #expect(try await host.disk.size(of: web.appending(path: "README.md")) == nil)
            await client.disconnect()
            withExtendedLifetime(fixture) {}
        }
    }

    @Test(arguments: HostKind.allCases)
    func anAgentsOwnWorkspaceOfSeveralRepositoriesGoesOnceItsTurnIsOverWithNoClient(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await groupToDelete(on: host, with: client, caller: "own")
            let (request, group, fixture) = (made.request, made.group, made.fixture)
            _ = try await client.call(
                .agentPlace,
                AgentPlacement(
                    agentID: "own",
                    workspace: AgentWorkspace(
                        project: group.root.path(percentEncoded: false),
                        folder: group.folder.path(percentEncoded: false)
                    )
                )
            )
            _ = try await client.call(
                .agentTurn,
                AgentTurnParams(agentID: "own", fact: .launched(withPrompt: false, session: Self.firstSession))
            )
            try await postHook(
                "UserPromptSubmit",
                agent: "own",
                session: Self.firstSession,
                #","prompt":"Go""#,
                to: host
            )
            let deferred = try await HostWorkspaceDeletes(client: client).groupDelete(
                request,
                id: UUID(),
                undo: .seconds(60)
            )
            #expect(deferred.outcome == .deferred)
            await client.disconnect()
            let readme = group.folder.appending(path: "api/README.md")
            #expect(try await host.disk.size(of: readme) != nil)
            try await postHook(
                "Stop",
                agent: "own",
                session: Self.firstSession,
                #","last_assistant_message":"Done.""#,
                to: host
            )
            #expect(await eventually { (try? await host.disk.size(of: readme)) == .some(nil) })
            let again = self.client(of: host)
            try await again.connect(over: try await host.connect())
            // The record goes once the folder did, after the projects.
            let records = HostWorkspaceGroups(client: again)
            #expect(await eventually { await records.load()?.contains { $0.id == group.id } == false })
            await again.disconnect()
            withExtendedLifetime(fixture) {}
        }
    }

    @Test(arguments: HostKind.allCases)
    func anAgentsMergedWorkspaceOfSeveralRepositoriesGoesByItselfOnceItsAgentIdlesWithNoClient(kind: HostKind)
        async throws
    {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await groupToDelete(on: host, with: client, createdBy: .agent)
            let (group, fixture) = (made.group, made.fixture)
            _ = try await client.call(
                .agentPlace,
                AgentPlacement(
                    agentID: "own",
                    workspace: AgentWorkspace(
                        project: group.root.path(percentEncoded: false),
                        folder: group.folder.path(percentEncoded: false)
                    )
                )
            )
            _ = try await client.call(
                .agentTurn,
                AgentTurnParams(agentID: "own", fact: .launched(withPrompt: false, session: Self.firstSession))
            )
            try await postHook(
                "UserPromptSubmit",
                agent: "own",
                session: Self.firstSession,
                #","prompt":"Go""#,
                to: host
            )
            // A task the agent works on there is done once its branch went in, before the workspace goes.
            for call in [
                #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"backlog_add","arguments":{"title":"Ship"}}}"#,
                #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"backlog_update","#
                    + #""arguments":{"number":1,"status":"in_progress"}}}"#,
            ] {
                let answer = try await postMCP(call, agent: "own", to: host)
                #expect(!answer.contains(#""isError":true"#), "\(answer)")
            }
            // Every project's branch gets a commit of its own, merged into main.
            let identity = ["-c", "user.name=t", "-c", "user.email=t@t"]
            for member in group.members {
                try await host.disk.write([(file: member.worktree.appending(path: "work.txt"), data: Data("w\n".utf8))])
                _ = try await host.disk.run(["git", "add", "work.txt"], in: member.worktree)
                _ = try await host.disk.run(["git"] + identity + ["commit", "-qm", "work"], in: member.worktree)
                _ = try await host.disk.run(
                    ["git"] + identity + ["merge", "--no-ff", "-qm", "Merge work", group.branch],
                    in: member.project
                )
            }
            await client.disconnect()
            let readme = group.folder.appending(path: "api/README.md")
            #expect(try await host.disk.size(of: readme) != nil)
            try await postHook(
                "Stop",
                agent: "own",
                session: Self.firstSession,
                #","last_assistant_message":"Done.""#,
                to: host
            )
            #expect(await eventually { (try? await host.disk.size(of: readme)) == .some(nil) })
            let again = self.client(of: host)
            try await again.connect(over: try await host.connect())
            let records = HostWorkspaceGroups(client: again)
            #expect(await eventually { await records.load()?.contains { $0.id == group.id } == false })
            let backlog = HostBacklogStorage(client: again)
            let task = await backlog.load(project: PathKey.normalized(group.root))?.task(1)
            #expect(task?.status == .done, "\(String(describing: task))")
            await again.disconnect()
            withExtendedLifetime(fixture) {}
        }
    }

    @Test(arguments: HostKind.allCases)
    func aServersAgentDeletesAWorkspaceOfSeveralRepositoriesWithNoClient(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await groupToDelete(on: host, with: client, createdBy: .agent)
            let (group, fixture) = (made.group, made.fixture)
            let root = group.root.path(percentEncoded: false)
            _ = try await client.call(
                .agentPlace,
                AgentPlacement(agentID: "main", workspace: AgentWorkspace(project: root, folder: root))
            )
            await client.disconnect()
            let call = { (arguments: String) in
                try await self.postMCP(
                    #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"delete_workspace","#
                        + #""arguments":\#(arguments)}}"#,
                    agent: "main",
                    to: host
                )
            }
            let name = made.request.told.name
            let deleted = try await call(#"{"workspace":"\#(name)"}"#)
            #expect(!deleted.contains(#""isError":true"#), "\(deleted)")
            #expect(
                deleted.contains("Deleted \(name) with its branch in each of its projects, api and web;"),
                "\(deleted)"
            )
            #expect(try await host.disk.size(of: group.folder.appending(path: "api/README.md")) == nil)
            let again = self.client(of: host)
            try await again.connect(over: try await host.connect())
            let records = HostWorkspaceGroups(client: again)
            #expect(await eventually { await records.load()?.contains { $0.id == group.id } == false })
            await again.disconnect()
            withExtendedLifetime(fixture) {}
        }
    }

    @Test(arguments: HostKind.allCases)
    func aServersAgentMergesAWorkspaceOfSeveralRepositoriesWithNoClient(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            let made = try await groupToDelete(on: host, with: client, createdBy: .agent)
            let (group, fixture) = (made.group, made.fixture)
            let root = group.root.path(percentEncoded: false)
            _ = try await client.call(
                .agentPlace,
                AgentPlacement(agentID: "main", workspace: AgentWorkspace(project: root, folder: root))
            )
            await client.disconnect()
            // Only api's branch has a commit of its own: web is left out.
            let api = try #require(group.members.first { $0.project.lastPathComponent == "api" })
            let identity = ["-c", "user.name=t", "-c", "user.email=t@t"]
            try await host.disk.write([(file: api.worktree.appending(path: "work.txt"), data: Data("w\n".utf8))])
            _ = try await host.disk.run(["git", "add", "work.txt"], in: api.worktree)
            _ = try await host.disk.run(["git"] + identity + ["commit", "-qm", "work"], in: api.worktree)
            let name = made.request.told.name
            let merged = try await postMCP(
                #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"merge_workspace","#
                    + #""arguments":{"workspace":"\#(name)","title":"Ship work"}}}"#,
                agent: "main",
                to: host
            )
            #expect(!merged.contains(#""isError":true"#), "\(merged)")
            #expect(merged.contains("Merged \(name), every project:"), "\(merged)")
            #expect(merged.contains("- api → main · 1 commit"), "\(merged)")
            #expect(merged.contains("No commits, left out: web."), "\(merged)")
            #expect(merged.contains("Drakkar deletes \(name) on its own once its agents stop working"), "\(merged)")
            let subject = try await host.disk.run(["git", "log", "-1", "--format=%s", "main"], in: api.project)
            // Every project's merge commit is titled with what the agent said the branch did.
            #expect(
                subject.output.trimmingCharacters(in: .whitespacesAndNewlines) == "Merge \(group.branch): Ship work"
            )
            withExtendedLifetime(fixture) {}
        }
    }
}
