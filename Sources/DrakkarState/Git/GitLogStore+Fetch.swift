import DrakkarModel
import DrakkarServices
import Foundation

/// Fetch and refresh of the Git log's bar: every repository of the project fetched now, then the log read again.
extension GitLogStore {
    /// Fetches every repository of the project, one after another, then reads the log again with its filters and
    /// selection; a click while it runs does nothing.
    ///
    /// Fetches even with background fetch off and right after another fetch, as the user asked for it; joins a
    /// fetch of the same repository already running. What failed goes to the project's notice, `Fetch failed`;
    /// a success tells nothing, as the log shows it. Goes on when the panel closes: the store outlives it.
    package func fetchAndRefresh() async {
        guard !isFetching, let project else { return }
        isFetching = true
        defer { isFetching = false }
        // The last failure cleared first, so a failure like it is shown again; another notice stays.
        if case .fetchFailed = project.notice { project.show(gitLogNotice: nil) }
        var lines: [String] = []
        for name in projectOrder {
            guard let store = store(of: name), store.repository.isGit else { continue }
            let outcome: FetchOutcome
            do {
                outcome = try await store.services.fetcher.fetch(store.project.root)
            } catch {
                let failed = Self.fetchFailureLines(error, remotes: remotes(of: name))
                lines += failed.map { line in name.map { "\($0) · \(line)" } ?? line }
                // A remote fetched before another failed may have moved refs.
                outcome = .updated
            }
            await store.gitState.refresh(after: outcome)
        }
        await reload()
        // Re-check after await: the project may have closed meanwhile.
        guard !lines.isEmpty, let project = self.project else { return }
        project.show(gitLogNotice: .fetchFailed(lines: lines))
    }

    /// The lines of `Fetch failed` for an error of `git fetch --all`: one per remote git could not fetch, or one
    /// with the error's sentence when git named none.
    ///
    /// - Parameters:
    ///   - error: What the fetch threw.
    ///   - remotes: The repository's remotes, which name the one a single-remote fetch failed on.
    /// - Returns: `Couldn’t fetch origin: Could not resolve host: github.com` and the like.
    static func fetchFailureLines(_ error: any Error, remotes: [String]) -> [String] {
        if case .commandFailed(_, _, _, let output) = error as? GitError {
            let failures = GitParser.fetchFailures(output, remotes: remotes)
            if !failures.isEmpty { return failures.map(\.line) }
        }
        return [FetchFailure(remote: nil, reason: ErrorText.of(error)).line]
    }
}
