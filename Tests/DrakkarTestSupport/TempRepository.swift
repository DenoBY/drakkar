import DrakkarHost
import DrakkarModel
import Foundation

/// A git repository in a temporary folder, deleted with the object.
///
/// Git runs with the user's and the system's config switched off, so hooks, signing
/// and aliases on the developer's Mac do not change what the tests see.
package final class TempRepository {
    package static let environment = TestProcesses.environment

    package static let gitAvailable = (environment["PATH"] ?? "").split(separator: ":").contains { folder in
        FileManager.default.isExecutableFile(atPath: "\(folder)/git")
    }
    package static let runner = TestProcesses()
    /// A client whose Trash refuses everything: a test that removes a file by a conflict's choice takes
    /// ``trashingClient``, and nothing ever reaches the user's Trash.
    package static let client = CLIGitClient(runner: runner) { _ in throw CocoaError(.featureUnsupported) }

    package let url: URL
    private let cleanupRoot: URL

    /// Creates an empty folder, initialised as a repository on `main` unless `initialise` is false.
    package init(initialise: Bool = true, bare: Bool = false) async throws {
        let base = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        // git prints real paths; /var is a symlink to /private/var, and Foundation's
        // resolvingSymlinksInPath keeps the /var spelling.
        cleanupRoot = URL(
            filePath: realpath(base.path(percentEncoded: false), nil).map { path in
                defer { free(path) }
                return String(cString: path)
            } ?? base.path(percentEncoded: false),
            directoryHint: .isDirectory
        )
        url = cleanupRoot.appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if initialise {
            try await Self.git(["init", "--quiet", "--initial-branch=main"] + (bare ? ["--bare"] : []), in: url)
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: cleanupRoot)
    }

    /// A sibling folder inside the same temporary root, removed together with the repository.
    package func sibling(_ name: String) -> URL {
        cleanupRoot.appending(path: name, directoryHint: .isDirectory)
    }

    /// A client whose Trash is the folder `Trash` next to the repository, never the user's.
    package var trashingClient: CLIGitClient {
        let bin = sibling("Trash")
        return CLIGitClient(runner: Self.runner) { item in
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: item, to: bin.appending(path: item.lastPathComponent))
        }
    }

    @discardableResult
    package func git(_ arguments: String..., in folder: URL? = nil) async throws -> String {
        try await Self.git(arguments, in: folder ?? url)
    }

    @discardableResult
    package static func git(_ arguments: [String], in folder: URL) async throws -> String {
        let result = try await runner.run(
            ProcessRequest(executable: "git", arguments: arguments, currentDirectory: folder)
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

    package func write(_ path: String, _ content: String, in folder: URL? = nil) throws {
        let file = (folder ?? url).appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: file)
    }

    /// Writes `content` to `path` as a program git runs, a hook.
    package func writeProgram(_ path: String, _ content: String, in folder: URL? = nil) throws {
        try ProcessStarts.writeProgram(content, to: (folder ?? url).appending(path: path))
    }

    package func read(_ path: String, in folder: URL? = nil) -> String? {
        try? String(contentsOf: (folder ?? url).appending(path: path), encoding: .utf8)
    }

    package func exists(_ path: String, in folder: URL? = nil) -> Bool {
        FileManager.default.fileExists(atPath: (folder ?? url).appending(path: path).path(percentEncoded: false))
    }

    /// Commits every change and returns the new commit.
    @discardableResult
    package func commitAll(_ message: String, in folder: URL? = nil) async throws -> String {
        try await git("add", "--all", in: folder)
        try await git("commit", "--quiet", "-m", message, in: folder)
        return try await git("rev-parse", "HEAD", in: folder)
    }
}

extension TempRepository {
    /// A repository that ignores the usual heavy folders, with `Vendor/` (150 bytes and a link out),
    /// `node_modules/`, `.env` and an unignored `.venv/` on disk.
    package static func withIgnoredFiles() async throws -> TempRepository {
        let repo = try await TempRepository()
        try repo.write(".gitignore", "vendor/\nnode_modules/\n.env\n")
        try repo.write("README.md", "readme\n")
        try await repo.commitAll("init")
        try repo.write("Vendor/a.txt", String(repeating: "a", count: 100))
        try repo.write("Vendor/sub/b.txt", String(repeating: "b", count: 50))
        try repo.write("outside.txt", String(repeating: "o", count: 1000), in: repo.sibling("elsewhere"))
        try FileManager.default.createSymbolicLink(
            at: repo.url.appending(path: "Vendor/link"),
            withDestinationURL: repo.sibling("elsewhere").appending(path: "outside.txt")
        )
        try repo.write("node_modules/pkg/index.js", "x")
        try repo.write(".env", "KEY=1\n")
        try repo.write(".venv/bin/python", "py")
        return repo
    }
}

extension CLIGitClient {
    /// Takes `side` for `paths` of the stopped `operation` as Review's Accept does: the text files by
    /// ``accept(_:paths:of:in:)``, each conflict no edit resolves by the choice that takes `side`.
    ///
    /// - Returns: What came of the choices beyond their resolutions.
    @discardableResult
    package func accepting(_ side: ConflictSide, paths: [String], of operation: GitOperation, in repository: URL)
        async throws -> [ConflictChoiceOutcome]
    {
        let texts = paths.filter { operation.conflictKinds[$0] == nil }
        if !texts.isEmpty { try await accept(side, paths: texts, of: operation, in: repository) }
        var outcomes: [ConflictChoiceOutcome] = []
        var resolved = Set<String>()
        for path in paths where operation.conflictKinds[path] != nil && !resolved.contains(path) {
            guard let details = try await conflictDetails(path, of: operation, in: repository) else { continue }
            resolved.formUnion(details.paths)
            let choice = details.kind.choice(accepting: side)
            let outcome = try await resolve(details, choosing: choice, of: operation, in: repository)
            if outcome != .resolved { outcomes.append(outcome) }
        }
        return outcomes
    }
}
