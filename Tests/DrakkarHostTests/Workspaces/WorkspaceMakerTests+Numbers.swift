import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// The numbers of `ws-N`: never handed out twice in a folder of workspaces, so nothing kept by a workspace's folder
/// passes to a later one.
extension WorkspaceMakerTests {
    private func layout(of repo: TempRepository, maker: DiskWorkspaceMaker? = nil) async throws -> WorktreeLayout {
        try await (maker ?? self.maker).layout(
            for: repo.url,
            root: repo.sibling("location"),
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
    }

    private func create(
        _ options: WorkspaceOptions = WorkspaceOptions(base: "main"),
        in project: URL,
        layout: WorktreeLayout
    ) async throws -> Workspace {
        try await maker.create(
            options,
            in: project,
            layout: layout,
            preferences: ProjectPreferences(root: project),
            events: { _ in }
        ).workspace
    }

    /// Removes `workspace` with its branch, into the trash of `location` when given, as Delete does.
    private func delete(_ workspace: Workspace, in project: URL, trashIn location: URL?) async -> [TrashedWorktree] {
        var plan: [RemovalStep] = [.remove(workspace.path, force: .none)]
        if let branch = workspace.branch { plan.append(.deleteBranch(branch, force: true)) }
        return await maker.remove(
            plan: plan,
            in: project,
            preferences: ProjectPreferences(root: project),
            trash: location.map { TrashRequest(root: $0, batch: UUID()) },
            projects: nil
        ).trashed
    }

    /// Deletes the file of numbers in each of `folders`, as on a disk of a version that kept none.
    private func forgetNumbers(in folders: [URL]) throws {
        for folder in folders {
            try FileManager.default.removeItem(at: folder.appending(path: WorkspaceNumbers.fileName))
        }
    }

    @Test("A purged ws-1 is not handed out again: the next workspace is ws-2")
    func purgedNumberNotReused() async throws {
        let repo = try await repository()
        let layout = try await layout(of: repo)
        let first = try await create(in: repo.url, layout: layout)
        let trashed = await delete(first, in: repo.url, trashIn: layout.root)
        #expect(await maker.purge(trashed, teardown: .skip).failures.isEmpty)
        #expect(try await maker.nextFreeName(in: repo.url, layout: layout, excluding: []) == "ws-2")
        #expect(try await create(in: repo.url, layout: layout).name == "ws-2")
    }

    @Test("The numbers handed out outlive the maker: another one over the same disk goes on above them")
    func numbersOutliveTheMaker() async throws {
        let repo = try await repository()
        let layout = try await layout(of: repo)
        _ = await delete(try await create(in: repo.url, layout: layout), in: repo.url, trashIn: nil)
        let restarted = DiskWorkspaceMaker(
            platform: InProcessHost.systemPlatform,
            agents: AgentRegistry([]),
            ports: PortLedger(probe: FreePorts())
        )
        #expect(try await restarted.nextFreeName(in: repo.url, layout: layout, excluding: []) == "ws-2")
    }

    @Test("A typed ws-7 raises the numbers: once it is gone the next workspace is ws-8")
    func typedNumberRaises() async throws {
        let repo = try await repository()
        let layout = try await layout(of: repo)
        let typed = try await create(WorkspaceOptions(name: "ws-7", base: "main"), in: repo.url, layout: layout)
        _ = await delete(typed, in: repo.url, trashIn: nil)
        #expect(try await maker.nextFreeName(in: repo.url, layout: layout, excluding: []) == "ws-8")
    }

    @Test("A ws-N in the trash is taken even with no numbers kept: its Undo goes back to its folder")
    func trashedNameTaken() async throws {
        let repo = try await repository()
        let layout = try await layout(of: repo)
        let first = try await create(WorkspaceOptions(base: "main", branch: "feature/x"), in: repo.url, layout: layout)
        let trashed = await delete(first, in: repo.url, trashIn: layout.root)
        try forgetNumbers(in: [layout.workspacesFolder(project: repo.url)])
        #expect(try await maker.nextFreeName(in: repo.url, layout: layout, excluding: []) == "ws-2")
        await #expect(throws: WorktreeError.nameTaken("ws-1")) {
            try await create(WorkspaceOptions(name: "ws-1", base: "main"), in: repo.url, layout: layout)
        }
        #expect(await maker.restore(trashed).isEmpty)
    }

    @Test("A workspace of several repositories takes a number above each chosen project's and raises theirs")
    func groupPassesProjectNumbers() async throws {
        let repo = try await repository()
        let location = repo.sibling("location")
        let (root, projects) = try await folder(repo)
        let options = try await options(root: root, projects: projects, location: location)
        let api = options.projects[0]
        let typed = try await create(WorkspaceOptions(name: "ws-5", base: "main"), in: api.project, layout: api.layout)
        _ = await delete(typed, in: api.project, trashIn: nil)
        #expect(try await maker.nextFreeGroupName(in: options, excluding: []) == "ws-6")
        #expect(try await maker.createGroup(options, events: { _ in }).name == "ws-6")
        let web = options.projects[1]
        #expect(try await maker.nextFreeName(in: web.project, layout: web.layout, excluding: []) == "ws-7")
    }

    @Test("A purged workspace of several repositories leaves its number taken")
    func purgedGroupNumberNotReused() async throws {
        let repo = try await repository()
        let (root, projects) = try await folder(repo)
        let location = repo.sibling("location")
        let options = try await options(root: root, projects: projects, location: location)
        let made = try await maker.createGroup(options, events: { _ in })
        let trashed = try await deleteGroup(made, options: options, location: location)
        #expect(await maker.purge(trashed, teardown: .skip).failures.isEmpty)
        #expect(try await maker.nextFreeGroupName(in: options, excluding: []) == "ws-2")
    }

    /// Trashes every member of `made` on its branch and removes its folder, as Delete of the workspace does.
    private func deleteGroup(_ made: PreparedGroup, options: GroupWorkspaceOptions, location: URL) async throws
        -> [TrashedWorktree]
    {
        let batch = UUID()
        var trashed: [TrashedWorktree] = []
        for (project, member) in zip(options.orderedProjects, made.members) {
            trashed += await maker.remove(
                plan: [.remove(member.workspace.path, force: .none), .deleteBranch(made.branch, force: true)],
                in: project.project,
                preferences: project.preferences,
                trash: TrashRequest(root: location, batch: batch),
                projects: options.projects.map(\.project.lastPathComponent)
            ).trashed
        }
        try await maker.unlinkRootFiles(options.root, in: made.folder)
        #expect(try await maker.removeGroupFolderIfEmpty(made.folder))
        return trashed
    }

    @Test("A workspace of several repositories on its own branch keeps its folder in the trash, for its Undo")
    func trashedGroupKeepsFolder() async throws {
        let repo = try await repository()
        let (root, projects) = try await folder(repo)
        let location = repo.sibling("location")
        var options = try await options(root: root, projects: projects, location: location)
        options.branch = "feature/x"
        let made = try await maker.createGroup(options, events: { _ in })
        #expect(made.name == "ws-1")
        let trashed = try await deleteGroup(made, options: options, location: location)
        try forgetNumbers(
            in: [options.layout.workspacesFolder(project: root)]
                + options.projects.map { $0.layout.workspacesFolder(project: $0.project) }
        )

        var next = options
        next.id = UUID()
        next.branch = "feature/y"
        #expect(try await maker.nextFreeGroupName(in: next, excluding: []) == "ws-2")
        #expect(try await maker.createGroup(next, events: { _ in }).name == "ws-2")
        #expect(await maker.restore(trashed).isEmpty)
        for member in made.members {
            #expect(FileManager.default.fileExists(atPath: member.workspace.path.path(percentEncoded: false)))
        }
    }

    @Test("Through the engine a deleted and purged ws-1 is not handed out again")
    func engineNumbers() async throws {
        let host = InProcessHost()
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: "numbers", name: "Numbers"),
                requiresExactBuild: true
            )
        )
        _ = try await client.connect(over: await host.connect())
        let maker = HostWorkspaceMaker(client: client)
        let repo = try await repository()
        let layout = try await maker.layout(
            for: repo.url,
            root: repo.sibling("location"),
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        let preferences = ProjectPreferences(root: repo.url)
        let first = try await maker.create(
            WorkspaceOptions(base: "main"),
            in: repo.url,
            layout: layout,
            preferences: preferences,
            events: { _ in }
        )
        let removed = await maker.remove(
            plan: [.remove(first.workspace.path, force: .none), .deleteBranch("ws-1", force: true)],
            in: repo.url,
            preferences: preferences,
            trash: TrashRequest(root: layout.root, batch: UUID()),
            projects: nil
        )
        #expect(await maker.purge(removed.trashed, teardown: .skip).failures.isEmpty)
        #expect(try await maker.nextFreeName(in: repo.url, layout: layout, excluding: []) == "ws-2")
        await client.disconnect()
    }

    @Test("A file of numbers that is not one reads as none and is written over by the next raise")
    func unreadableNumbers() throws {
        let folder = try TempFolder()
        let numbers = WorkspaceNumbers(log: DrakkarLog.silent)
        try Data("{not json".utf8).write(to: folder.url.appending(path: WorkspaceNumbers.fileName))
        #expect(numbers.highest(in: folder.url) == 0)
        #expect(numbers.next(after: [], in: [folder.url]) == "ws-1")
        numbers.raise(to: "ws-3", in: folder.url)
        #expect(numbers.next(after: ["ws-2", "login"], in: [folder.url]) == "ws-4")
    }

    @Test("A number too high to count past is neither kept nor counted")
    func hugeNumber() throws {
        let folder = try TempFolder()
        let numbers = WorkspaceNumbers(log: DrakkarLog.silent)
        numbers.raise(to: "ws-\(Int.max)", in: folder.url)
        #expect(numbers.highest(in: folder.url) == 0)
        #expect(numbers.next(after: ["ws-\(Int.max)", "ws-2"], in: [folder.url]) == "ws-3")
    }

    @Test("A file of numbers from a newer Drakkar counts and is left as it is")
    func newerNumbers() throws {
        let folder = try TempFolder()
        let numbers = WorkspaceNumbers(log: DrakkarLog.silent)
        let file = folder.url.appending(path: WorkspaceNumbers.fileName)
        let newer = Data(#"{"version": 2, "highest": 5, "spare": true}"#.utf8)
        try newer.write(to: file)
        numbers.raise(to: "ws-9", in: folder.url)
        #expect(try Data(contentsOf: file) == newer)
        #expect(numbers.next(after: [], in: [folder.url]) == "ws-6")
    }
}
