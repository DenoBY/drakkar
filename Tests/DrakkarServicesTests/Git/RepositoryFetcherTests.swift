import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite("RepositoryFetcher")
struct RepositoryFetcherTests {
    private let repo = URL(filePath: "/repos/a", directoryHint: .isDirectory)

    private final class Clock: @unchecked Sendable {
        var instant = ContinuousClock.now
        func advance(_ seconds: Int) { instant += .seconds(seconds) }
    }

    @Test("A fetch within the minimum age is skipped, an older one runs; no age always runs")
    func throttle() async throws {
        let runner = FakeProcessRunner { _ in ProcessResult(status: 0) }
        let clock = Clock()
        let fetcher = RepositoryFetcher(git: CLIGitClient(runner: runner), now: { clock.instant })

        #expect(try await fetcher.fetch(repo, unlessFetchedWithin: .seconds(60)))
        clock.advance(30)
        #expect(try await fetcher.fetch(repo, unlessFetchedWithin: .seconds(60)) == false)
        #expect(try await fetcher.fetch(repo))
        clock.advance(61)
        #expect(try await fetcher.fetch(repo, unlessFetchedWithin: .seconds(60)))
        #expect(runner.requests.count == 3)
    }

    @Test("A failed fetch counts for the throttle and rethrows")
    func failureThrottled() async throws {
        let runner = FakeProcessRunner { _ in ProcessResult(status: 128, stderr: Data("fatal: offline\n".utf8)) }
        let fetcher = RepositoryFetcher(git: CLIGitClient(runner: runner))
        await #expect(throws: GitError.self) { try await fetcher.fetch(repo, unlessFetchedWithin: .seconds(60)) }
        #expect(try await fetcher.fetch(repo, unlessFetchedWithin: .seconds(60)) == false)
        #expect(runner.requests.count == 1)
    }

    @Test("Overlapping requests share one git fetch")
    func coalescing() async throws {
        let runner = FakeProcessRunner { _ in
            Thread.sleep(forTimeInterval: 0.2)
            return ProcessResult(status: 0)
        }
        let fetcher = RepositoryFetcher(git: CLIGitClient(runner: runner))
        async let first = fetcher.fetch(repo)
        async let second = fetcher.fetch(repo)
        async let third = fetcher.fetch(repo, unlessFetchedWithin: .seconds(60))
        let results = try await [first, second, third]
        #expect(results.allSatisfy { $0 })
        #expect(runner.requests.count == 1)
    }
}
