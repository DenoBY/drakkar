import Foundation

/// Whether pull requests can be made from this Mac.
package enum GitHubAvailability: Sendable, Hashable {
    /// The `gh` command line is not installed.
    case notInstalled
    /// `gh` is installed but not signed in to GitHub.
    case signedOut
    case ready
}

/// A pull request to open.
package struct PullRequestDraft: Sendable, Hashable {
    /// Branch the pull request goes into.
    package var base: String
    /// Branch on the remote with the changes.
    package var head: String
    package var title: String
    package var body: String
    package var isDraft: Bool

    package init(base: String, head: String, title: String, body: String, isDraft: Bool = false) {
        self.base = base
        self.head = head
        self.title = title
        self.body = body
        self.isDraft = isDraft
    }
}

/// A pull request on GitHub.
package struct PullRequest: Sendable, Hashable, Decodable {
    /// Whether the pull request is still open, closed unmerged, or merged.
    package enum State: String, Sendable, Hashable, Decodable {
        case open = "OPEN"
        case closed = "CLOSED"
        case merged = "MERGED"
    }

    package var number: Int
    package var url: URL
    package var title: String
    package var state: State
    package var isDraft: Bool
    /// Branch the pull request goes into.
    package var base: String
    /// Branch with the changes.
    package var head: String

    package init(number: Int, url: URL, title: String, state: State, isDraft: Bool, base: String, head: String) {
        self.number = number
        self.url = url
        self.title = title
        self.state = state
        self.isDraft = isDraft
        self.base = base
        self.head = head
    }

    private enum CodingKeys: String, CodingKey {
        case number, url, title, state, isDraft
        case base = "baseRefName"
        case head = "headRefName"
    }
}

/// Why a GitHub operation failed.
package enum GitHubError: Error, Sendable, Hashable {
    case notInstalled
    case signedOut
    /// `gh` exited with an error; `message` is its first line of stderr.
    case commandFailed(command: String, message: String)
    /// `gh` printed something that is not what its documentation promises.
    case unexpectedOutput(command: String)
    case timedOut
}

/// Pull requests through the GitHub command line `gh`.
package protocol GitHubClient: Sendable {
    /// Returns whether `gh` is installed and signed in.
    /// - Throws: `CancellationError` only; a check that cannot run reports `.signedOut`.
    func availability(in repository: URL) async throws -> GitHubAvailability

    /// Opens a pull request; the head branch must already be pushed.
    func createPullRequest(_ draft: PullRequestDraft, in repository: URL) async throws -> PullRequest

    /// Returns the pull request of `branch`, `nil` when there is none.
    ///
    /// - Parameters:
    ///   - branch: The branch on the remote.
    ///   - head: The commit the branch is at on the remote, when known: a pull request at it is the branch's
    ///     own, even from a fork; others of the same name are taken only from the repository itself.
    ///   - repository: A working copy of the repository.
    /// - Returns: The pull request, `nil` when none is the branch's.
    /// - Throws: `GitHubError`.
    func pullRequest(forBranch branch: String, head: String?, in repository: URL) async throws -> PullRequest?

    /// Returns the description of the pull request `number` of the repository of `repository` as it is now,
    /// with any edits made on GitHub.
    /// - Throws: `GitHubError`.
    func pullRequestBody(_ number: Int, in repository: URL) async throws -> String

    /// Replaces the description of the pull request `number` of the repository of `repository` with `body`.
    /// - Throws: `GitHubError`.
    func editPullRequestBody(_ number: Int, body: String, in repository: URL) async throws
}
