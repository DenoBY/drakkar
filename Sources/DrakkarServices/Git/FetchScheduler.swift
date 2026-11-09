import DrakkarCore
import DrakkarModel
import Foundation

/// Fetches open repositories in the background on the interval from Settings.
package struct FetchScheduler: Sendable {
    /// Result of one background fetch.
    package struct Report: Sendable {
        package var repository: URL
        /// `nil` when the fetch succeeded.
        package var error: GitError?
        /// Whether the fetch moved a ref; `.updated` when it failed, as nothing says what it reached.
        package var outcome: FetchOutcome

        package init(repository: URL, error: GitError?, outcome: FetchOutcome = .updated) {
            self.repository = repository
            self.error = error
            self.outcome = outcome
        }
    }

    private let fetcher: RepositoryFetcher

    /// Creates a scheduler that fetches through `fetcher`.
    package init(fetcher: RepositoryFetcher) {
        self.fetcher = fetcher
    }

    /// Returns the fetch interval set in `settings`, `nil` when background fetch is off.
    package static func interval(from settings: Settings) -> Duration? {
        settings.fetchIntervalMinutes > 0 ? .seconds(settings.fetchIntervalMinutes * 60) : nil
    }

    /// Fetches every repository once per `interval`, the first time after one interval.
    ///
    /// Repositories are fetched one after another so a slow remote does not pile up
    /// parallel network processes. Stop the schedule by ending the iteration; restart it
    /// with a new interval when the setting changes.
    /// - Parameters:
    ///   - interval: Pause between rounds.
    ///   - repositories: Repositories to fetch, asked anew every round.
    /// - Returns: A report per fetched repository.
    package func reports(
        every interval: Duration,
        repositories: @escaping @Sendable () async -> [URL]
    ) -> AsyncStream<Report> {
        let fetcher = self.fetcher
        return AsyncStream { continuation in
            let rounds = Task {
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(for: interval)
                    } catch {
                        break
                    }
                    for repository in await repositories() {
                        guard let report = await Self.fetch(repository, with: fetcher) else { break }
                        continuation.yield(report)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in rounds.cancel() }
        }
    }

    /// Fetches one repository, `nil` when the schedule was stopped meanwhile.
    private static func fetch(_ repository: URL, with fetcher: RepositoryFetcher) async -> Report? {
        guard !Task.isCancelled else { return nil }
        do {
            let outcome = try await fetcher.fetch(repository)
            return Report(repository: repository, error: nil, outcome: outcome)
        } catch let error as GitError {
            return Report(repository: repository, error: error)
        } catch is CancellationError {
            return nil
        } catch {
            return Report(
                repository: repository,
                error: .commandFailed(command: "fetch", status: -1, message: error.localizedDescription)
            )
        }
    }
}
