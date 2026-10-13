import DrakkarServices
import DrakkarState
import Foundation

/// `GitReads` on the git command line and the file system.
///
/// Git runs with the same settings as `CLIGitClient`: no prompts, no optional locks, paths
/// printed as they are.
struct CLIGitReads: GitReads {
    let runner: any ProcessRunner

    private func git(_ arguments: [String], in repository: URL) async throws -> ProcessResult {
        let result: ProcessResult
        do {
            result = try await runner.run(
                ProcessRequest(
                    executable: "git",
                    arguments: ["-c", "core.quotepath=off"] + arguments,
                    currentDirectory: repository,
                    environment: ["GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"]
                )
            )
        } catch ProcessError.executableNotFound {
            throw GitError.gitNotFound
        }
        guard result.succeeded else {
            let message = result.stderrText.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            throw GitError.commandFailed(command: arguments.first ?? "git", status: result.status, message: message)
        }
        return result
    }

    func message(of commit: String, in repository: URL) async throws -> String {
        let text = try await git(["log", "-1", "--no-show-signature", "--format=%B", commit, "--"], in: repository)
            .stdoutText
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func userName(in repository: URL) async -> String? {
        guard let result = try? await git(["config", "--get", "user.name"], in: repository) else { return nil }
        let name = result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    func trackedFiles(in repository: URL) async throws -> [String] {
        try await git(["ls-files", "-z"], in: repository).stdoutText
            .split(separator: "\0")
            .map(String.init)
    }

    func workingFile(_ path: String, in repository: URL, limit: Int) async -> Data? {
        let url = repository.appending(path: path)
        return await Self.read(url, limit: limit)
    }

    @concurrent
    private static func read(_ url: URL, limit: Int) async -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: limit) ?? Data()
    }
}
