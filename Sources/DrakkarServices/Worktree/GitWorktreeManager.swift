import DrakkarCore
import Foundation

/// `WorktreeManager` on `git worktree`.
package struct GitWorktreeManager: WorktreeManager {
    private static let namePrefix = "ws-"

    private let git: any GitClient
    private let runner: any ProcessRunner
    private let shell: String

    /// Creates a manager.
    /// - Parameters:
    ///   - git: Client for the git commands.
    ///   - runner: Runner for the setup command.
    ///   - shell: Login shell for the setup command, so it sees the user's `PATH`.
    package init(git: any GitClient, runner: any ProcessRunner, shell: String) {
        self.git = git
        self.runner = runner
        self.shell = shell
    }

    package func nextFreeName(in project: URL, layout: WorktreeLayout) async throws -> String {
        let used = try await usedNames(in: project, layout: layout)
        var number = 1
        while used.contains("\(Self.namePrefix)\(number)") {
            number += 1
        }
        return "\(Self.namePrefix)\(number)"
    }

    package func create(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout
    ) async throws -> CreatedWorkspace {
        guard try await gitCall({ try await git.hasCommits(in: project) }) else {
            throw WorktreeError.needsFirstCommit
        }
        let name: String
        if let chosen = options.name {
            guard try await !usedNames(in: project, layout: layout).contains(chosen) else {
                throw WorktreeError.nameTaken(chosen)
            }
            name = chosen
        } else {
            name = try await nextFreeName(in: project, layout: layout)
        }
        let folder = project.appending(path: layout.folder, directoryHint: .isDirectory)
        let path = folder.appending(path: name, directoryHint: .isDirectory)
        let branch = layout.branchPrefix + name

        try await excludeFromStatus(layout.folder, in: project)
        try await gitCall { try await git.addWorktree(at: path, newBranch: branch, base: options.base, in: project) }
        let missing = try copy(options.copiedPaths, from: project, to: path)
        var setup: ProcessResult?
        if let command = options.setupCommand, !command.isEmpty {
            setup = try await runner.run(
                ProcessRequest(executable: shell, arguments: ["-l", "-c", command], currentDirectory: path)
            )
        }
        return CreatedWorkspace(
            workspace: Workspace(name: name, path: path, branch: branch, isMain: false),
            missingPaths: missing,
            setup: setup
        )
    }

    package func workspaces(in project: URL) async throws -> [Workspace] {
        let worktrees = try await gitCall { try await git.worktrees(in: project) }
        return worktrees.enumerated().compactMap { index, worktree in
            guard !worktree.isBare, !worktree.isPrunable else { return nil }
            let isMain = index == 0
            let name =
                isMain
                ? (worktree.branch ?? String((worktree.head ?? "HEAD").prefix(7))) : worktree.path.lastPathComponent
            return Workspace(name: name, path: worktree.path, branch: worktree.branch, isMain: isMain)
        }
    }

    package func remove(_ workspace: URL, branch deletion: BranchDeletion, force: Bool, in project: URL) async throws {
        let worktrees = try await gitCall { try await git.worktrees(in: project) }
        let target = Self.canonicalPath(workspace)
        // The first entry is the main checkout, which is never removed.
        guard let worktree = worktrees.dropFirst().first(where: { Self.canonicalPath($0.path) == target }) else {
            throw WorktreeError.notAWorkspace(workspace)
        }
        try await gitCall { try await git.removeWorktree(at: worktree.path, force: force, in: project) }
        guard let branch = worktree.branch, deletion != .keep else { return }
        try await gitCall { try await git.deleteBranch(branch, force: deletion == .force, in: project) }
    }

    // MARK: - Helpers

    private func usedNames(in project: URL, layout: WorktreeLayout) async throws -> Set<String> {
        var used = Set<String>()
        let folder = project.appending(path: layout.folder, directoryHint: .isDirectory)
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) {
            used.formUnion(entries)
        }
        let worktrees = try await gitCall { try await git.worktrees(in: project) }
        used.formUnion(worktrees.dropFirst().map(\.path.lastPathComponent))
        let refs = try await gitCall { try await git.refs(in: project) }
        for ref in refs where ref.kind == .local && ref.name.hasPrefix(layout.branchPrefix) {
            used.insert(String(ref.name.dropFirst(layout.branchPrefix.count)))
        }
        return used
    }

    /// Adds `/<folder>/` to `info/exclude`: the worktrees sit inside the project and would
    /// otherwise show up as untracked files of the main checkout.
    private func excludeFromStatus(_ folder: String, in project: URL) async throws {
        let exclude = try await gitCall { try await git.gitPath("info/exclude", in: project) }
        let pattern = "/\(folder.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/"
        let fileManager = FileManager.default
        var current = ""
        if fileManager.fileExists(atPath: exclude.path(percentEncoded: false)) {
            do {
                current = try String(contentsOf: exclude, encoding: .utf8)
            } catch {
                throw WorktreeError.fileOperationFailed(
                    path: exclude.path(percentEncoded: false),
                    reason: error.localizedDescription
                )
            }
        }
        let lines = current.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let equivalents = [
            pattern, String(pattern.dropFirst()), String(pattern.dropLast()), String(pattern.dropFirst().dropLast()),
        ]
        guard !lines.contains(where: equivalents.contains) else { return }
        let separator = current.isEmpty || current.hasSuffix("\n") ? "" : "\n"
        do {
            try fileManager.createDirectory(at: exclude.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((current + separator + pattern + "\n").utf8).write(to: exclude, options: .atomic)
        } catch {
            throw WorktreeError.fileOperationFailed(
                path: exclude.path(percentEncoded: false),
                reason: error.localizedDescription
            )
        }
    }

    /// Copies `paths` from the project into the workspace and returns the ones that do not exist.
    private func copy(_ paths: [String], from project: URL, to workspace: URL) throws -> [String] {
        let fileManager = FileManager.default
        var missing: [String] = []
        for path in paths {
            let relative = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !relative.isEmpty, !relative.split(separator: "/").contains("..") else {
                throw WorktreeError.fileOperationFailed(path: path, reason: "The path must stay inside the project.")
            }
            let source = project.appending(path: relative)
            let destination = workspace.appending(path: relative)
            guard fileManager.fileExists(atPath: source.path(percentEncoded: false)) else {
                missing.append(path)
                continue
            }
            // A tracked file is already checked out; the copy must not overwrite it.
            guard !fileManager.fileExists(atPath: destination.path(percentEncoded: false)) else { continue }
            do {
                try fileManager.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try fileManager.copyItem(at: source, to: destination)
            } catch {
                throw WorktreeError.fileOperationFailed(path: path, reason: error.localizedDescription)
            }
        }
        return missing
    }

    private func gitCall<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as GitError {
            throw WorktreeError.git(error)
        }
    }

    /// Path with symlinks resolved: git prints `/private/var/…` for a folder opened as `/var/…`.
    private static func canonicalPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}
