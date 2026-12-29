import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
@testable import DrakkarHostLinux

/// What following a project's list of workspaces costs in inotify watches: a watch per folder of what the list
/// needs, never per folder of what a workspace holds.
@Suite(.hangGuard)
struct WorkspaceListWatchesTests {
    let base: URL
    let repo: URL
    let workspaces: URL

    init() throws {
        base = FileManager.default.temporaryDirectory.appending(path: "lists-" + UUID().uuidString)
        repo = base.appending(path: "repo", directoryHint: .isDirectory)
        workspaces = base.appending(path: "workspaces", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    }

    /// Runs git in `folder` to its end, which its termination handler tells: `waitUntilExit()` spins the run loop on
    /// Linux.
    private func git(_ arguments: String..., in folder: URL) async throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments =
            ["git", "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"]
            + arguments
        process.currentDirectoryURL = folder
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
        try #require(status == 0, "git \(arguments.joined(separator: " "))")
    }

    private func addWorkspace(_ name: String) async throws {
        try await git("worktree", "add", "--quiet", "-b", name, workspaces.appending(path: name).path, in: repo)
    }

    @Test func listFollowsEachWorkspaceAtAConstantCostWhateverItHolds() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try await git("init", "--quiet", "--initial-branch=main", in: repo)
        try await git("commit", "--quiet", "--allow-empty", "-m", "initial", in: repo)
        for name in ["ws-1", "ws-2", "ws-3"] { try await addWorkspace(name) }
        // 2000 folders inside one workspace, as a node_modules: a whole tree would take a watch for each.
        let modules = workspaces.appending(path: "ws-1/node_modules")
        for index in 0..<1000 {
            try FileManager.default.createDirectory(
                at: modules.appending(path: "package-\(index)/lib"),
                withIntermediateDirectories: true
            )
        }
        let platform = LinuxPlatform(logFile: nil, process: "test")
        let client = CLIGitClient(runner: platform.processes)
        let watcher = InotifyWatcher(log: DrakkarLog.silent)
        let told = Told()
        let lists = WorkspaceLists(
            inventory: DiskWorktreeInventory(
                git: client,
                agents: AgentRegistry([]),
                probes: [:],
                home: base,
                creationDate: { _ in nil },
                log: DrakkarLog.silent
            ),
            git: client,
            watcher: watcher,
            agents: AgentRegistry([]),
            log: DrakkarLog.silent
        ) { news in
            told.names.withLock { $0.append("\(news.kind) \(news.event.workspace.lastPathComponent)") }
        }
        await lists.laidOut(repo, as: WorktreeLayout(root: base, repoKey: "workspaces"))

        let listed = try await lists.list(repo, origin: "test")
        #expect(listed.entries.count == 4)
        // Per workspace: its gitdir in git's worktrees folder and its own folder for its .git; then that folder,
        // the workspaces folder and the common dir for the main checkout's HEAD.
        #expect(watcher.watchCount == 2 * 3 + 3)

        try await addWorkspace("ws-4")
        #expect(await eventually { told.names.withLock { $0.contains("created ws-4") } })
        #expect(await eventually { watcher.watchCount == 2 * 4 + 3 })
        withExtendedLifetime(lists) {}
    }

    @Test func untilTheFirstWorkspaceOnlyTheWorktreesFolderComingIsFollowed() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try await git("init", "--quiet", "--initial-branch=main", in: repo)
        try await git("commit", "--quiet", "--allow-empty", "-m", "initial", in: repo)
        let platform = LinuxPlatform(logFile: nil, process: "test")
        let client = CLIGitClient(runner: platform.processes)
        let watcher = InotifyWatcher(log: DrakkarLog.silent)
        let lists = WorkspaceLists(
            inventory: DiskWorktreeInventory(
                git: client,
                agents: AgentRegistry([]),
                probes: [:],
                home: base,
                creationDate: { _ in nil },
                log: DrakkarLog.silent
            ),
            git: client,
            watcher: watcher,
            agents: AgentRegistry([]),
            log: DrakkarLog.silent
        ) { _ in }
        await lists.laidOut(repo, as: WorktreeLayout(root: base, repoKey: "workspaces"))

        _ = try await lists.list(repo, origin: "test")
        // The common dir alone, not its objects and refs.
        #expect(watcher.watchCount == 1)
        try await addWorkspace("ws-1")
        #expect(await eventually { watcher.watchCount == 2 * 1 + 3 })
        withExtendedLifetime(lists) {}
    }
}

/// What a list told, as `<kind> <workspace>`.
private final class Told: Sendable {
    let names = Mutex<[String]>([])
}
