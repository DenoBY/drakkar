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

    /// Opens the pull request with the REST API, its fields as JSON on stdin.
    ///
    /// Not `gh pr create`: it takes the title only as an argument, which Foundation passes decomposed
    /// (`й` as `и` and a combining breve), and gh sends it so. The repository is the one `pr create`
    /// would pick, from `gh repo view`, with its host.
    package func createPullRequest(_ draft: PullRequestDraft, in repository: URL) async throws -> PullRequest {
        let viewed = try await gh(Self.repositoryArguments, in: repository)
        let target = try Self.decode(TargetRepository.self, from: viewed.stdout, command: "repo view")
        guard let host = target.url.host(), !target.nameWithOwner.isEmpty else {
            throw GitHubError.unexpectedOutput(command: "repo view")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let fields = try encoder.encode(CreateFields(draft))
        do {
            let created = try await gh(
                Self.createArguments(repository: target.nameWithOwner, host: host),
                in: repository,
                input: fields,
                name: "api pulls"
            )
            return try Self.decode(CreatedPullRequest.self, from: created.stdout, command: "api pulls").pullRequest
        } catch let error as GitHubError where Self.mayHaveCreated(error) {
            // GitHub may have made it before the answer was lost; a retry would only hear it already exists.
            guard let made = await openPullRequest(of: draft, in: repository, at: "\(host)/\(target.nameWithOwner)")
            else { throw error }
            Self.log.error("A pull request's create gave no answer; it was found by its branch")
            return made
        }
    }

    package func pullRequestBody(_ number: Int, in repository: URL) async throws -> String {
        let viewed = try await gh(["pr", "view", "\(number)", "--json", "body"], in: repository)
        return try Self.decode(ViewedBody.self, from: viewed.stdout, command: "pr view").body
    }

    /// The description of a pull request as `pr view --json body` prints it.
    private struct ViewedBody: Decodable {
        var body: String
    }

    package func editPullRequestBody(_ number: Int, body: String, in repository: URL) async throws {
        _ = try await gh(["pr", "edit", "\(number)", "--body-file", "-"], in: repository, input: Data(body.utf8))
    }

    /// Whether a create that failed so may have opened the pull request all the same.
    ///
    /// gh was stopped, or its answer could not be read. A refusal from the API, such as one that already
    /// exists, opened nothing.
    private static func mayHaveCreated(_ error: GitHubError) -> Bool {
        switch error {
        case .timedOut, .unexpectedOutput: true
        default: false
        }
    }

    /// The open pull request of the draft's head into its base in `target` (`host/owner/name`), `nil` when
    /// there is none or it cannot be read.
    private func openPullRequest(of draft: PullRequestDraft, in repository: URL, at target: String) async
        -> PullRequest?
    {
        guard let found = try? await gh(Self.lookupArguments(head: draft.head, repository: target), in: repository),
            let pullRequest = try? Self.decode(PullRequest.self, from: found.stdout, command: "pr view"),
            pullRequest.state == .open, pullRequest.base == draft.base
        else { return nil }
        return pullRequest
    }

    /// The repository `gh repo view` names.
    struct TargetRepository: Decodable {
        /// `owner/name`.
        var nameWithOwner: String
        var url: URL
    }

    /// The request body of `POST /repos/{owner}/{repo}/pulls`.
    struct CreateFields: Encodable {
        var title: String
        var body: String
        /// The branch, `owner:branch` for a fork's.
        var head: String
        var base: String
        var draft: Bool
        // `gh pr create` lets maintainers edit a fork's branch unless told otherwise.
        var maintainerCanModify = true

        init(_ draft: PullRequestDraft) {
            title = draft.title
            body = draft.body
            head = draft.head
            base = draft.base
            self.draft = draft.isDraft
        }

        private enum CodingKeys: String, CodingKey {
            case title, body, head, base, draft
            case maintainerCanModify = "maintainer_can_modify"
        }
    }

    /// The REST API's answer to a created pull request.
    struct CreatedPullRequest: Decodable {
        struct Branch: Decodable {
            var ref: String
        }

        var number: Int
        var url: URL
        var title: String
        var draft: Bool
        var base: Branch
        var head: Branch

        private enum CodingKeys: String, CodingKey {
            case number, title, draft, base, head
            case url = "html_url"
        }

        var pullRequest: PullRequest {
            PullRequest(
                number: number,
                url: url,
                title: title,
                state: .open,
                isDraft: draft,
                base: base.ref,
                head: head.ref
            )
        }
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

    static let repositoryArguments = ["repo", "view", "--json", "nameWithOwner,url"]

    /// The arguments that read the pull request of `head` in `repository` (`host/owner/name`).
    static func lookupArguments(head: String, repository: String) -> [String] {
        ["pr", "view", head, "--repo", repository, "--json", pullRequestFields]
    }

    /// The arguments that create a pull request in `repository` (`owner/name`) on `host`, its fields on stdin.
    static func createArguments(repository: String, host: String) -> [String] {
        ["api", "repos/\(repository)/pulls", "--hostname", host, "--method", "POST", "--input", "-"]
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

    /// Runs gh and throws on its failure.
    ///
    /// - Parameters:
    ///   - arguments: gh's arguments.
    ///   - repository: The working copy gh runs in.
    ///   - input: What gh reads on stdin.
    ///   - name: How errors and the log name the command, the first two arguments when `nil`.
    /// - Returns: gh's output.
    /// - Throws: `GitHubError`.
    private func gh(_ arguments: [String], in repository: URL, input: Data? = nil, name: String? = nil)
        async throws -> ProcessResult
    {
        let command = name ?? arguments.prefix(2).joined(separator: " ")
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
                Self.apiMessage(result.stdout)
                ?? result.stderrText.split(whereSeparator: \.isNewline)
                .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .map(String.init) ?? ""
            Self.log.error("gh \(command, privacy: .public) failed: \(result.stderrText)")
            throw GitHubError.commandFailed(command: command, message: message)
        }
        return result
    }

    /// The error `gh api` printed as the API's JSON answer: its first detail, such as "A pull request
    /// already exists for o:fix-login.", else its message; `nil` for anything else.
    static func apiMessage(_ stdout: Data) -> String? {
        struct Failure: Decodable {
            struct Detail: Decodable {
                var message: String?
            }

            var message: String?
            var errors: [Detail]?
        }
        guard let failure = try? JSONDecoder().decode(Failure.self, from: stdout) else { return nil }
        let detail = failure.errors?.lazy.compactMap(\.message).first { !$0.isEmpty }
        return detail ?? failure.message.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data, command: String) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw GitHubError.unexpectedOutput(command: command)
        }
    }
}
