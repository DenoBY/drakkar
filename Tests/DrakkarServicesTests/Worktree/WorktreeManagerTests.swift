import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite("GitWorktreeManager", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct WorktreeManagerTests {
    let manager = GitWorktreeManager(git: TempRepository.client, runner: TempRepository.runner, shell: "/bin/sh")
    let layout = WorktreeLayout()

    private func project() async throws -> TempRepository {
        let repo = try await TempRepository()
        try repo.write("README.md", "readme\n")
        try await repo.commitAll("init")
        return repo
    }

    @Test("Next free name skips names used by folders, branches and worktrees")
    func nextFreeName() async throws {
        let repo = try await project()
        #expect(try await manager.nextFreeName(in: repo.url, layout: layout) == "ws-1")
        try await repo.git("branch", "worktree-ws-1")
        try FileManager.default.createDirectory(
            at: repo.url.appending(path: ".worktrees/ws-2"),
            withIntermediateDirectories: true
        )
        #expect(try await manager.nextFreeName(in: repo.url, layout: layout) == "ws-3")
    }

    @Test("Create adds the worktree on a prefixed branch, hides the folder, copies files, runs setup")
    func create() async throws {
        let repo = try await project()
        try repo.write(".env", "SECRET=1\n")
        try repo.write(".venv/bin/python", "#!/bin/sh\n")
        let options = WorkspaceOptions(
            copiedPaths: [".env", ".venv/", "missing.txt"],
            setupCommand: "echo ready > setup.txt"
        )

        let created = try await manager.create(options, in: repo.url, layout: layout)
        let path = repo.url.appending(path: ".worktrees/ws-1", directoryHint: .isDirectory)
        #expect(created.workspace == Workspace(name: "ws-1", path: path, branch: "worktree-ws-1", isMain: false))
        #expect(created.missingPaths == ["missing.txt"])
        guard case .finished(let setup) = created.setup else {
            Issue.record("Expected the setup to run, got \(String(describing: created.setup))")
            return
        }
        #expect(setup.succeeded)
        #expect(created.failedCopies.isEmpty)
        #expect(repo.read(".env", in: path) == "SECRET=1\n")
        #expect(repo.exists(".venv/bin/python", in: path))
        #expect(repo.read("setup.txt", in: path) == "ready\n")
        #expect(try await repo.git("rev-parse", "--abbrev-ref", "HEAD", in: path) == "worktree-ws-1")
        #expect(
            try await TempRepository.client.status(in: repo.url).changes.map(\.path) == [".env", ".venv/bin/python"]
        )

        _ = try await manager.create(WorkspaceOptions(), in: repo.url, layout: layout)
        let exclude = try #require(repo.read(".git/info/exclude"))
        #expect(exclude.components(separatedBy: "\n").filter { $0 == "/.worktrees/" }.count == 1)
    }

    @Test("A setup shell that cannot start is reported with the created workspace")
    func setupCannotStart() async throws {
        let repo = try await project()
        let broken = GitWorktreeManager(
            git: TempRepository.client,
            runner: TempRepository.runner,
            shell: "/nonexistent/drakkar-shell"
        )
        let created = try await broken.create(WorkspaceOptions(setupCommand: "true"), in: repo.url, layout: layout)
        #expect(created.setup == .couldNotStart(reason: "/nonexistent/drakkar-shell was not found."))
        #expect(FileManager.default.fileExists(atPath: created.workspace.path.path()))
    }

    @Test("Cancelling during setup stops the command and still returns the workspace")
    func setupCancelled() async throws {
        let repo = try await project()
        let started = ContinuousClock.now
        let options = WorkspaceOptions(setupCommand: "touch started; sleep 20")
        let project = repo.url
        let task = Task { [manager, layout] in try await manager.create(options, in: project, layout: layout) }
        let marker = repo.url.appending(path: ".worktrees/ws-1/started")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: marker.path()) {
            try await Task.sleep(for: .milliseconds(50))
        }
        task.cancel()
        let created = try await task.value
        #expect(created.setup == .cancelled)
        #expect(created.workspace.name == "ws-1")
        #expect(ContinuousClock.now - started < .seconds(10))
    }

    @Test("Create refuses a project without commits and a taken name")
    func createErrors() async throws {
        let empty = try await TempRepository()
        await #expect(throws: WorktreeError.needsFirstCommit) {
            try await manager.create(WorkspaceOptions(), in: empty.url, layout: layout)
        }
        let repo = try await project()
        _ = try await manager.create(WorkspaceOptions(name: "fix"), in: repo.url, layout: layout)
        await #expect(throws: WorktreeError.nameTaken("fix")) {
            try await manager.create(WorkspaceOptions(name: "fix"), in: repo.url, layout: layout)
        }
    }

    @Test("Copied paths cannot leave the project")
    func copyOutside() async throws {
        let repo = try await project()
        await #expect(throws: WorktreeError.self) {
            try await manager.create(WorkspaceOptions(copiedPaths: ["../outside"]), in: repo.url, layout: layout)
        }
    }

    @Test("Workspaces lists the main checkout first, then the worktrees")
    func workspaces() async throws {
        let repo = try await project()
        _ = try await manager.create(WorkspaceOptions(), in: repo.url, layout: layout)
        let list = try await manager.workspaces(in: repo.url)
        #expect(list.map(\.name) == ["main", "ws-1"])
        #expect(list.map(\.isMain) == [true, false])
    }

    @Test("Remove deletes the folder and, when asked, the branch")
    func remove() async throws {
        let repo = try await project()
        let first = try await manager.create(WorkspaceOptions(), in: repo.url, layout: layout)
        let second = try await manager.create(WorkspaceOptions(), in: repo.url, layout: layout)
        try repo.write("dirty.txt", "x", in: second.workspace.path)

        try await manager.remove(first.workspace.path, branch: .ifMerged, force: false, in: repo.url)
        #expect(!FileManager.default.fileExists(atPath: first.workspace.path.path()))
        await #expect(throws: WorktreeError.self) {
            try await manager.remove(second.workspace.path, branch: .keep, force: false, in: repo.url)
        }
        try await manager.remove(second.workspace.path, branch: .keep, force: true, in: repo.url)
        let branches = try await TempRepository.client.refs(in: repo.url).map(\.name).sorted()
        #expect(branches == ["main", "worktree-ws-2"])
    }

    @Test("The main checkout is not a removable workspace")
    func removeMain() async throws {
        let repo = try await project()
        await #expect(throws: WorktreeError.notAWorkspace(repo.url)) {
            try await manager.remove(repo.url, branch: .keep, force: true, in: repo.url)
        }
    }
}
