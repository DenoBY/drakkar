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

    @Test("Create arguments carry base, head, title, body and draft")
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
                "--body", "Body\nlines", "--draft",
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
        let draft = PullRequestDraft(base: "main", head: "fix-login", title: "Fix login", body: "")
        let pullRequest = try await client.createPullRequest(draft, in: repository)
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

    @Test("Pull request for a branch: the latest one or nil")
    func pullRequestForBranch() async throws {
        let found = FakeProcessRunner { _ in ProcessResult(status: 0, stdout: Data("[\(Self.pullRequestJSON)]".utf8)) }
        #expect(
            try await CLIGitHubClient(runner: found).pullRequest(forBranch: "fix-login", in: repository)?.state == .open
        )
        #expect(
            found.requests.first?.arguments == [
                "pr", "list", "--head", "fix-login", "--state", "all", "--limit", "1",
                "--json", CLIGitHubClient.pullRequestFields,
            ]
        )
        let none = FakeProcessRunner { _ in ProcessResult(status: 0, stdout: Data("[]".utf8)) }
        #expect(try await CLIGitHubClient(runner: none).pullRequest(forBranch: "x", in: repository) == nil)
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
            try await CLIGitHubClient(runner: auth).pullRequest(forBranch: "x", in: repository)
        }
        let failing = FakeProcessRunner { _ in ProcessResult(status: 1, stderr: Data("\nno git remotes found\n".utf8)) }
        await #expect(throws: GitHubError.commandFailed(command: "pr list", message: "no git remotes found")) {
            try await CLIGitHubClient(runner: failing).pullRequest(forBranch: "x", in: repository)
        }
        let garbage = FakeProcessRunner { _ in ProcessResult(status: 0, stdout: Data("not json".utf8)) }
        await #expect(throws: GitHubError.unexpectedOutput(command: "pr list")) {
            try await CLIGitHubClient(runner: garbage).pullRequest(forBranch: "x", in: repository)
        }
    }
}
