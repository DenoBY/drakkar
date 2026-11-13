import DrakkarModel
import Foundation

/// What a request to fetch a repository came to.
package enum FetchOutcome: Sendable, Equatable {
    /// No fetch ran: the repository was fetched recently enough.
    case skipped
    /// A fetch ran and left every ref where it was.
    case unchanged
    /// A fetch ran and moved, added or removed a ref, or the refs could not be compared.
    case updated
}

/// The one place that runs `git fetch`, so every path shares one view of when a repository was last fetched.
///
/// Paths are the background interval, window activation and the Update project dialog. At most one fetch per
/// repository runs at a time: a second request joins the running one instead of starting another network process.
package actor RepositoryFetcher {
    private let git: any GitClient
    private let now: @Sendable () -> ContinuousClock.Instant
    private var running: [URL: Task<Result<FetchOutcome, any Error>, Never>] = [:]
    private var finished: [URL: ContinuousClock.Instant] = [:]
    /// Callers waiting for the running fetch of each repository, the one that started it included.
    private(set) var callers: [URL: Int] = [:]

    /// Creates a fetcher that runs `git fetch` through `git`; tests pass their own clock as `now`.
    package init(git: any GitClient, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.git = git
        self.now = now
    }

    /// Fetches `repository`, or joins the fetch already running for it.
    /// - Parameters:
    ///   - repository: The main checkout; worktrees share its refs.
    ///   - minimumAge: Skips the fetch when the repository was fetched, successfully or not, less than this ago.
    /// - Returns: `.skipped` when `minimumAge` skipped the fetch; otherwise whether it changed any ref.
    /// - Throws: What the fetch threw, for every caller that joined it.
    @discardableResult
    package func fetch(_ repository: URL, unlessFetchedWithin minimumAge: Duration? = nil) async throws -> FetchOutcome
    {
        let key = repository.standardizedFileURL
        if let task = running[key] {
            return try await wait(for: task, of: key).get()
        }
        if let minimumAge, let last = finished[key], now() - last < minimumAge { return .skipped }
        let git = self.git
        let task = Task<Result<FetchOutcome, any Error>, Never> {
            // The refs before and after, not git's report of what it updated: that text is translated.
            let before = try? await Self.tips(in: key, git: git)
            do {
                try await git.fetch(in: key)
            } catch {
                return .failure(error)
            }
            let after = try? await Self.tips(in: key, git: git)
            let outcome: FetchOutcome = if let before, let after, before == after { .unchanged } else { .updated }
            return .success(outcome)
        }
        running[key] = task
        let result = await wait(for: task, of: key)
        running[key] = nil
        finished[key] = now()
        return try result.get()
    }

    private func wait(
        for task: Task<Result<FetchOutcome, any Error>, Never>,
        of key: URL
    ) async -> Result<FetchOutcome, any Error> {
        callers[key, default: 0] += 1
        defer { callers[key, default: 1] -= 1 }
        return await task.value
    }

    /// The commit of every branch, remote branch and tag, by full name.
    private static func tips(in repository: URL, git: any GitClient) async throws -> [String: String] {
        let refs = try await git.refs(in: repository)
        return Dictionary(refs.map { ($0.fullName, $0.target) }, uniquingKeysWith: { first, _ in first })
    }
}
