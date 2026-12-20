import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Agents' copies kept out of the main checkout on real repositories: the `info/exclude` lines
/// Drakkar writes, git status, the Files tree and Open file, and where the `worktree-create` hook
/// puts a copy for each Location.
@Suite("Agent copy exclusions end to end", .serialized, .hangGuard)
@MainActor
struct AgentCopyExclusionTests {
    private func excludeText(of repo: URL) throws -> String {
        try String(contentsOf: repo.appending(path: ".git/info/exclude"), encoding: .utf8)
    }

    private func count(_ line: String, in text: String) -> Int {
        text.split(separator: "\n", omittingEmptySubsequences: false).filter { $0 == line }.count
    }

    /// The Files store of the main checkout on the real disk, loaded.
    private func filesStore(of project: ProjectStore, disk: DiskWorkspaces) async -> FilesStore {
        let store = FilesStore(
            project: project,
            services: FilesServices(
                files: DiskFiles(runner: disk.runner),
                languageServers: { _ in NoLanguageServers() }
            )
        )
        store.start()
        #expect(await eventually { store.listings[store.copyPath]?.isLoaded == true })
        return store
    }

    /// Runs the real `worktree-create` hook as Claude Code does for an agent in `tab`, from `cwd`.
    private func runCreateHook(
        disk: DiskWorkspaces,
        project: ProjectStore,
        tab: TabModel,
        cwd: URL,
        name: String
    ) async throws -> URL {
        let scripts = try WorktreeHooks.write(
            in: disk.base.appending(path: "support", directoryHint: .isDirectory)
        )
        let input = try JSONSerialization.data(withJSONObject: [
            "session_id": "3a651bcb-7015-4a40-884c-756d61ef59d2", "cwd": cwd.path(percentEncoded: false),
            "hook_event_name": "WorktreeCreate", "name": name,
        ])
        let result = try await disk.runner.run(
            ProcessRequest(
                executable: scripts.create.path(percentEncoded: false),
                environment: project.worktrees.workspaceEnvironment(of: tab),
                input: input
            )
        )
        #expect(result.succeeded, "\(result.stderrText)")
        let path = result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(filePath: PathKey.real(URL(filePath: path)), directoryHint: .isDirectory)
    }

    private func isInside(_ url: URL, _ folder: URL) -> Bool {
        (PathKey.normalized(url) + "/").hasPrefix(PathKey.normalized(folder) + "/")
    }

    // MARK: - info/exclude

    @Test("Opening adds /.claude/worktrees/ once after the user's lines; refreshes and a new workspace keep one")
    func addedOnceAfterUserLines() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try disk.write(".git/info/exclude", "# mine\n*.log", in: repo)
        let project = await disk.open(repo)
        #expect(try excludeText(of: repo) == "# mine\n*.log\n/.claude/worktrees/\n")

        await project.refreshRepository()
        _ = try await disk.newWorkspace(in: project)
        await project.refreshRepository()
        await disk.relaunch()
        let reopened = await disk.open(repo)
        await reopened.refreshRepository()
        #expect(try excludeText(of: repo) == "# mine\n*.log\n/.claude/worktrees/\n")
    }

    @Test("A line the user wrote in another spelling, trailing spaces included, is not added again")
    func equivalentSpellings() async throws {
        let spellings = [".claude/worktrees", "/.claude/worktrees", ".claude/worktrees/", "/.claude/worktrees/   "]
        let disk = try await DiskWorkspaces(repositories: spellings.indices.map { "repo\($0)" })
        for (index, spelling) in spellings.enumerated() {
            let repo = disk.repo("repo\(index)")
            let text = "# mine\n\(spelling)\nbuild/\n"
            try disk.write(".git/info/exclude", text, in: repo)
            _ = await disk.open(repo)
            #expect(try excludeText(of: repo) == text, "\(spelling)")
        }
    }

    @Test("A repository without info/ gets the folder and a file with the one line")
    func missingInfoFolder() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try FileManager.default.removeItem(at: repo.appending(path: ".git/info"))
        _ = await disk.open(repo)
        #expect(try excludeText(of: repo) == "/.claude/worktrees/\n")
    }

    @Test("An info/exclude that is not text is left alone and opening still works")
    func unreadableExclude() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let binary = Data([0xFF, 0xFE, 0x00, 0x80])
        try binary.write(to: repo.appending(path: ".git/info/exclude"))
        let project = await disk.open(repo)
        #expect(try Data(contentsOf: repo.appending(path: ".git/info/exclude")) == binary)
        #expect(project.repository == .git(hasCommits: true))
        _ = try await disk.newWorkspace(in: project)
        #expect(try Data(contentsOf: repo.appending(path: ".git/info/exclude")) == binary)
    }

    // MARK: - Main checkout

    @Test("Claude copies with work stay out of the main checkout's status, Files tree and Open file")
    func copiesOutOfMainCheckout() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        // A tracked file in .claude/, as in a project with committed skills.
        try disk.write(".claude/settings.json", "{}\n", in: repo)
        let head = try await disk.commitAll("settings", in: repo)
        let copy = try await disk.addClaudeCopy("agent-a1", base: head, in: repo)
        try disk.write("shared.txt", "changed\n", in: copy)
        try disk.write("draft.txt", "draft\n", in: copy)
        let project = await disk.open(repo)
        #expect(project.agentWorktrees(of: project.main).map(\.folderName) == ["agent-a1"])
        #expect(project.gitState.uncommittedCount == 0)
        #expect(try await disk.git("status", "--porcelain", in: repo).isEmpty)

        let store = await filesStore(of: project, disk: disk)
        let listing = try #require(store.listings[store.copyPath])
        #expect(!listing.files.contains { $0.hasPrefix(".claude/worktrees") })
        store.expandAll()
        #expect(await eventually { store.rows.contains { $0.path == ".claude/settings.json" } })
        #expect(!store.rows.contains { $0.path.hasPrefix(".claude/worktrees") })
        store.filter = .changes
        #expect(store.rows.isEmpty)
        store.filter = .project

        // Read once the copy is listed, without and with Include excluded.
        #expect(await eventually { store.ignoredFiles[store.copyPath] != nil })
        #expect(!(store.ignoredFiles[store.copyPath] ?? []).contains { $0.hasPrefix(".claude/worktrees") })
        store.setQuickOpenIncludesExcluded(true, in: store.copyPath)
        await store.treeListings.ignoredFilesTasks[store.copyPath]?.value
        #expect(!(store.ignoredFiles[store.copyPath] ?? []).contains { $0.hasPrefix(".claude/worktrees") })
    }

    // MARK: - Where copies go

    @Test("With the Location outside, workspaces and subagents' copies stay outside and the repository stays clean")
    func outsideLocation() async throws {
        let disk = try await DiskWorkspaces()
        await disk.app.start(launchDirectory: nil)
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        #expect(!isInside(workspace.path, repo))
        let tab = project.tabState.addTab(in: workspace.path, kind: .shell, start: nil)
        let folder = try #require(project.worktrees.workspaceEnvironment(of: tab)[WorkspaceEnvironment.agentWorktrees])
        #expect(folder.hasSuffix("/agents/ws-1"))
        #expect(!isInside(URL(filePath: folder, directoryHint: .isDirectory), repo))

        let copy = try await runCreateHook(
            disk: disk,
            project: project,
            tab: tab,
            cwd: workspace.path,
            name: "agent-a1234567"
        )
        #expect(!isInside(copy, repo) && !isInside(copy, workspace.path))
        #expect(try await disk.git("status", "--porcelain", "--ignored", in: repo).isEmpty)
        #expect(try await disk.git("status", "--porcelain", in: workspace.path).isEmpty)
        await project.refreshGit()
        #expect(project.gitState.uncommittedCount == 0)
        #expect(project.agentWorktrees(of: workspace).map(\.folderName) == ["agent-a1234567"])
    }

    @Test("A Location inside the repository is kept out of its status, Files and Open file, copies included")
    func locationInsideRepository() async throws {
        let disk = try await DiskWorkspaces()
        await disk.app.start(launchDirectory: nil)
        let repo = disk.repo()
        var settings = Settings()
        settings.worktreesFolder = repo.appending(path: "wt").path(percentEncoded: false)
        await disk.app.appSettings.save(settings)
        let project = await disk.open(repo)
        let tab = project.tabState.addTab(in: project.main.path, kind: .shell, start: nil)
        // A subagent's copy made before any workspace: only opening the project has run.
        let copy = try await runCreateHook(
            disk: disk,
            project: project,
            tab: tab,
            cwd: repo,
            name: "agent-a7654321"
        )
        #expect(isInside(copy, repo.appending(path: "wt")))
        #expect(try await disk.git("status", "--porcelain", in: repo).isEmpty)

        let workspace = try await disk.newWorkspace(in: project)
        #expect(isInside(workspace.path, repo.appending(path: "wt")))
        #expect(try await disk.git("status", "--porcelain", in: repo).isEmpty)
        #expect(count("/wt/", in: try excludeText(of: repo)) == 1)
        await project.refreshGit()
        #expect(project.gitState.uncommittedCount == 0)

        let store = await filesStore(of: project, disk: disk)
        #expect(store.listings[store.copyPath]?.files.contains { $0.hasPrefix("wt/") } == false)
        #expect(!store.rows.contains { $0.name == "wt" })
    }

    @Test("In-repository workspaces send subagents' copies to .claude/worktrees, kept out of status")
    func inRepositoryLayoutFallsBack() async throws {
        let disk = try await DiskWorkspaces()
        await disk.app.start(launchDirectory: nil)
        let repo = disk.repo()
        var settings = Settings()
        settings.worktreesFolder = ".worktrees"
        await disk.app.appSettings.save(settings)
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        let tab = project.tabState.addTab(in: workspace.path, kind: .shell, start: nil)
        #expect(project.worktrees.workspaceEnvironment(of: tab)[WorkspaceEnvironment.agentWorktrees] == nil)

        let copy = try await runCreateHook(
            disk: disk,
            project: project,
            tab: tab,
            cwd: workspace.path,
            name: "agent-a1111111"
        )
        #expect(
            PathKey.normalized(copy) == PathKey.normalized(repo.appending(path: ".claude/worktrees/agent-a1111111"))
        )
        try disk.write("draft.txt", "draft\n", in: copy)
        #expect(try await disk.git("status", "--porcelain", in: repo).isEmpty)
        let exclude = try excludeText(of: repo)
        #expect(count("/.claude/worktrees/", in: exclude) == 1 && count("/.worktrees/", in: exclude) == 1)
        await project.refreshGit()
        #expect(project.gitState.uncommittedCount == 0)
        #expect(project.agentWorktrees(of: workspace).map(\.folderName) == ["agent-a1111111"])
    }
}
