import DrakkarModel
import Foundation

@testable import DrakkarHost
@testable import DrakkarServices

/// A git repository in a temporary folder, deleted with the object.
///
/// Git runs with the user's and the system's config switched off, so hooks, signing
/// and aliases on the developer's Mac do not change what the tests see.
final class TempRepository {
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

    static let gitAvailable = SystemProcessRunner.resolve("git", searchPath: environment["PATH"]) != nil
    static let runner = SystemProcessRunner(environment: environment)
    /// A client whose Trash refuses everything: a test that removes a file by a conflict's choice takes
    /// ``trashingClient``, and nothing ever reaches the user's Trash.
    static let client = CLIGitClient(runner: runner) { _ in throw CocoaError(.featureUnsupported) }

    let url: URL
    private let cleanupRoot: URL

    /// Creates an empty folder, initialised as a repository on `main` unless `initialise` is false.
    init(initialise: Bool = true, bare: Bool = false) async throws {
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
    func sibling(_ name: String) -> URL {
        cleanupRoot.appending(path: name, directoryHint: .isDirectory)
    }

    /// A client whose Trash is the folder `Trash` next to the repository, never the user's.
    var trashingClient: CLIGitClient {
        let bin = sibling("Trash")
        return CLIGitClient(runner: Self.runner) { item in
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: item, to: bin.appending(path: item.lastPathComponent))
        }
    }

    @discardableResult
    func git(_ arguments: String..., in folder: URL? = nil) async throws -> String {
        try await Self.git(arguments, in: folder ?? url)
    }

    @discardableResult
    static func git(_ arguments: [String], in folder: URL) async throws -> String {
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

    func write(_ path: String, _ content: String, in folder: URL? = nil) throws {
        let file = (folder ?? url).appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: file)
    }

    func read(_ path: String, in folder: URL? = nil) -> String? {
        try? String(contentsOf: (folder ?? url).appending(path: path), encoding: .utf8)
    }

    func exists(_ path: String, in folder: URL? = nil) -> Bool {
        FileManager.default.fileExists(atPath: (folder ?? url).appending(path: path).path(percentEncoded: false))
    }

    /// Commits every change and returns the new commit.
    @discardableResult
    func commitAll(_ message: String, in folder: URL? = nil) async throws -> String {
        try await git("add", "--all", in: folder)
        try await git("commit", "--quiet", "-m", message, in: folder)
        return try await git("rev-parse", "HEAD", in: folder)
    }
}

extension CLIGitClient {
    /// Takes `side` for `paths` of the stopped `operation` as Review's Accept does: the text files by
    /// ``accept(_:paths:of:in:)``, each conflict no edit resolves by the choice that takes `side`.
    ///
    /// - Returns: What came of the choices beyond their resolutions.
    @discardableResult
    func accepting(_ side: ConflictSide, paths: [String], of operation: GitOperation, in repository: URL)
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
