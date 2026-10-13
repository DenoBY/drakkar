import Foundation
import os

/// `GitHubClient` that runs `gh` through a `ProcessRunner`.
package struct CLIGitHubClient: GitHubClient {
    static let timeout: Duration = .seconds(60)
    static let pullRequestFields = "number,url,title,state,isDraft,baseRefName,headRefName"

    private static let log = Logger(subsystem: "dev.drakkar", category: "github")

    private let runner: any ProcessRunner
    private let executable: String

    /// Creates a client that starts `executable` (looked up in `PATH`) through `runner`.
    package init(runner: any ProcessRunner, executable: String = "gh") {
        self.runner = runner
        self.executable = executable
    }

    package func availability(in repository: URL) async throws -> GitHubAvailability {
        do {
            let result = try await runner.run(request(Self.authStatusArguments, in: repository))
            return result.succeeded ? .ready : .signedOut
        } catch ProcessError.executableNotFound {
            return .notInstalled
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            Self.log.error(
                "gh auth status could not run: \(String(describing: type(of: error)), privacy: .public) \(error)"
            )
            return .signedOut
        }
    }

    package func createPullRequest(_ draft: PullRequestDraft, in repository: URL) async throws -> PullRequest {
        let created = try await gh(Self.createArguments(draft), in: repository)
        // `gh pr create` prints the URL of the new pull request as its last line.
        let url = created.stdoutText.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        let viewed = try await gh(Self.viewArguments(url), in: repository)
        return try Self.decode(PullRequest.self, from: viewed.stdout, command: "pr view")
    }

    package func pullRequest(forBranch branch: String, in repository: URL) async throws -> PullRequest? {
        let listed = try await gh(Self.listArguments(branch: branch), in: repository)
        return try Self.decode([PullRequest].self, from: listed.stdout, command: "pr list").first
    }

    // MARK: - Arguments

    static let authStatusArguments = ["auth", "status", "--hostname", "github.com"]

    static func createArguments(_ draft: PullRequestDraft) -> [String] {
        var arguments = [
            "pr", "create",
            "--base", draft.base,
            "--head", draft.head,
            "--title", draft.title,
            "--body", draft.body,
        ]
        if draft.isDraft { arguments.append("--draft") }
        return arguments
    }

    static func viewArguments(_ pullRequest: String) -> [String] {
        ["pr", "view", pullRequest, "--json", pullRequestFields]
    }

    static func listArguments(branch: String) -> [String] {
        ["pr", "list", "--head", branch, "--state", "all", "--limit", "1", "--json", pullRequestFields]
    }

    // MARK: - Running gh

    private func request(_ arguments: [String], in repository: URL) -> ProcessRequest {
        ProcessRequest(
            executable: executable,
            arguments: arguments,
            currentDirectory: repository,
            environment: [
                // gh must not open a pager, an editor or a prompt: there is no terminal to answer.
                "GH_PROMPT_DISABLED": "1",
                "GH_NO_UPDATE_NOTIFIER": "1",
                "NO_COLOR": "1",
                "GIT_TERMINAL_PROMPT": "0",
            ],
            timeout: Self.timeout
        )
    }

    private func gh(_ arguments: [String], in repository: URL) async throws -> ProcessResult {
        let command = arguments.prefix(2).joined(separator: " ")
        let result: ProcessResult
        do {
            result = try await runner.run(request(arguments, in: repository))
        } catch ProcessError.executableNotFound {
            throw GitHubError.notInstalled
        } catch ProcessError.timedOut {
            throw GitHubError.timedOut
        } catch ProcessError.launchFailed(_, let reason) {
            throw GitHubError.commandFailed(command: command, message: reason)
        }
        // gh exits with 4 when authentication is required.
        if result.status == 4 { throw GitHubError.signedOut }
        guard result.succeeded else {
            let message =
                result.stderrText.split(whereSeparator: \.isNewline)
                .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .map(String.init) ?? ""
            Self.log.error("gh \(command, privacy: .public) failed: \(result.stderrText)")
            throw GitHubError.commandFailed(command: command, message: message)
        }
        return result
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data, command: String) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw GitHubError.unexpectedOutput(command: command)
        }
    }
}
