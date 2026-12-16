import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// `FileProbe` on the real disk.
private struct DiskProbe: FileProbe {
    func kind(of url: URL) -> FileKind? {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isFolder) else {
            return nil
        }
        return isFolder.boolValue ? .folder : .file
    }

    func nestedRepositories(in folder: URL) async -> [URL] {
        HostFileProbe.byName(NestedRepositories.firstLevel(in: folder))
    }
}

/// A repository on disk with one workspace, opened in an app store on the real git client.
///
/// Git runs without the user's and the system's config, so hooks and signing on the Mac do not
/// change what the tests see.
@MainActor
private final class DiskRepository {
    static let environment: [String: String] = {
        var environment = TestEnvironment.inherited
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_AUTHOR_NAME"] = "Test Author"
        environment["GIT_AUTHOR_EMAIL"] = "author@example.com"
        environment["GIT_COMMITTER_NAME"] = "Test Author"
        environment["GIT_COMMITTER_EMAIL"] = "author@example.com"
        return environment
    }()

    let base: URL
    let root: URL
    let workspaceRoot: URL
    let runner = SystemProcessRunner(environment: DiskRepository.environment)
    let client: CLIGitClient
    let app: AppStore

    init() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-commit-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // git prints real paths; /var is a symlink to /private/var, which Foundation keeps.
        let real =
            realpath(folder.path(percentEncoded: false), nil).map { path in
                defer { free(path) }
                return String(cString: path)
            } ?? folder.path(percentEncoded: false)
        base = URL(filePath: real, directoryHint: .isDirectory)
        root = base.appending(path: "repo", directoryHint: .isDirectory)
        workspaceRoot = root.appending(path: ".worktrees/ws-1", directoryHint: .isDirectory)
        client = CLIGitClient(runner: runner)
        // Everything under `base`: the trash sweep and the inventory would otherwise reach the
        // user's own ~/.drakkar and ~/.claude.
        let claudeHome = ClaudeHome(root: base.appending(path: "claude", directoryHint: .isDirectory))
        app = AppStore(
            services: StoreServices(
                git: client,
                fetcher: RepositoryFetcher(git: client),
                worktrees: GitWorktreeManager(
                    git: client,
                    workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent),
                    runner: runner,
                    shell: "/bin/zsh",
                    home: base
                ),
                adapters: AgentAdapterSet([
                    ClaudeAdapter(
                        locator: FakeLocator(),
                        writeHookFiles: { _, _ in HookFiles(settings: URL(filePath: "/hooks.json")) }
                    )
                ]),
                hookServer: FakeHookServer(),
                sessions: FakeSessions(),
                settings: FakeSettings(),
                appState: FakeAppState(),
                notifier: FakeNotifier(),
                fileWatcher: FakeWatcher(),
                folderWatcher: FakeWatcher(),
                files: DiskProbe(),
                workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent),
                agentFiles: AgentFilesSync.onThisMac,
                environment: [:],
                inventory: DiskWorktreeInventory.onThisMac(git: client, claude: claudeHome, home: base),
                occupancy: FakeOccupancy(),
                commandLines: DarwinProcessTable(),
                leftBehind: MachineProcesses.onThisMac(claude: claudeHome),
                workspaceFiles: LocalWorkspaceFileTools(
                    git: client,
                    settings: WorkspaceSettingsDisk(log: DrakkarLog.silent)
                ),
                createFolder: { try FolderMaker().make(at: $0) }
            ),
            thisMac: .inProcess()
        )
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try await git("init", "--quiet", "--initial-branch=main")
        try write("shared.txt", "one\n")
        try write(".gitignore", ".worktrees/\n")
        try await git("add", ".")
        try await git("commit", "--quiet", "-m", "initial")
        try await git("worktree", "add", "--quiet", "-b", "worktree-ws-1", ".worktrees/ws-1")
    }

    deinit {
        try? FileManager.default.removeItem(at: base)
    }

    /// Opens the project and finds its workspace.
    func open() async throws -> (ProjectStore, WorkspaceModel) {
        await app.start(launchDirectory: nil)
        let project = await app.opened(root)
        await project.refreshGit()
        let workspace = try #require(project.workspaces.first)
        return (project, workspace)
    }

    @discardableResult
    func git(_ arguments: String..., in folder: URL? = nil) async throws -> String {
        let result = try await runner.run(
            ProcessRequest(executable: "git", arguments: arguments, currentDirectory: folder ?? root)
        )
        guard result.succeeded else {
            throw GitError.commandFailed(
                command: arguments.joined(separator: " "),
                status: result.status,
                message: result.stderrText
            )
        }
        return result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func write(_ path: String, _ text: String, in folder: URL? = nil) throws {
        try text.write(to: (folder ?? root).appending(path: path), atomically: true, encoding: .utf8)
    }

    var services: GitScreenServices {
        GitScreenServices(details: client, files: DiskFiles(runner: SystemProcessRunner()))
    }
}

@Suite("Commit in a copy", .serialized)
@MainActor
struct CommitCopyTests {
    @Test("A clean copy has nothing to commit, so Commit… does not open; an edit or a new file gives it something")
    func nothingToCommit() async throws {
        let repo = try await DiskRepository()
        let (project, workspace) = try await repo.open()
        let read = { (copy: WorkspaceModel) in
            let store = CommitStore(
                project: project,
                copy: copy,
                services: repo.services,
                allFiles: false,
                message: nil
            )
            #expect(!store.hasNothingToCommit, "not read yet")
            await store.load()
            return store
        }

        let clean = await read(project.main)
        #expect(clean.hasNothingToCommit)
        #expect(clean.branch == "main")
        #expect(clean.lastCommit != nil)

        try repo.write("shared.txt", "edited\n")
        #expect(await read(project.main).hasNothingToCommit == false)
        try repo.write("new.txt", "new\n", in: workspace.path)
        #expect(await read(workspace).hasNothingToCommit == false)
    }

    @Test("A commit in a workspace goes to its branch; main's branch and working tree stay as they were")
    func commitsInWorkspace() async throws {
        let repo = try await DiskRepository()
        let (project, workspace) = try await repo.open()
        try repo.write("shared.txt", "main edit\n")
        try repo.write("shared.txt", "workspace edit\n", in: workspace.path)
        try repo.write("new.txt", "new\n", in: workspace.path)
        let mainHead = try await repo.git("rev-parse", "HEAD")

        let store = CommitStore(
            project: project,
            copy: workspace,
            services: repo.services,
            allFiles: true,
            message: nil
        )
        await store.load()
        #expect(store.branch == "worktree-ws-1")
        #expect(store.changes.map(\.path) == ["shared.txt"])
        #expect(store.unversioned.map(\.path) == ["new.txt"])
        store.message = "workspace change"
        #expect(await store.commit())

        #expect(try await repo.git("log", "-1", "--format=%s", "worktree-ws-1") == "workspace change")
        #expect(try await repo.git("rev-parse", "main") == mainHead)
        #expect(try await repo.git("status", "--porcelain") == "M shared.txt")
        let text = try String(contentsOf: repo.root.appending(path: "shared.txt"), encoding: .utf8)
        #expect(text == "main edit\n")
        #expect(try await repo.git("status", "--porcelain", in: workspace.path).isEmpty)
    }

    @Test("Amend in a workspace rewrites its last commit, not main's")
    func amendsInWorkspace() async throws {
        let repo = try await DiskRepository()
        let (project, workspace) = try await repo.open()
        try repo.write("a.txt", "a\n", in: workspace.path)
        try await repo.git("add", "a.txt", in: workspace.path)
        try await repo.git("commit", "--quiet", "-m", "first try", in: workspace.path)
        try repo.write("a.txt", "a, fixed\n", in: workspace.path)
        let mainHead = try await repo.git("rev-parse", "main")

        let store = CommitStore(
            project: project,
            copy: workspace,
            services: repo.services,
            allFiles: false,
            message: nil
        )
        await store.load()
        #expect(store.lastCommit?.subject == "first try")
        store.setAmending(true)
        #expect(store.message == "first try")
        store.message = "a, done right"
        #expect(await store.commit())

        #expect(try await repo.git("rev-list", "--count", "main..worktree-ws-1") == "1")
        #expect(try await repo.git("log", "-1", "--format=%s", "worktree-ws-1") == "a, done right")
        #expect(try await repo.git("show", "worktree-ws-1:a.txt") == "a, fixed")
        #expect(try await repo.git("rev-parse", "main") == mainHead)
    }

    @Test("Picking another copy reads its changes and keeps the typed message")
    func picksCopy() async throws {
        let repo = try await DiskRepository()
        let (project, workspace) = try await repo.open()
        try repo.write("main.txt", "m\n")
        try repo.write("shared.txt", "workspace edit\n", in: workspace.path)

        let store = CommitStore(project: project, services: repo.services, allFiles: false, message: nil)
        await store.load()
        #expect(store.copy === project.main)
        #expect(store.branch == "main")
        #expect(store.unversioned.map(\.path) == ["main.txt"])
        #expect(store.copies.map(\.path) == [project.main.path, workspace.path])
        store.message = "keep me"
        await store.pick(workspace)
        #expect(store.copy === workspace)
        #expect(store.branch == "worktree-ws-1")
        #expect(store.changes.map(\.path) == ["shared.txt"])
        #expect(store.unversioned.isEmpty)
        #expect(store.message == "keep me")
        #expect(await store.commit())
        #expect(try await repo.git("log", "-1", "--format=%s", "worktree-ws-1") == "keep me")
        #expect(try await repo.git("status", "--porcelain") == "?? main.txt")
    }

    @Test("UNVERSIONED starts closed beside tracked changes, open with only untracked files; each copy keeps it")
    func unversionedFold() async throws {
        let repo = try await DiskRepository()
        let (project, workspace) = try await repo.open()
        try repo.write("main.txt", "m\n")
        try repo.write("shared.txt", "workspace edit\n", in: workspace.path)
        try repo.write("new.txt", "new\n", in: workspace.path)

        let store = CommitStore(project: project, services: repo.services, allFiles: false, message: nil)
        await store.load()
        #expect(store.selectedPath == "main.txt")
        #expect(store.isUnversionedOpen)
        await store.pick(workspace)
        #expect(store.selectedPath == "shared.txt")
        #expect(!store.isUnversionedOpen)
        #expect(!store.checked.contains("new.txt"))
        store.setUnversionedOpen(true)

        let again = CommitStore(
            project: project,
            copy: workspace,
            services: repo.services,
            allFiles: false,
            message: nil
        )
        await again.load()
        #expect(again.isUnversionedOpen)
        again.setUnversionedOpen(false)
        await again.pick(project.main)
        #expect(again.isUnversionedOpen)
    }

    @Test("A reload under a closed UNVERSIONED group moves the selection from an untracked file to a tracked one")
    func reloadLeavesClosedGroup() async throws {
        let repo = try await DiskRepository()
        let (project, workspace) = try await repo.open()
        try repo.write("shared.txt", "workspace edit\n", in: workspace.path)
        try repo.write("new.txt", "new\n", in: workspace.path)

        let store = CommitStore(
            project: project,
            copy: workspace,
            services: repo.services,
            allFiles: false,
            message: nil
        )
        await store.load()
        store.setUnversionedOpen(true)
        store.select("new.txt")
        await store.load()
        #expect(store.selectedPath == "new.txt")
        store.setUnversionedOpen(false)
        await store.load()
        #expect(store.selectedPath == "shared.txt")
        #expect(!store.isUnversionedOpen)
    }

    @Test("A hook that fails with a long output: the window names the command, the output comes whole")
    func longHookFailure() async throws {
        let repo = try await DiskRepository()
        let (project, workspace) = try await repo.open()
        let hooks = try await repo.git("rev-parse", "--git-path", "hooks")
        let hook = repo.root.appending(path: hooks).appending(path: "pre-commit")
        try FileManager.default.createDirectory(
            at: hook.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try "#!/bin/sh\nfor i in $(seq 1 20); do echo \"check $i....Failed\"; done\nexit 1\n"
            .write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: hook.path(percentEncoded: false)
        )
        try repo.write("a.txt", "a\n", in: workspace.path)

        let store = CommitStore(
            project: project,
            copy: workspace,
            services: repo.services,
            allFiles: true,
            message: nil
        )
        await store.load()
        store.message = "blocked"
        #expect(await store.commit() == false)

        #expect(store.error == "git commit exited with 1. Nothing was committed.")
        #expect(store.errorOutput.count == 20)
        #expect(store.errorOutput.first == "check 1....Failed")
    }
}
