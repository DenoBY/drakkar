import DrakkarCore
import Foundation

/// The one place that runs `git fetch`, so every path shares one view of when a repository was last fetched.
///
/// Paths are the background interval, window activation and the Update project dialog. At most one fetch per
/// repository runs at a time: a second request joins the running one instead of starting another network process.
package actor RepositoryFetcher {
    private let git: any GitClient
    private let now: @Sendable () -> ContinuousClock.Instant
    private var running: [URL: Task<Result<Void, any Error>, Never>] = [:]
    private var finished: [URL: ContinuousClock.Instant] = [:]

    /// Creates a fetcher that runs `git fetch` through `git`; tests pass their own clock as `now`.
    package init(git: any GitClient, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.git = git
        self.now = now
    }

    /// Fetches `repository`, or joins the fetch already running for it.
    /// - Parameters:
    ///   - repository: The main checkout; worktrees share its refs.
    ///   - minimumAge: Skips the fetch when the repository was fetched, successfully or not, less than this ago.
    /// - Returns: `false` when the fetch was skipped by `minimumAge`, `true` when a fetch finished.
    /// - Throws: What the fetch threw, for every caller that joined it.
    @discardableResult
    package func fetch(_ repository: URL, unlessFetchedWithin minimumAge: Duration? = nil) async throws -> Bool {
        let key = repository.standardizedFileURL
        if let task = running[key] {
            try await task.value.get()
            return true
        }
        if let minimumAge, let last = finished[key], now() - last < minimumAge { return false }
        let git = self.git
        let task = Task<Result<Void, any Error>, Never> {
            do {
                try await git.fetch(in: key)
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        running[key] = task
        let result = await task.value
        running[key] = nil
        finished[key] = now()
        try result.get()
        return true
    }
}
