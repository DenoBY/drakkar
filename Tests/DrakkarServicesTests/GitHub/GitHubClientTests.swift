import DrakkarModel
import Foundation
import Testing

@testable import DrakkarServices

@Suite("CLIGitHubClient")
struct GitHubClientTests {
    let repository = URL(filePath: "/tmp/project", directoryHint: .isDirectory)

    private static let pullRequestJSON = """
        {"number":12,"url":"https://github.com/o/r/pull/12","title":"Fix login","state":"OPEN",
         "isDraft":true,"baseRefName":"main","headRefName":"fix-login"}
        """

    private static let repositoryJSON = #"{"nameWithOwner":"o/r","url":"https://github.example.com/o/r"}"#

    private static let createdJSON = """
        {"number":12,"html_url":"https://github.example.com/o/r/pull/12","title":"Вход: й","state":"open",
         "draft":true,"base":{"ref":"main"},"head":{"ref":"fix-login"}}
        """

    @Test("Create sends the pull request to the repository and host gh picks, its fields as JSON on stdin")
    func create() async throws {
        let runner = FakeProcessRunner { request in
            if request.arguments.starts(with: ["repo", "view"]) {
                return ProcessResult(status: 0, stdout: Data(Self.repositoryJSON.utf8))
            }
            return ProcessResult(status: 0, stdout: Data(Self.createdJSON.utf8))
        }
        let draft = PullRequestDraft(base: "main", head: "fix-login", title: "Вход: й", body: "Новый ё", isDraft: true)
        let pullRequest = try await CLIGitHubClient(runner: runner).createPullRequest(draft, in: repository)
        #expect(
            pullRequest
                == PullRequest(
                    number: 12,
                    url: try #require(URL(string: "https://github.example.com/o/r/pull/12")),
                    title: "Вход: й",
                    state: .open,
                    isDraft: true,
                    base: "main",
                    head: "fix-login"
                )
        )
        #expect(
            runner.requests.map(\.arguments) == [
                CLIGitHubClient.repositoryArguments,
                ["api", "repos/o/r/pulls", "--hostname", "github.example.com", "--method", "POST", "--input", "-"],
            ]
        )
        let input = try #require(runner.requests.last?.input)
        let fields = try #require(try JSONSerialization.jsonObject(with: input) as? [String: Any])
        // Byte for byte: Swift's == on strings would take a decomposed й for the same letter.
        #expect(Array((fields["title"] as? String ?? "").utf8) == Array("Вход: й".utf8))
        #expect(Array((fields["body"] as? String ?? "").utf8) == Array("Новый ё".utf8))
        #expect(fields["head"] as? String == "fix-login" && fields["base"] as? String == "main")
        #expect(fields["draft"] as? Bool == true && fields["maintainer_can_modify"] as? Bool == true)
        #expect(runner.requests.allSatisfy { $0.executable == "gh" && $0.currentDirectory == repository })
        #expect(runner.requests.allSatisfy { $0.environment["GH_PROMPT_DISABLED"] == "1" })
    }

    /// A runner whose create answers `created` or times out, and whose lookup by branch prints `found`.
    private static func lostAnswer(_ created: ProcessResult?, found: ProcessResult) -> FakeProcessRunner {
        FakeProcessRunner { request in
            if request.arguments.starts(with: ["repo", "view"]) {
                return ProcessResult(status: 0, stdout: Data(Self.repositoryJSON.utf8))
            }
            if request.arguments.first == "api" {
                guard let created else { throw ProcessError.timedOut(executable: "gh") }
                return created
            }
            return found
        }
    }

    @Test("A create whose answer is lost finds the pull request by its branch; without one it fails")
    func createLostAnswer() async throws {
        let draft = PullRequestDraft(base: "main", head: "fix-login", title: "Fix login", body: "", isDraft: true)
        let found = ProcessResult(status: 0, stdout: Data(Self.pullRequestJSON.utf8))
        let garbled = Self.lostAnswer(ProcessResult(status: 0, stdout: Data("not json".utf8)), found: found)
        let pullRequest = try await CLIGitHubClient(runner: garbled).createPullRequest(draft, in: repository)
        #expect(pullRequest.number == 12 && pullRequest.url.absoluteString == "https://github.com/o/r/pull/12")
        #expect(
            garbled.requests.last?.arguments == [
                "pr", "view", "fix-login", "--repo", "github.example.com/o/r", "--json",
                CLIGitHubClient.pullRequestFields,
            ]
        )
        let timedOut = Self.lostAnswer(nil, found: found)
        #expect(try await CLIGitHubClient(runner: timedOut).createPullRequest(draft, in: repository).number == 12)

        let none = ProcessResult(status: 1, stderr: Data("no pull requests found for branch \"fix-login\"\n".utf8))
        await #expect(throws: GitHubError.unexpectedOutput(command: "api pulls")) {
            try await CLIGitHubClient(runner: Self.lostAnswer(ProcessResult(status: 0), found: none))
                .createPullRequest(draft, in: repository)
        }
        await #expect(throws: GitHubError.timedOut) {
            try await CLIGitHubClient(runner: Self.lostAnswer(nil, found: none)).createPullRequest(
                draft,
                in: repository
            )
        }
        // A pull request of the branch into another base is not this one.
        let otherBase = Self.pullRequestJSON.replacingOccurrences(of: "\"main\"", with: "\"release\"")
        let wrong = Self.lostAnswer(nil, found: ProcessResult(status: 0, stdout: Data(otherBase.utf8)))
        await #expect(throws: GitHubError.timedOut) {
            try await CLIGitHubClient(runner: wrong).createPullRequest(draft, in: repository)
        }
    }

    @Test("A refused create says why in the API's words: an existing pull request, a missing remote")
    func createRefused() async {
        let existing = FakeProcessRunner { request in
            if request.arguments.starts(with: ["repo", "view"]) {
                return ProcessResult(status: 0, stdout: Data(Self.repositoryJSON.utf8))
            }
            let answer = """
                {"message":"Validation Failed","errors":[{"resource":"PullRequest","code":"custom",
                 "message":"A pull request already exists for o:fix-login."}],"status":"422"}
                """
            return ProcessResult(
                status: 1,
                stdout: Data(answer.utf8),
                stderr: Data("gh: Validation Failed (HTTP 422)\n".utf8)
            )
        }
        let draft = PullRequestDraft(base: "main", head: "fix-login", title: "T", body: "")
        await #expect(
            throws: GitHubError.commandFailed(
                command: "api pulls",
                message: "A pull request already exists for o:fix-login."
            )
        ) {
            try await CLIGitHubClient(runner: existing).createPullRequest(draft, in: repository)
        }
        // A refusal is no lost answer: nothing is looked up.
        #expect(existing.requests.count == 2)
        let noRemote = FakeProcessRunner { _ in
            ProcessResult(
                status: 1,
                stderr: Data(
                    "none of the git remotes configured for this repository point to a known GitHub host\n".utf8
                )
            )
        }
        await #expect(
            throws: GitHubError.commandFailed(
                command: "repo view",
                message: "none of the git remotes configured for this repository point to a known GitHub host"
            )
        ) {
            try await CLIGitHubClient(runner: noRemote).createPullRequest(draft, in: repository)
        }
        let signedOut = FakeProcessRunner { _ in ProcessResult(status: 4) }
        await #expect(throws: GitHubError.signedOut) {
            try await CLIGitHubClient(runner: signedOut).createPullRequest(draft, in: repository)
        }
    }

    @Test("Pull request for a branch: the branch's own, else the repository's latest, never a fork's by name")
    func pullRequestForBranch() async throws {
        let found = FakeProcessRunner { _ in ProcessResult(status: 0, stdout: Data("[\(Self.pullRequestJSON)]".utf8)) }
        #expect(
            try await CLIGitHubClient(runner: found).pullRequest(forBranch: "fix-login", head: nil, in: repository)?
                .state == .open
        )
        #expect(
            found.requests.first?.arguments == [
                "pr", "list", "--head", "fix-login", "--state", "all", "--limit", "20",
                "--json", CLIGitHubClient.pullRequestFields + ",isCrossRepository,headRefOid",
            ]
        )
        let none = FakeProcessRunner { _ in ProcessResult(status: 0, stdout: Data("[]".utf8)) }
        #expect(try await CLIGitHubClient(runner: none).pullRequest(forBranch: "x", head: nil, in: repository) == nil)

        func listed(_ number: Int, _ state: PullRequest.State, fork: Bool = false, head: String = "")
            -> CLIGitHubClient.ListedPullRequest
        {
            let pullRequest = PullRequest(
                number: number,
                url: URL(filePath: "/o/r/pull/\(number)"),
                title: "",
                state: state,
                isDraft: false,
                base: "main",
                head: "main"
            )
            return CLIGitHubClient.ListedPullRequest(
                pullRequest: pullRequest,
                isCrossRepository: fork,
                headCommit: head
            )
        }
        let forks = [listed(9, .open, fork: true, head: "f1"), listed(8, .open, fork: true, head: "f2")]
        #expect(CLIGitHubClient.pick(forks, head: nil) == nil)
        #expect(CLIGitHubClient.pick(forks, head: "f2")?.number == 8)
        let local = [listed(7, .merged, head: "old"), listed(5, .open, head: "now"), listed(3, .closed)]
        #expect(CLIGitHubClient.pick(local, head: nil)?.number == 5)
        #expect(CLIGitHubClient.pick(local, head: "old")?.number == 7)
        #expect(CLIGitHubClient.pick(forks + [listed(3, .closed)], head: "other")?.number == 3)
    }

    @Test("The description of a pull request is read as gh view prints it")
    func body() async throws {
        let runner = FakeProcessRunner { _ in
            ProcessResult(status: 0, stdout: Data(#"{"body":"Both\r\n\r\nGoes with web#7"}"#.utf8))
        }
        let body = try await CLIGitHubClient(runner: runner).pullRequestBody(12, in: repository)
        #expect(body == "Both\r\n\r\nGoes with web#7")
        #expect(runner.requests.map(\.arguments) == [["pr", "view", "12", "--json", "body"]])
    }

    @Test("Availability: not installed, signed out, ready")
    func availability() async throws {
        let missing = FakeProcessRunner { _ in throw ProcessError.executableNotFound("gh") }
        #expect(try await CLIGitHubClient(runner: missing).availability(in: repository) == .notInstalled)
        let signedOut = FakeProcessRunner { _ in ProcessResult(status: 1) }
        #expect(try await CLIGitHubClient(runner: signedOut).availability(in: repository) == .signedOut)
        let ready = FakeProcessRunner()
        #expect(try await CLIGitHubClient(runner: ready).availability(in: repository) == .ready)
        #expect(ready.requests.first?.arguments == CLIGitHubClient.authStatusArguments)
    }

    @Test("Cancellation is not mistaken for being signed out")
    func availabilityCancelled() async {
        let cancelled = FakeProcessRunner { _ in throw CancellationError() }
        await #expect(throws: CancellationError.self) {
            try await CLIGitHubClient(runner: cancelled).availability(in: repository)
        }
    }

    @Test("Exit status 4 means gh needs to sign in; other failures carry stderr")
    func errors() async {
        let auth = FakeProcessRunner { _ in ProcessResult(status: 4) }
        await #expect(throws: GitHubError.signedOut) {
            try await CLIGitHubClient(runner: auth).pullRequest(forBranch: "x", head: nil, in: repository)
        }
        let failing = FakeProcessRunner { _ in ProcessResult(status: 1, stderr: Data("\nno git remotes found\n".utf8)) }
        await #expect(throws: GitHubError.commandFailed(command: "pr list", message: "no git remotes found")) {
            try await CLIGitHubClient(runner: failing).pullRequest(forBranch: "x", head: nil, in: repository)
        }
        let garbage = FakeProcessRunner { _ in ProcessResult(status: 0, stdout: Data("not json".utf8)) }
        await #expect(throws: GitHubError.unexpectedOutput(command: "pr list")) {
            try await CLIGitHubClient(runner: garbage).pullRequest(forBranch: "x", head: nil, in: repository)
        }
    }
}
