import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// Times opening a project and its git refreshes on a real repository with 500 branches, 1000 changed
/// files in the main checkout, and tens of agents' copies and workspaces; counts the git processes each
/// refresh starts.
///
/// Run with `DRAKKAR_BENCH=1 swift test --no-parallel --filter RefreshBenchmarks`.
@MainActor
@Suite("Refresh benchmarks", .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_BENCH"] != nil))
struct RefreshBenchmarks {
    private static let files = 1000
    private static let branches = 500

    @Test("Refresh with 10, 30 and 50 agents' copies, then 50 workspaces more")
    func refresh() async throws {
        let runner = CountingRunner(environment: DiskWorkspaces.environment)
        let disk = try await DiskWorkspaces(serviceRunner: runner, gitThroughHost: true)
        let repo = disk.repo()
        try await Self.fill(repo, disk: disk)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(repo)
        await runner.settle()

        var copies: [URL] = []
        for target in [10, 30, 50] {
            while copies.count < target {
                copies.append(try await Self.addAgentCopy(copies.count, disk: disk, repo: repo))
            }
            await project.refreshGit()
            await runner.settle()
            #expect(project.copies.count == target)
            await Self.measureRefresh(project, runner: runner, label: "\(target) agents' copies")
        }
        try await Self.changeMainFiles(repo, disk: disk)
        await project.refreshGit()
        await runner.settle()
        await Self.measureRefresh(project, runner: runner, label: "50 agents' copies, 1000 changed files in main")
        await Self.measureEvents(project, runner: runner, disk: disk, label: "50 agents' copies")

        let folder = try #require(project.watch.worktreeLayout?.workspacesFolder(project: repo))
        for index in 0..<50 {
            try await Self.addWorkspace(index, in: folder, disk: disk, repo: repo)
        }
        await project.refreshGit()
        await runner.settle()
        #expect(project.workspaces.count == 50)
        await Self.measureRefresh(project, runner: runner, label: "50 workspaces and 50 agents' copies")
        await Self.measureEvents(project, runner: runner, disk: disk, label: "50 workspaces and 50 agents' copies")

        // A relaunch opens the saved project on new services: nothing learnt by the earlier run is kept.
        // The old store quits outside the measure: only the open is timed.
        await disk.app.shutdown()
        runner.reset()
        let open = await LoadSample.measure {
            await disk.relaunch(quitting: false)
            if disk.app.appWindows.projects.isEmpty { _ = await disk.app.open(repo) }
        }
        print("BENCH Open project, 50 workspaces and 50 agents' copies: \(open.line); \(runner.summary)")
        runner.reset()
        let settled = await LoadSample.measure { await runner.settle() }
        print("BENCH Open project, checks after it: \(settled.line); \(runner.summary)")
    }

    @Test("PathKey.normalized per call")
    func pathKey() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let temporary = FileManager.default.temporaryDirectory.appending(path: "drakkar-bench-missing/x")
        let cases: [(String, URL)] = [
            ("an existing folder", repo),
            (
                "an existing folder, /var spelling",
                URL(filePath: repo.path(percentEncoded: false).replacing("/private/var/", with: "/var/"))
            ),
            ("a missing folder", temporary),
            ("a deep missing path", repo.appending(path: ".drakkar/worktrees/repo-1234/feature-billing/src")),
        ]
        for (name, url) in cases {
            SearchBenchmarks.measure("PathKey.normalized ×1000, \(name)", steps: 10) {
                for _ in 0..<1000 { _ = PathKey.normalized(url) }
            }
        }
    }

    @Test("Routing a batch of 1000 changed paths with 50 workspaces and 50 agents' copies")
    func routing() {
        let root = "/private/var/folders/xy/T/drakkar/repo"
        let workspaces = "/private/var/folders/xy/T/drakkar/worktrees/repo-1234"
        let copies = (0..<50).map { index in
            GitRefreshRouter.Copy(
                folder: "\(workspaces)/ws-\(index)",
                gitdir: "\(root)/.git/worktrees/ws-\(index)",
                branch: "feature/ws-\(index)",
                base: "main"
            )
        }
        let router = GitRefreshRouter(
            mainRoot: root,
            mainGitdir: nil,
            commonDir: "\(root)/.git",
            workspacesFolders: [workspaces],
            mainBranch: "main",
            copies: copies
        )
        let agents = (0..<50).flatMap { index in
            [
                "\(root)/.claude/worktrees/agent-\(index)",
                "/var/folders/xy/T/drakkar/repo/.claude/worktrees/agent-\(index)",
            ]
        }
        let filter = WorktreeEventFilter(ignoring: agents, keeping: ["\(root)/.git/worktrees"])
        let paths: [String] = (0..<1000).map { index in
            switch index % 4 {
            case 0: "\(root)/src/m\(index % 10)/f\(index).txt"
            case 1: "\(workspaces)/ws-\(index % 50)/src/f\(index).txt"
            case 2: "\(root)/.claude/worktrees/agent-\(index % 50)/src/f\(index).txt"
            default: "\(root)/.git/worktrees/ws-\(index % 50)/index"
            }
        }
        SearchBenchmarks.measure("WorktreeEventFilter.isRelevant ×1000", steps: 20) {
            for path in paths { _ = filter.isRelevant(path) }
        }
        SearchBenchmarks.measure("GitRefreshRouter.targets of 1000 paths, one by one", steps: 20) {
            for path in paths { _ = router.targets(of: [path]) }
        }
    }

    /// Runs the steps whose `PathKey.normalized` calls are counted, each between two ``benchMark(_:)``
    /// calls: run under lldb with an auto-continuing breakpoint on `PathKey.normalized` and one on
    /// `benchMark` that prints the first one's hit count.
    @Test("PathKey.normalized calls per refresh and per action")
    func pathKeyCalls() async throws {
        let runner = CountingRunner(environment: DiskWorkspaces.environment)
        let disk = try await DiskWorkspaces(serviceRunner: runner, gitThroughHost: true)
        let repo = disk.repo()
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(repo)
        let folder = try #require(project.watch.worktreeLayout?.workspacesFolder(project: repo))
        for index in 0..<50 {
            try await Self.addWorkspace(index, in: folder, disk: disk, repo: repo)
        }
        await project.refreshGit()
        await runner.settle()
        try await Self.countSteps(project, runner: runner, disk: disk, label: "50 workspaces")
        for index in 0..<50 {
            _ = try await Self.addAgentCopy(index, disk: disk, repo: repo)
        }
        await project.refreshGit()
        await runner.settle()
        try await Self.countSteps(project, runner: runner, disk: disk, label: "50 workspaces and 50 agents' copies")
    }

    private static func countSteps(
        _ project: ProjectStore,
        runner: CountingRunner,
        disk: DiskWorkspaces,
        label: String
    ) async throws {
        let workspace = try #require(project.workspaces.first)
        benchMark("start, \(label)")
        await project.refreshGit()
        await runner.settle()
        benchMark("full refresh with its checks, \(label)")
        await project.refreshGit(.paths([disk.repo().appending(path: "shared.txt").path(percentEncoded: false)]))
        await runner.settle()
        benchMark("a file saved in the main checkout, \(label)")
        let saved = workspace.path.appending(path: "shared.txt").path(percentEncoded: false)
        await project.refreshGit(.paths([saved]))
        await runner.settle()
        benchMark("a file saved in a workspace, \(label)")
        let tab = project.tabState.addTab(in: workspace.path, kind: .shell, start: nil)
        benchMark("a shell tab added in a workspace, \(label)")
        project.tabState.close(tab, answer: .stop)
        benchMark("the tab closed, \(label)")
    }

    // MARK: - Measuring

    /// Times three full refreshes, then the counts alone, then one agent's copy.
    private static func measureRefresh(_ project: ProjectStore, runner: CountingRunner, label: String) async {
        for run in 1...3 {
            runner.reset()
            let refresh = await LoadSample.measure { await project.refreshGit() }
            let inRefresh = runner.summary
            runner.reset()
            let after = await LoadSample.measure { await runner.settle() }
            print("BENCH Full refresh #\(run), \(label): \(refresh.line); \(inRefresh)")
            print("BENCH Full refresh #\(run) checks after it, \(label): \(after.line); \(runner.summary)")
        }
        runner.reset()
        let counts = await LoadSample.measure { await project.worktrees.refreshCounts() }
        print("BENCH refreshCounts(), \(label): \(counts.line); \(runner.summary)")
        await runner.settle()
        if let copy = project.agentWorktrees.values.joined().first {
            runner.reset()
            let one = await LoadSample.measure {
                await project.worktrees.refreshCounts(of: copy)
                await runner.settle()
            }
            print("BENCH refreshCounts(of:) one agent's copy with its checks, \(label): \(one.line); \(runner.summary)")
        }
        if let workspace = project.workspaces.first {
            runner.reset()
            let one = await LoadSample.measure {
                await project.worktrees.refreshCounts(of: workspace)
                await runner.settle()
            }
            print("BENCH refreshCounts(of:) one workspace with its checks, \(label): \(one.line); \(runner.summary)")
        }
    }

    /// Times the refreshes file events bring while an agent works: a file saved in the main checkout, in
    /// a workspace, `git add` in an agent's copy, a commit on the main branch.
    private static func measureEvents(
        _ project: ProjectStore,
        runner: CountingRunner,
        disk: DiskWorkspaces,
        label: String
    ) async {
        let repo = disk.repo()
        var events: [(String, Set<String>)] = [
            ("a file saved in the main checkout", [repo.appending(path: "src/m0/f0.txt").path(percentEncoded: false)])
        ]
        if let workspace = project.workspaces.first {
            events.append(
                (
                    "a file saved in a workspace",
                    [workspace.path.appending(path: "src/m0/f0.txt").path(percentEncoded: false)]
                )
            )
        }
        if let copy = project.agentWorktrees.values.joined().first,
            let gitdir = project.watch.inventory?.gitdirs.first(where: {
                PathKey.normalized($0.key) == PathKey.normalized(copy.path)
            })?.value
        {
            events.append(("git add in an agent's copy", [gitdir.appending(path: "index").path(percentEncoded: false)]))
        }
        events.append(("a commit on main", [repo.appending(path: ".git/refs/heads/main").path(percentEncoded: false)]))
        for (name, paths) in events {
            runner.reset()
            let sample = await LoadSample.measure {
                await project.refreshGit(.paths(paths))
                await runner.settle()
            }
            print("BENCH Event: \(name), with its checks, \(label): \(sample.line); \(runner.summary)")
        }
    }

    // MARK: - Repository

    /// A point lldb stops at between counted steps.
    @inline(never)
    private nonisolated static func benchMark(_ label: String) {
        print("BENCH mark: \(label)")
    }

    /// Commits 1000 files, then makes 500 branches, each one commit off `main`, with one `git fast-import`.
    private static func fill(_ repo: URL, disk: DiskWorkspaces) async throws {
        for index in 0..<files {
            let lines = (0..<30).map { "line \($0) of file \(index)" }.joined(separator: "\n") + "\n"
            try disk.write("src/m\(index % 25)/f\(index).txt", lines, in: repo)
        }
        let main = try await disk.commitAll("files", in: repo)
        var stream = ""
        for index in 0..<branches {
            let text = "branch \(index)\n"
            let message = "branch \(index)"
            stream += """
                commit refs/heads/feature/b-\(index)
                committer Test Author <author@example.com> \(1_700_000_000 + index) +0000
                data \(message.utf8.count)
                \(message)
                from \(main)
                M 100644 inline branches/b-\(index).txt
                data \(text.utf8.count)
                \(text)

                """
        }
        let result = try await disk.runner.run(
            ProcessRequest(
                executable: "git",
                arguments: ["fast-import", "--quiet"],
                currentDirectory: repo,
                input: Data(stream.utf8)
            )
        )
        #expect(result.succeeded, "\(result.stderrText)")
    }

    /// Edits every tracked file of the main checkout: 1000 changed files.
    private static func changeMainFiles(_ repo: URL, disk: DiskWorkspaces) async throws {
        for index in 0..<files {
            let file = repo.appending(path: "src/m\(index % 25)/f\(index).txt")
            let handle = try FileHandle(forWritingTo: file)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("changed\n".utf8))
            try handle.close()
        }
    }

    /// Adds a Claude subagent's copy with one commit of its own and three edited files.
    private static func addAgentCopy(_ index: Int, disk: DiskWorkspaces, repo: URL) async throws -> URL {
        let copy = try await disk.addClaudeCopy("agent-\(index)", base: "main", in: repo)
        try await addWork(index, in: copy, disk: disk)
        return copy
    }

    /// Adds a workspace on `ws-<index>` in the workspaces folder, with work like an agent's copy's.
    private static func addWorkspace(_ index: Int, in folder: URL, disk: DiskWorkspaces, repo: URL) async throws {
        let path = folder.appending(path: "ws-\(index)", directoryHint: .isDirectory)
        try await disk.git(
            "worktree",
            "add",
            "--quiet",
            "-b",
            "ws-\(index)",
            path.path(percentEncoded: false),
            "main",
            in: repo
        )
        try await addWork(index, in: path, disk: disk)
    }

    private static func addWork(_ index: Int, in folder: URL, disk: DiskWorkspaces) async throws {
        try disk.write("work/own-\(index).txt", "own work \(index)\n", in: folder)
        try await disk.commitAll("work \(index)", in: folder)
        for file in 0..<3 {
            try disk.write("src/m0/f\(file * 25).txt", "edited by \(index)\n", in: folder)
        }
    }
}
