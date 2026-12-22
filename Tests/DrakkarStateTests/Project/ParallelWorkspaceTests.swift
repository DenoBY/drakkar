import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// A project folder on disk with a `.drakkar/workspace/workspace.json` whose setup needs approval.
private func folderWithSetup() throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appending(path: "drakkar-parallel-\(UUID().uuidString)", directoryHint: .isDirectory)
    let folder = root.appending(path: ".drakkar/workspace", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(#"{"setup": "make up"}"#.utf8).write(to: folder.appending(path: "workspace.json"))
    return root
}

@Suite("Creating workspaces at once")
@MainActor
struct ParallelWorkspaceTests {
    @Test("Three requests at once on a real repository make three workspaces on three branches")
    func threeOnDisk() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let requests = [
            NewWorkspaceRequest(agent: .shell, task: "Fix the login redirect"),
            NewWorkspaceRequest(branchType: "feature", branchName: "search", agent: .shell),
            NewWorkspaceRequest(agent: .shell),
        ]
        let results = await project.creations.createWorkspaces(requests)
        let created = try results.map { try $0.get() }
        #expect(Set(created.map(\.path)).count == 3)
        #expect(Set(created.compactMap(\.branch)).count == 3)
        #expect(created[1].branch == "feature/search")
        #expect(project.workspaces.count == 3)
        #expect(project.creations.pending.isEmpty)
        #expect(try await disk.listedWorktrees(in: repo).count == 4)
        let marker = try await TestMarkers(git: disk.client).read(in: created[0].path)
        #expect(marker?.task == "Fix the login redirect")
        #expect(marker?.createdBy == .user)
        #expect(marker?.parent == nil)
    }

    @Test("Requests at once never share a ws-N; a branch already being made is refused")
    func reservedNames() async throws {
        let harness = Harness()
        let project = await harness.open()
        let results = await project.creations.createWorkspaces([
            NewWorkspaceRequest(agent: .shell),
            NewWorkspaceRequest(agent: .shell),
            NewWorkspaceRequest(branchName: "login", agent: .shell),
            NewWorkspaceRequest(branchName: "login", agent: .shell),
        ])
        let names = harness.worktrees.createdOptions.withLock { $0.compactMap(\.name) }
        #expect(Set(names) == ["ws-1", "ws-2", "ws-3"])
        #expect(results.count { (try? $0.get()) != nil } == 3)
        let refused = results.compactMap { result -> BranchNameProblem? in
            if case .failure(.branchName(let problem)) = result { return problem }
            return nil
        }
        #expect(refused == [.taken("login")])
        #expect(project.creations.reservedNames.isEmpty)
        #expect(project.creations.reservedBranches.isEmpty)
    }

    @Test("Requests at once take their ws-N in the order given, whichever check ends first")
    func namesInRequestOrder() async throws {
        let harness = Harness()
        let project = await harness.open()
        harness.git.slowRefs.holdNext()
        let creating = Task {
            await project.creations.createWorkspaces([
                NewWorkspaceRequest(branchName: "pagination", agent: .shell),
                NewWorkspaceRequest(agent: .shell),
            ])
        }
        #expect(await eventually { harness.git.slowRefs.isHolding })
        // Time for the second request, which checks no branch, to run ahead.
        try await Task.sleep(for: .milliseconds(100))
        harness.git.slowRefs.release()
        let made = try await creating.value.map { try $0.get().folderName }
        #expect(made == ["ws-1", "ws-2"])
    }

    @Test("While a branch is being made, Use … offers the next name")
    func freeBranchSkipsReserved() async throws {
        let harness = Harness()
        let project = await harness.open()
        let offered = Mutex<String?>(nil)
        harness.worktrees.duringCreate.withLock { hook in
            hook = {
                let name = await project.creations.freeBranchName(type: nil, name: "login")
                offered.withLock { $0 = name }
            }
        }
        _ = await project.creations.createWorkspace(NewWorkspaceRequest(branchName: "login-2", agent: .shell))
        #expect(offered.withLock { $0 } == "login-3")
    }

    // MARK: - Setup approval queue

    @Test("Two workspaces with the same setup ask once; Run runs it in both and starts both agents")
    func sameSetupApproved() async throws {
        let harness = Harness(root: try folderWithSetup())
        let project = await harness.open()
        let commands = try #require(project.settings.snapshot().repositoryCommands)
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: commands) }
        _ = await project.creations.createWorkspaces(
            [NewWorkspaceRequest(agent: .claude), NewWorkspaceRequest(agent: .claude)]
        )

        #expect(project.setups.approvals.count == 1)
        let question = try #require(project.setups.approval)
        #expect(question.workspaceCount == 2)
        #expect(project.workspaces.allSatisfy { project.tabState.tab(for: $0) == nil })

        await project.setups.approveSetup(hash: question.hash)
        #expect(project.setups.approvals.isEmpty)
        #expect(Set(harness.worktrees.setupRuns.withLock { $0 }) == Set(question.waiting.map(\.workspace)))
        #expect(project.workspaces.allSatisfy { project.tabState.tab(for: $0) != nil })
    }

    @Test("Skip covers every workspace waiting on the question: each agent starts without the setup")
    func sameSetupSkipped() async throws {
        let harness = Harness(root: try folderWithSetup())
        let project = await harness.open()
        let commands = try #require(project.settings.snapshot().repositoryCommands)
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: commands) }
        _ = await project.creations.createWorkspaces(
            [NewWorkspaceRequest(agent: .claude), NewWorkspaceRequest(agent: .claude)]
        )

        project.setups.skipSetup(hash: try #require(project.setups.approval).hash)
        #expect(project.setups.approvals.isEmpty)
        #expect(harness.worktrees.setupRuns.withLock { $0 }.isEmpty)
        for workspace in project.workspaces {
            #expect(project.tabState.tab(for: workspace) != nil)
            #expect(project.setups.status(at: workspace.path) == .skipped(SkippedSetup(command: "make up")))
        }
    }

    @Test("Different setups ask one question each, in the order they came")
    func differentSetupsQueue() async throws {
        let harness = Harness(root: try folderWithSetup())
        let project = await harness.open()
        let first = WorkspaceCommands(setup: "make up", teardown: nil)
        let second = WorkspaceCommands(setup: "make other", teardown: nil)
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: first) }
        await project.creations.newWorkspace(agent: .claude)
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make other", commands: second) }
        await project.creations.newWorkspace(agent: .claude)

        #expect(project.setups.approvals.map(\.commands) == [first, second])
        #expect(project.setups.approvals.map(\.workspaceCount) == [1, 1])
        project.setups.skipSetup(hash: try #require(project.setups.approval).hash)
        #expect(project.setups.approval?.commands == second)
        #expect(project.tabState.tab(for: project.workspaces[0]) != nil)
        #expect(project.tabState.tab(for: project.workspaces[1]) == nil)
        await project.setups.approveSetup(hash: second.hash)
        #expect(project.setups.approvals.isEmpty)
        #expect(harness.worktrees.setupRuns.withLock { $0 } == [project.workspaces[1].path])
    }

    @Test("Skip of a question answered since it was shown skips nothing, not the one next in line")
    func skipAnsweredQuestion() async throws {
        let harness = Harness(root: try folderWithSetup())
        let project = await harness.open()
        let first = WorkspaceCommands(setup: "make up", teardown: nil)
        let second = WorkspaceCommands(setup: "make other", teardown: nil)
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: first) }
        await project.creations.newWorkspace(agent: .claude)
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make other", commands: second) }
        await project.creations.newWorkspace(agent: .claude)
        let shown = try #require(project.setups.approval)

        await project.setups.approveSetup(hash: shown.hash)
        project.setups.skipSetup(hash: shown.hash)
        #expect(project.setups.approvals.map(\.commands) == [second])
        #expect(project.tabState.tab(for: project.workspaces[1]) == nil)
        #expect(project.setups.status(at: project.workspaces[1].path) != .skipped(SkippedSetup(command: "make other")))
    }
}

@Suite("Targeted git refresh")
@MainActor
struct TargetedRefreshTests {
    /// A project with its harness and the paths of its two workspaces.
    private struct Fixture {
        let harness: Harness
        let project: ProjectStore
        let one: URL
        let two: URL
    }

    /// A project with ws-1 and ws-2 whose gitdirs are known, counters cleared after the first refresh.
    private func project() async -> Fixture {
        let harness = Harness(repository: FakeRepository(workspaces: ["ws-1", "ws-2"]))
        let one = harness.root.appending(path: ".worktrees/ws-1", directoryHint: .isDirectory)
        let two = harness.root.appending(path: ".worktrees/ws-2", directoryHint: .isDirectory)
        let records = harness.root.appending(path: ".git/worktrees", directoryHint: .isDirectory)
        harness.inventory.gitdirs.withLock {
            $0 = [one: records.appending(path: "ws-1"), two: records.appending(path: "ws-2")]
        }
        let project = await harness.open()
        await project.refreshGit()
        harness.git.numstatRuns.withLock { $0 = [] }
        harness.git.statusRuns.withLock { $0 = [] }
        return Fixture(harness: harness, project: project, one: one, two: two)
    }

    private func path(_ url: URL, _ file: String) -> String {
        url.appending(path: file).path(percentEncoded: false)
    }

    @Test("A file changed in one workspace recounts only that workspace")
    func oneWorkspace() async {
        let fixture = await project()
        let (harness, project, one) = (fixture.harness, fixture.project, fixture.one)
        await project.refreshGit(.paths([path(one, "src/a.swift"), path(one, "src/b.swift")]))
        #expect(harness.git.numstatRuns.withLock { $0 } == [one])
        // The workspace's own status (its new files ask for a commit); not the main checkout's.
        #expect(harness.git.statusRuns.withLock { $0 } == [one])
    }

    @Test("A change in a workspace's gitdir recounts that workspace")
    func gitdirChange() async {
        let fixture = await project()
        let (harness, project, two) = (fixture.harness, fixture.project, fixture.two)
        await project.refreshGit(.paths([path(harness.root, ".git/worktrees/ws-2/index")]))
        #expect(harness.git.numstatRuns.withLock { $0 } == [two])
    }

    @Test("A file in the main checkout reads main only")
    func mainOnly() async {
        let fixture = await project()
        let (harness, project) = (fixture.harness, fixture.project)
        await project.refreshGit(.paths([path(harness.root, "README.md")]))
        #expect(harness.git.statusRuns.withLock { $0 } == [harness.root])
        #expect(harness.git.numstatRuns.withLock { $0 } == [harness.root])
    }

    @Test("Git's worktree records or a new folder in the workspaces folder read nothing: the host tells")
    func adminChange() async {
        let fixture = await project()
        let (harness, project) = (fixture.harness, fixture.project)
        await project.refreshGit(.paths([path(harness.root, ".git/worktrees/ws-3")]))
        await project.refreshGit(.paths([path(harness.root, ".worktrees/ws-3")]))
        #expect(harness.git.numstatRuns.withLock { $0 }.isEmpty)
        #expect(harness.git.statusRuns.withLock { $0 }.isEmpty)
    }

    @Test("Paths gathered between ticks refresh together once")
    func accumulated() async {
        let fixture = await project()
        let (harness, project) = (fixture.harness, fixture.project)
        let (one, two) = (fixture.one, fixture.two)
        project.watch.scheduleRefresh(.paths([path(one, "a")]))
        project.watch.scheduleRefresh(.paths([path(two, "b")]))
        // A workspace's status runs after its line counts: wait for both.
        #expect(
            await eventually {
                harness.git.numstatRuns.withLock { $0.count } == 2 && harness.git.statusRuns.withLock { $0.count } == 2
            }
        )
        #expect(Set(harness.git.numstatRuns.withLock { $0 }) == [one, two])
        #expect(Set(harness.git.statusRuns.withLock { $0 }) == [one, two])
        #expect(harness.git.statusRuns.withLock { $0.count } == 2)
    }
}

@Suite("Routing changed paths")
struct GitRefreshRouterTests {
    let router = GitRefreshRouter(
        mainRoot: "/r",
        mainGitdir: nil,
        commonDir: "/r/.git",
        workspacesFolders: ["/w/repo", "/r/.worktrees"],
        mainBranch: "main",
        copies: [
            .init(folder: "/w/repo/ws-1", gitdir: "/r/.git/worktrees/ws-1", branch: "ws-1"),
            .init(folder: "/w/repo/ws-2", gitdir: "/r/.git/worktrees/ws-2", branch: "feature/x"),
        ]
    )

    @Test("Files of a copy, its gitdir and its branch's ref touch that copy only")
    func copies() {
        let targets = router.targets(of: [
            "/w/repo/ws-1/src/a.swift", "/r/.git/worktrees/ws-1/HEAD", "/r/.git/refs/heads/feature/x.lock",
        ])
        #expect(!targets.needsFullPass && !targets.main)
        #expect(targets.copies == ["/w/repo/ws-1", "/w/repo/ws-2"])
    }

    @Test("A parent's ref moving touches the parent and the children counted against it")
    func childrenOfMovedBranch() {
        let router = GitRefreshRouter(
            mainRoot: "/r",
            mainGitdir: nil,
            commonDir: "/r/.git",
            workspacesFolders: ["/w/repo"],
            mainBranch: "main",
            copies: [
                .init(folder: "/w/repo/ws-1", gitdir: "/r/.git/worktrees/ws-1", branch: "feature/p", base: "main"),
                .init(folder: "/w/repo/ws-2", gitdir: "/r/.git/worktrees/ws-2", branch: "feature/c", base: "feature/p"),
                .init(folder: "/w/repo/ws-3", gitdir: "/r/.git/worktrees/ws-3", branch: "feature/o", base: "main"),
            ]
        )
        let targets = router.targets(of: ["/r/.git/refs/heads/feature/p"])
        #expect(!targets.needsFullPass && !targets.main)
        #expect(targets.copies == ["/w/repo/ws-1", "/w/repo/ws-2"])
        #expect(router.targets(of: ["/r/.git/logs/refs/heads/feature/c"]).copies == ["/w/repo/ws-2"])
    }

    @Test("A remote-tracking branch, a tag or their log moving is a ref move: main reads again, no whole pass")
    func refMoves() {
        for path in [
            "/r/.git/refs/remotes/origin/main", "/r/.git/logs/refs/remotes/origin/main",
            "/r/.git/refs/remotes/origin/main.lock", "/r/.git/refs/tags/v1",
        ] {
            let targets = router.targets(of: [path])
            #expect(targets.refs && targets.main && !targets.needsFullPass, "\(path)")
        }
        // A copy's branch still touches only its copy, and tells the ref moved.
        let branch = router.targets(of: ["/r/.git/refs/heads/feature/x"])
        #expect(branch.refs && !branch.main && branch.copies == ["/w/repo/ws-2"])
        for path in ["/r/.git/index", "/r/src/a.swift", "/r/.git/worktrees/ws-1/HEAD"] {
            #expect(!router.targets(of: [path]).refs, "\(path)")
        }
    }

    @Test("A copy's folder, packed-refs and main's ref need the whole pass")
    func fullPass() {
        for path in [
            "/w/repo/ws-1", "/w/repo/ws-1/", "/r", "/r/", "/r/.git/packed-refs", "/r/.git/refs/heads/main",
            "/elsewhere/file", "/rx/a.swift",
        ] {
            #expect(router.targets(of: [path]).needsFullPass, "\(path)")
        }
    }

    @Test("A folder holds whole names: a sibling that starts like it is not inside, nor is the folder itself")
    func folderBoundary() {
        let router = GitRefreshRouter(
            mainRoot: "/r",
            mainGitdir: nil,
            commonDir: "/r/.git",
            workspacesFolders: ["/w/repo"],
            mainBranch: "main",
            copies: [
                .init(folder: "/w/repo/ws-1/", gitdir: "/r/.git/worktrees/ws-1", branch: "a"),
                .init(folder: "/w/repo/ws-10", gitdir: "/r/.git/worktrees/ws-10", branch: "b"),
            ]
        )
        #expect(router.targets(of: ["/w/repo/ws-10/a.swift"]).copies == ["/w/repo/ws-10"])
        #expect(router.targets(of: ["/w/repo/ws-1/a.swift"]).copies == ["/w/repo/ws-1"])
        #expect(router.targets(of: ["/r/.git/worktrees/ws-10/index"]).copies == ["/w/repo/ws-10"])
        #expect(router.targets(of: ["/r/.gitx/a"]).main)
        #expect(router.targets(of: ["/r/.git"]).main)
    }

    @Test("Worktree records and what comes or goes in a workspaces folder are the host's to tell")
    func hostTells() {
        for path in [
            "/r/.git/worktrees", "/r/.git/worktrees/ws-3", "/r/.git/worktrees/ws-3/HEAD",
            "/r/.git/worktrees/ws-1/locked", "/r/.git/worktrees/ws-1/drakkar.json", "/w/repo/ws-3",
            "/w/repo/ws-3/src/a.swift", "/r/.worktrees/old",
        ] {
            #expect(router.targets(of: [path]) == GitRefreshTargets(), "\(path)")
        }
    }

    @Test("The main checkout's files and git's other files touch main; /private spellings match")
    func main() {
        #expect(router.targets(of: ["/r/src/a.swift"]).main)
        #expect(router.targets(of: ["/r/.git/index"]).main)
        let tmp = GitRefreshRouter(
            mainRoot: "/tmp/r",
            mainGitdir: nil,
            commonDir: "/tmp/r/.git",
            workspacesFolders: [],
            mainBranch: "main",
            copies: []
        )
        #expect(tmp.targets(of: ["/private/tmp/r/a"]).main)
    }

    @Test("A rescan or an empty batch is a full refresh; irrelevant events none")
    func filterScope() {
        let filter = WorktreeEventFilter(ignoring: ["/r/.claude/worktrees"])
        #expect(filter.refreshScope(for: []) == .full)
        #expect(filter.refreshScope(for: [FileEvent(path: "/r/a", flags: .mustRescan)]) == .full)
        #expect(filter.refreshScope(for: [FileEvent(path: "/r/.claude/worktrees/x/a", flags: .modified)]) == nil)
        #expect(filter.refreshScope(for: [FileEvent(path: "/r/a", flags: .modified)]) == .paths(["/r/a"]))
        #expect(GitRefreshScope.paths(["a"]).merged(with: .paths(["b"])) == .paths(["a", "b"]))
        #expect(GitRefreshScope.paths(["a"]).merged(with: .full) == .full)
    }
}
