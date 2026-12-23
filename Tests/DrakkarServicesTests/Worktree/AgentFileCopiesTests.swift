import DrakkarCore
import DrakkarHostDarwin
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

/// The main checkout's ignored `CLAUDE.md` and the contents of its ignored `.claude/` reach a new
/// workspace as its own copies with a snapshot in its gitdir, and every removal leaves the main
/// checkout's files alone.
@Suite("Agent file copies", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct AgentFileCopiesTests {
    let manager = GitWorktreeManager(
        git: TempRepository.client,
        workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent),
        runner: TempRepository.appRunner,
        shell: "/bin/sh"
    )

    private static let instructions = "Project rules\n"
    private static let skill = "---\nname: build\n---\n"

    /// A repository that keeps `CLAUDE.md` and `.claude/` out of git, as Drakkar's own does, with both on disk.
    private func ignoringProject() async throws -> (TempRepository, WorktreeLayout) {
        let repo = try await TempRepository()
        try repo.write(".gitignore", "CLAUDE.md\n.claude/\n")
        try repo.write("README.md", "readme\n")
        try await repo.commitAll("init")
        try repo.write("CLAUDE.md", Self.instructions)
        try repo.write(".claude/skills/build/SKILL.md", Self.skill)
        try repo.write(".claude/settings.local.json", "{}\n")
        try repo.write(".claude/worktrees/agent-old/file.txt", "old copy\n")
        return (repo, try await layout(of: repo))
    }

    private func layout(of repo: TempRepository) async throws -> WorktreeLayout {
        var settings = Settings()
        settings.worktreesFolder = repo.sibling("root").path(percentEncoded: false)
        return try await manager.layout(for: repo.url, settings: settings)
    }

    private func create(
        _ options: WorkspaceOptions = WorkspaceOptions(),
        in repo: TempRepository,
        layout: WorktreeLayout
    ) async throws -> CreatedWorkspace {
        try await manager.create(
            options,
            in: repo.url,
            layout: layout,
            preferences: ProjectPreferences(root: repo.url),
            progress: nil
        )
    }

    private static func isLink(_ name: String, in folder: URL) -> Bool {
        var info = stat()
        return lstat(folder.appending(path: name).path(percentEncoded: false), &info) == 0
            && (info.st_mode & S_IFMT) == S_IFLNK
    }

    private static func isFolder(_ name: String, in folder: URL) -> Bool {
        var info = stat()
        return lstat(folder.appending(path: name).path(percentEncoded: false), &info) == 0
            && (info.st_mode & S_IFMT) == S_IFDIR
    }

    private static func excludeLines(of repo: TempRepository) async throws -> [Substring] {
        let exclude = try await repo.git("rev-parse", "--path-format=absolute", "--git-path", "info/exclude")
        return ((try? String(contentsOfFile: exclude, encoding: .utf8)) ?? "").split(separator: "\n")
    }

    private static func snapshot(of workspace: URL) async throws -> URL {
        let store = try await TempRepository.git(
            ["rev-parse", "--path-format=absolute", "--git-path", AgentFilesRecord.folderName],
            in: workspace
        )
        return URL(filePath: store, directoryHint: .isDirectory).appending(path: AgentFilesRecord.snapshotFolder)
    }

    /// The main checkout's files are all still there, with their contents.
    private static func expectMainIntact(_ repo: TempRepository) {
        #expect(repo.read("CLAUDE.md") == instructions)
        #expect(repo.read(".claude/skills/build/SKILL.md") == skill)
        #expect(repo.read(".claude/settings.local.json") == "{}\n")
        #expect(repo.read(".claude/worktrees/agent-old/file.txt") == "old copy\n")
    }

    @Test("A new workspace gets its own CLAUDE.md and .claude entries, a snapshot of them, and stays clean")
    func copiesIgnored() async throws {
        let (repo, layout) = try await ignoringProject()
        let created = try await create(in: repo, layout: layout)
        let path = created.workspace.path
        #expect(!Self.isLink("CLAUDE.md", in: path))
        #expect(Self.isFolder(".claude/skills", in: path))
        #expect(repo.read("CLAUDE.md", in: path) == Self.instructions)
        #expect(repo.read(".claude/skills/build/SKILL.md", in: path) == Self.skill)
        // Claude Code's own copies stay the main checkout's.
        #expect(!repo.exists(".claude/worktrees", in: path))
        #expect(created.failedCopies.isEmpty)
        #expect(try await repo.git("status", "--porcelain", in: path).isEmpty)
        #expect(try await repo.git("status", "--porcelain").isEmpty)
        let exclude = try await Self.excludeLines(of: repo)
        #expect(!exclude.contains("/.claude") && !exclude.contains("/CLAUDE.md"))

        let snapshot = try await Self.snapshot(of: path)
        #expect(repo.read("CLAUDE.md", in: snapshot) == Self.instructions)
        #expect(repo.read(".claude/skills/build/SKILL.md", in: snapshot) == Self.skill)
        #expect(!repo.exists(".claude/settings.local.json", in: snapshot))
        #expect(!repo.exists(".claude/worktrees", in: snapshot))
        let record = try #require(await AgentFilesSync(git: TempRepository.client).record(of: path))
        #expect(record.agent == "claude")
        #expect(AgentFilesSync.samePlace(record.base, repo.url))
        #expect(record.copyTip == (try await repo.git("rev-parse", "HEAD")))
        #expect(record.baseTip == record.copyTip)
    }

    @Test("Writing a skill in the workspace leaves the main checkout's; so does settings.local.json")
    func editsStayInTheCopy() async throws {
        let (repo, layout) = try await ignoringProject()
        let created = try await create(in: repo, layout: layout)
        let path = created.workspace.path
        #expect(created.copied.files == 1)
        try repo.write(".claude/settings.local.json", #"{"env": {"PORT": "41000"}}"#, in: path)
        try repo.write(".claude/skills/build/SKILL.md", "agent's\n", in: path)
        try repo.write("CLAUDE.md", "agent's rules\n", in: path)
        Self.expectMainIntact(repo)
    }

    @Test("A child workspace takes its parent workspace's own files")
    func childTakesParents() async throws {
        let (repo, layout) = try await ignoringProject()
        let parent = try await create(in: repo, layout: layout).workspace
        try repo.write(".claude/skills/build/SKILL.md", "parent's\n", in: parent.path)
        let child = try await create(
            WorkspaceOptions(base: parent.branch ?? "HEAD", parent: parent.path, parentBranch: parent.branch),
            in: repo,
            layout: layout
        ).workspace
        #expect(repo.read(".claude/skills/build/SKILL.md", in: child.path) == "parent's\n")
        let record = try #require(await AgentFilesSync(git: TempRepository.client).record(of: child.path))
        #expect(AgentFilesSync.samePlace(record.base, parent.path))
        Self.expectMainIntact(repo)
    }

    @Test("A workspace made from another one's branch takes its files, and its merge takes them to the main checkout")
    func startsFromAnotherWorkspace() async throws {
        let (repo, layout) = try await ignoringProject()
        try repo.write(".claude/rules.md", "old\n")
        let first = try await create(in: repo, layout: layout).workspace
        try repo.write(".claude/skills/build/SKILL.md", "first's\n", in: first.path)
        try repo.write("first.txt", "first\n", in: first.path)
        try await TempRepository.git(["add", "first.txt"], in: first.path)
        try await TempRepository.git(["commit", "--quiet", "-m", "first"], in: first.path)
        try repo.write(".claude/rules.md", "new\n")

        let branch = try #require(first.branch)
        let second = try await create(WorkspaceOptions(base: branch), in: repo, layout: layout).workspace
        #expect(repo.read(".claude/skills/build/SKILL.md", in: second.path) == "first's\n")
        #expect(repo.read(".claude/rules.md", in: second.path) == "old\n")
        let sync = AgentFilesSync(git: TempRepository.client)
        let record = try #require(await sync.record(of: second.path))
        #expect(AgentFilesSync.samePlace(record.base, repo.url))
        #expect(record.baseTip == (try await repo.git("rev-parse", "HEAD")))

        try repo.write("second.txt", "second\n", in: second.path)
        try await TempRepository.git(["add", "second.txt"], in: second.path)
        try await TempRepository.git(["commit", "--quiet", "-m", "second"], in: second.path)
        try await repo.git("merge", "--quiet", "--no-edit", second.branch ?? "")
        let check = await sync.check(second.path, base: AgentFilesBase(folder: repo.url, ref: "HEAD"), mergedTip: nil)
        guard case .carried(let carry) = check else {
            Issue.record("Nothing carried: \(check)")
            return
        }
        #expect(carry.carried.map(\.path) == [".claude/skills/build/SKILL.md"])
        #expect(carry.conflicts.isEmpty)
        #expect(repo.read(".claude/rules.md") == "new\n")
        #expect(repo.read(".claude/skills/build/SKILL.md") == "first's\n")
    }

    @Test("A branch that tracks part of .claude gets nothing there, and new files in it show in status")
    func trackedClaudeFolder() async throws {
        let (repo, layout) = try await ignoringProject()
        try await repo.git("switch", "--quiet", "-c", "keeps")
        try repo.write(".gitignore", "CLAUDE.md\n")
        try repo.write(".claude/agents/reviewer.md", "tracked\n")
        try await repo.git("add", ".gitignore", ".claude/agents/reviewer.md")
        try await repo.git("commit", "--quiet", "-m", "track an agent")
        try await repo.git("switch", "--quiet", "main")

        let path = try await create(WorkspaceOptions(base: "keeps"), in: repo, layout: layout).workspace.path
        #expect(repo.read(".claude/agents/reviewer.md", in: path) == "tracked\n")
        #expect(!repo.exists(".claude/skills", in: path))
        try repo.write(".claude/agents/new.md", "agent's\n", in: path)
        let changes = try await TempRepository.client.status(in: path).changes.map(\.path)
        #expect(changes.contains(".claude/agents/new.md"))
        let record = try #require(await AgentFilesSync(git: TempRepository.client).record(of: path))
        #expect(record.roots == ["CLAUDE.md"])
    }

    @Test("A child of a synced workspace syncs with it even when git fails to name the workspace's gitdir")
    func childSyncsWhenGitFails() async throws {
        let (repo, layout) = try await ignoringProject()
        let parent = try await create(in: repo, layout: layout).workspace
        try repo.write(".claude/skills/build/SKILL.md", "parent's\n", in: parent.path)
        let child = repo.sibling("child")
        try await repo.git(
            "worktree",
            "add",
            "--quiet",
            "-b",
            "child",
            child.path(percentEncoded: false),
            parent.branch ?? "HEAD"
        )
        let git = try FailingGit(
            in: repo.sibling("failing-git"),
            failing: "-C \(PathKey.real(standardizing: parent.path)) rev-parse --absolute-git-dir"
        )
        await AgentFileCopies.provide(
            from: parent.path,
            into: child,
            roots: ClaudeAgent.files.roots,
            files: ClaudeAgent.files,
            platform: DarwinPlatform(processes: git)
        )
        #expect(repo.read(".claude/skills/build/SKILL.md", in: child) == "parent's\n")
        let record = try #require(await AgentFilesSync(git: TempRepository.client).record(of: child))
        #expect(AgentFilesSync.samePlace(record.base, parent.path))
    }

    @Test("A git that fails leaves its root out and fails the run, saying why; the other roots are synced")
    func failedGitFailsTheRun() async throws {
        let (repo, _) = try await ignoringProject()
        let workspace = repo.sibling("by hand")
        try await repo.git("worktree", "add", "--quiet", "-b", "by-hand", workspace.path(percentEncoded: false))
        let git = try FailingGit(
            in: repo.sibling("failing-git"),
            failing: "-C \(PathKey.real(standardizing: repo.url)) check-ignore -q -- .claude"
        )
        await AgentFileCopies.provide(
            from: repo.url,
            into: workspace,
            roots: ClaudeAgent.files.roots,
            files: ClaudeAgent.files,
            platform: DarwinPlatform(processes: git)
        )
        let run = try #require(git.results.withLock { $0.last })
        #expect(!run.succeeded)
        #expect(run.stderrText.contains(FailingGit.failure))
        #expect(repo.read("CLAUDE.md", in: workspace) == Self.instructions)
        #expect(!repo.exists(".claude", in: workspace))
        let record = try #require(await AgentFilesSync(git: TempRepository.client).record(of: workspace))
        #expect(record.roots == ["CLAUDE.md"])
    }

    @Test("A tracked CLAUDE.md is left as checked out; what the main checkout lacks or git sees is not copied")
    func leavesTrackedAndUnignored() async throws {
        let repo = try await TempRepository()
        try repo.write("CLAUDE.md", "committed\n")
        try await repo.commitAll("init")
        try repo.write("CLAUDE.md", "edited in main\n")
        // Untracked but not ignored: Drakkar must not guess it belongs out of git.
        try repo.write(".claude/skills/build/SKILL.md", Self.skill)
        let path = try await create(in: repo, layout: try await layout(of: repo)).workspace.path
        #expect(repo.read("CLAUDE.md", in: path) == "committed\n")
        #expect(!repo.exists(".claude", in: path))
        #expect(await AgentFilesSync(git: TempRepository.client).record(of: path) == nil)

        let bare = try await TempRepository()
        try bare.write(".gitignore", "CLAUDE.md\n.claude/\n")
        try await bare.commitAll("init")
        let empty = try await create(in: bare, layout: try await layout(of: bare)).workspace.path
        #expect(!bare.exists("CLAUDE.md", in: empty))
        #expect(!bare.exists(".claude", in: empty))
    }

    @Test("What the copy already has is kept; the copies fill in the rest")
    func keepsExisting() async throws {
        let (repo, _) = try await ignoringProject()
        let workspace = repo.sibling("by hand")
        try await repo.git("worktree", "add", "--quiet", "-b", "by-hand", workspace.path(percentEncoded: false))
        try repo.write(".claude/skills/own.md", "mine\n", in: workspace)
        await AgentFileCopies.provide(
            from: repo.url,
            into: workspace,
            roots: ClaudeAgent.files.roots,
            files: ClaudeAgent.files,
            platform: DarwinPlatform(processes: TempRepository.appRunner)
        )
        #expect(repo.read(".claude/skills/own.md", in: workspace) == "mine\n")
        #expect(!repo.exists(".claude/skills/build", in: workspace))
        #expect(repo.read("CLAUDE.md", in: workspace) == Self.instructions)
    }

    @Test("Files the project copies stay the copy step's; nothing is copied through a link")
    func copyStepFirst() async throws {
        let (repo, layout) = try await ignoringProject()
        try repo.write(".worktreeinclude", ".claude/agents/\nCLAUDE.md\n")
        try await repo.commitAll("include")
        try repo.write(".claude/agents/reviewer.md", "agent\n")
        let created = try await create(in: repo, layout: layout)
        let path = created.workspace.path
        #expect(created.failedCopies.isEmpty)
        #expect(Self.isFolder(".claude/agents", in: path))
        #expect(repo.read("CLAUDE.md", in: path) == Self.instructions)
        #expect(Self.isFolder(".claude/skills", in: path))
        #expect(!WorkspaceFileCopier.passesThroughLink(".claude/skills/build/SKILL.md", in: path))
        Self.expectMainIntact(repo)
    }

    @Test("Delete to the trash and the purge leave the main checkout's files")
    func trashAndPurgeKeepMain() async throws {
        let (repo, layout) = try await ignoringProject()
        let path = try await create(in: repo, layout: layout).workspace.path
        try repo.write(".claude/skills/build/SKILL.md", "agent's\n", in: path)
        let result = await manager.remove(
            plan: [.remove(path, force: .none)],
            in: repo.url,
            preferences: ProjectPreferences(root: repo.url),
            trash: TrashRequest(root: repo.sibling("root"), batch: UUID()),
            projects: nil
        )
        #expect(result.completed)
        let record = try #require(result.trashed.first)
        #expect(repo.read(".claude/skills/build/SKILL.md", in: record.trashedFolder) == "agent's\n")
        try await WorktreeTrash.erase(record)
        #expect(!FileManager.default.fileExists(atPath: record.trashedFolder.path(percentEncoded: false)))
        Self.expectMainIntact(repo)
    }

    @Test("Delete without the trash and a forced git removal leave the main checkout's files")
    func gitRemoveKeepsMain() async throws {
        let (repo, layout) = try await ignoringProject()
        let first = try await create(in: repo, layout: layout).workspace.path
        let plain = await manager.remove(
            plan: [.remove(first, force: .none)],
            in: repo.url,
            preferences: ProjectPreferences(root: repo.url),
            trash: nil,
            projects: nil
        )
        #expect(plain.completed)
        #expect(!FileManager.default.fileExists(atPath: first.path(percentEncoded: false)))
        Self.expectMainIntact(repo)

        let second = try await create(in: repo, layout: layout).workspace.path
        try repo.write("new.txt", "work\n", in: second)
        try await TempRepository.client.removeWorktree(at: second, force: .dirty, in: repo.url)
        #expect(!FileManager.default.fileExists(atPath: second.path(percentEncoded: false)))
        Self.expectMainIntact(repo)
    }

    @Test("A workspace made with links before keeps working and removing it never follows them")
    func linkedWorkspaceStays() async throws {
        let (repo, _) = try await ignoringProject()
        let workspace = repo.sibling("linked")
        try await repo.git("worktree", "add", "--quiet", "-b", "linked", workspace.path(percentEncoded: false))
        try FileManager.default.createDirectory(
            at: workspace.appending(path: ".claude"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            atPath: workspace.path(percentEncoded: false) + "/.claude/skills",
            withDestinationPath: repo.url.path(percentEncoded: false) + "/.claude/skills"
        )
        try FileManager.default.createSymbolicLink(
            atPath: workspace.path(percentEncoded: false) + "/CLAUDE.md",
            withDestinationPath: repo.url.path(percentEncoded: false) + "/CLAUDE.md"
        )
        #expect(repo.read(".claude/skills/build/SKILL.md", in: workspace) == Self.skill)
        let sync = AgentFilesSync(git: TempRepository.client)
        let base = AgentFilesBase(folder: repo.url, ref: "main")
        #expect(await sync.check(workspace, base: base, mergedTip: nil) == .notSynced)
        #expect(await sync.summary(of: workspace) == .notSynced)
        try await TempRepository.client.removeWorktree(at: workspace, force: .dirty, in: repo.url)
        Self.expectMainIntact(repo)
    }

    @Test("Synced lines of the project, nested and with spaces, are copied with their folders and synced")
    func customRoots() async throws {
        let repo = try await TempRepository()
        try repo.write(".gitignore", "docs/private notes/\nmy notes.md\n")
        try repo.write("docs/readme.md", "readme\n")
        try await repo.commitAll("init")
        try repo.write("docs/private notes/plan.md", "plan\n")
        try repo.write("my notes.md", "notes\n")
        let layout = try await layout(of: repo)
        var preferences = ProjectPreferences(root: repo.url)
        preferences.syncPaths = ["docs/private notes", "my notes.md"]
        let path = try await manager.create(
            WorkspaceOptions(),
            in: repo.url,
            layout: layout,
            preferences: preferences,
            progress: nil
        ).workspace.path

        #expect(repo.read("docs/private notes/plan.md", in: path) == "plan\n")
        #expect(repo.read("my notes.md", in: path) == "notes\n")
        let snapshot = try await Self.snapshot(of: path)
        let snapshotted = snapshot.appending(path: "docs/private notes/plan.md").path(percentEncoded: false)
        #expect(FileManager.default.fileExists(atPath: snapshotted))
        let sync = AgentFilesSync(git: TempRepository.client)
        let record = try #require(await sync.record(of: path))
        #expect(record.roots == ["docs/private notes", "my notes.md"])
        #expect(try await TempRepository.client.status(in: path).changes.isEmpty)

        try repo.write("docs/private notes/plan.md", "plan\nmore\n", in: path)
        try repo.write("my notes.md", "notes\nmore\n", in: path)
        let changes = try await sync.copyChanges(of: path)
        #expect(changes?.map(\.path) == ["docs/private notes/plan.md", "my notes.md"])
        #expect(repo.read("my notes.md") == "notes\n")
    }

    @Test("A synced root under a folder that is a link in the workspace is not given: it would land outside")
    func rootThroughLinkSkipped() async throws {
        let repo = try await TempRepository()
        try repo.write(".gitignore", "private/\n")
        try await repo.commitAll("init")
        try repo.write("docs/private/plan.md", "plan\n")
        let outside = repo.sibling("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let workspace = repo.sibling("by hand")
        try await repo.git("worktree", "add", "--quiet", "-b", "by-hand", workspace.path(percentEncoded: false))
        try FileManager.default.createSymbolicLink(
            atPath: workspace.path(percentEncoded: false) + "/docs",
            withDestinationPath: outside.path(percentEncoded: false)
        )
        await AgentFileCopies.provide(
            from: repo.url,
            into: workspace,
            roots: ["docs/private"],
            files: ClaudeAgent.files,
            platform: DarwinPlatform(processes: TempRepository.appRunner)
        )
        #expect(!FileManager.default.fileExists(atPath: outside.appending(path: "private").path(percentEncoded: false)))
    }

    @Test("Uncommitted work in a workspace shows as before, and only it")
    func dirtyStillSeen() async throws {
        let (repo, layout) = try await ignoringProject()
        let path = try await create(in: repo, layout: layout).workspace.path
        try repo.write("new.txt", "work\n", in: path)
        let changes = try await TempRepository.client.status(in: path).changes.map(\.path)
        #expect(changes == ["new.txt"])
    }
}

/// The app's runner with a `git` first on `PATH` that fails the one call it is given, as a git that cannot start
/// under load does, and passes every other to the real one; keeps what each run gave.
private final class FailingGit: ProcessRunner {
    static let failure = "fatal: failing as the test asks"

    let results = Mutex<[ProcessResult]>([])
    private let path: String

    /// - Parameters:
    ///   - folder: Where its `git` goes; made here.
    ///   - call: The arguments, from the start, of the calls that fail.
    /// - Throws: When no real `git` is on `PATH` or the folder or its script cannot be written.
    init(in folder: URL, failing call: String) throws {
        let path = TempRepository.environment["PATH"] ?? ""
        let real = try #require(
            path.split(separator: ":").map { "\($0)/git" }.first { FileManager.default.isExecutableFile(atPath: $0) }
        )
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let shim = folder.appending(path: "git")
        let script = """
            #!/bin/sh
            case "$*" in
              '\(call)'*) echo '\(Self.failure)' >&2; exit 128 ;;
            esac
            exec '\(real)' "$@"

            """
        try script.write(to: shim, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: shim.path(percentEncoded: false)
        )
        self.path = folder.path(percentEncoded: false) + ":" + path
    }

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        let result = try await TempRepository.appRunner.run(withShim(request))
        results.withLock { $0.append(result) }
        return result
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        TempRepository.appRunner.stream(withShim(request))
    }

    private func withShim(_ request: ProcessRequest) -> ProcessRequest {
        var request = request
        request.environment["PATH"] = path
        return request
    }
}
