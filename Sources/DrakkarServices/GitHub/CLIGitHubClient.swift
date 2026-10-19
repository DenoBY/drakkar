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
        let created = try await gh(Self.createArguments(draft), in: repository, input: Data(draft.body.utf8))
        // `gh pr create` prints the URL of the new pull request as its last line.
        let url = created.stdoutText.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        do {
            let viewed = try await gh(Self.viewArguments(url), in: repository)
            return try Self.decode(PullRequest.self, from: viewed.stdout, command: "pr view")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // The pull request is made: a failed read of it afterwards must not say it was not.
            guard let made = Self.created(draft, at: url) else { throw error }
            Self.log.error("gh pr view after create failed: \(String(describing: error), privacy: .private)")
            return made
        }
    }

    /// The pull request `gh pr create` reported at `url`, as the draft describes it; `nil` when `url` is not
    /// one of a pull request (`…/pull/12`).
    static func created(_ draft: PullRequestDraft, at url: String) -> PullRequest? {
        guard let link = URL(string: url), link.pathComponents.dropLast().last == "pull",
            let number = Int(link.lastPathComponent)
        else { return nil }
        return PullRequest(
            number: number,
            url: link,
            title: draft.title,
            state: .open,
            isDraft: draft.isDraft,
            base: draft.base,
            head: draft.head
        )
    }

    package func pullRequest(forBranch branch: String, head: String?, in repository: URL) async throws
        -> PullRequest?
    {
        let listed = try await gh(Self.listArguments(branch: branch), in: repository)
        return Self.pick(try Self.decode([ListedPullRequest].self, from: listed.stdout, command: "pr list"), head: head)
    }

    /// A pull request as `pr list` prints it, with where its head comes from.
    struct ListedPullRequest: Decodable {
        var pullRequest: PullRequest
        /// The head branch is in a fork, not in the repository the pull request goes into.
        var isCrossRepository: Bool
        /// The commit the head branch was at.
        var headCommit: String?

        private enum CodingKeys: String, CodingKey {
            case isCrossRepository
            case headCommit = "headRefOid"
        }

        init(pullRequest: PullRequest, isCrossRepository: Bool, headCommit: String?) {
            self.pullRequest = pullRequest
            self.isCrossRepository = isCrossRepository
            self.headCommit = headCommit
        }

        init(from decoder: any Decoder) throws {
            pullRequest = try PullRequest(from: decoder)
            let container = try decoder.container(keyedBy: CodingKeys.self)
            isCrossRepository = try container.decodeIfPresent(Bool.self, forKey: .isCrossRepository) ?? false
            headCommit = try container.decodeIfPresent(String.self, forKey: .headCommit)
        }
    }

    /// The pull request of the branch among those `pr list` found by its name, newest first.
    ///
    /// `--head` matches the name alone: a fork's branch of the same name, or an older branch that had it, comes
    /// too. One at `head`, the commit the branch is at on the remote, is the branch's own; without it, one from
    /// the repository itself, an open one first. A fork's is never taken on its name alone.
    static func pick(_ listed: [ListedPullRequest], head: String?) -> PullRequest? {
        let atHead = listed.filter { head != nil && $0.headCommit == head }
        if let own = atHead.first(where: { $0.pullRequest.state == .open }) ?? atHead.first { return own.pullRequest }
        let local = listed.filter { !$0.isCrossRepository }
        return (local.first { $0.pullRequest.state == .open } ?? local.first)?.pullRequest
    }

    // MARK: - Arguments

    static let authStatusArguments = ["auth", "status", "--hostname", "github.com"]

    /// The arguments of `gh pr create`; the body goes on stdin.
    ///
    /// Foundation passes arguments decomposed (`й` as `и` and a combining breve), and gh keeps them so;
    /// stdin keeps the body's bytes. The title has no such way in `pr create`.
    static func createArguments(_ draft: PullRequestDraft) -> [String] {
        var arguments = [
            "pr", "create",
            "--base", draft.base,
            "--head", draft.head,
            "--title", draft.title,
            "--body-file", "-",
        ]
        if draft.isDraft { arguments.append("--draft") }
        return arguments
    }

    static func viewArguments(_ pullRequest: String) -> [String] {
        ["pr", "view", pullRequest, "--json", pullRequestFields]
    }

    /// How many pull requests of a branch name are looked through for the branch's own.
    static let listLimit = 20

    static func listArguments(branch: String) -> [String] {
        let fields = pullRequestFields + ",isCrossRepository,headRefOid"
        return ["pr", "list", "--head", branch, "--state", "all", "--limit", "\(listLimit)", "--json", fields]
    }

    // MARK: - Running gh

    private func request(_ arguments: [String], in repository: URL, input: Data? = nil) -> ProcessRequest {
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
            input: input,
            timeout: Self.timeout
        )
    }

    private func gh(_ arguments: [String], in repository: URL, input: Data? = nil) async throws -> ProcessResult {
        let command = arguments.prefix(2).joined(separator: " ")
        let result: ProcessResult
        do {
            result = try await runner.run(request(arguments, in: repository, input: input))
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
