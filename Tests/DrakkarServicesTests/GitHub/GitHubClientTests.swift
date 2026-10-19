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

    @Test("Create arguments carry base, head, title and draft, and read the body from stdin")
    func createArguments() {
        let draft = PullRequestDraft(
            base: "main",
            head: "fix-login",
            title: "Fix login",
            body: "Body\nlines",
            isDraft: true
        )
        #expect(
            CLIGitHubClient.createArguments(draft) == [
                "pr", "create", "--base", "main", "--head", "fix-login", "--title", "Fix login",
                "--body-file", "-", "--draft",
            ]
        )
    }

    @Test("Create opens the pull request, then reads it back by the printed URL")
    func create() async throws {
        let runner = FakeProcessRunner { request in
            if request.arguments.starts(with: ["pr", "create"]) {
                return ProcessResult(
                    status: 0,
                    stdout: Data("Creating pull request\nhttps://github.com/o/r/pull/12\n".utf8)
                )
            }
            return ProcessResult(status: 0, stdout: Data(Self.pullRequestJSON.utf8))
        }
        let client = CLIGitHubClient(runner: runner)
        let draft = PullRequestDraft(base: "main", head: "fix-login", title: "Fix login", body: "Новый вход: й")
        let pullRequest = try await client.createPullRequest(draft, in: repository)
        #expect(runner.requests.first?.input == Data("Новый вход: й".utf8))
        #expect(pullRequest.number == 12)
        #expect(pullRequest.isDraft)
        #expect(pullRequest.head == "fix-login")
        #expect(
            runner.requests.last?.arguments == [
                "pr", "view", "https://github.com/o/r/pull/12", "--json", CLIGitHubClient.pullRequestFields,
            ]
        )
        #expect(runner.requests.allSatisfy { $0.executable == "gh" && $0.currentDirectory == repository })
        #expect(runner.requests.allSatisfy { $0.environment["GH_PROMPT_DISABLED"] == "1" })
    }

    @Test("A pull request read back after create that fails still counts as made, from the printed URL")
    func createdWithoutView() async throws {
        let runner = FakeProcessRunner { request in
            if request.arguments.starts(with: ["pr", "create"]) {
                return ProcessResult(status: 0, stdout: Data("https://github.com/o/r/pull/12\n".utf8))
            }
            return ProcessResult(status: 1, stderr: Data("HTTP 502\n".utf8))
        }
        let draft = PullRequestDraft(base: "main", head: "fix-login", title: "Fix login", body: "", isDraft: true)
        let pullRequest = try await CLIGitHubClient(runner: runner).createPullRequest(draft, in: repository)
        #expect(pullRequest.number == 12)
        #expect(pullRequest.url.absoluteString == "https://github.com/o/r/pull/12")
        #expect(pullRequest.state == .open && pullRequest.isDraft && pullRequest.base == "main")
        #expect(CLIGitHubClient.created(draft, at: "Creating pull request") == nil)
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
