import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("RepositoryFetcher")
struct RepositoryFetcherTests {
    private let repo = URL(filePath: "/repos/a", directoryHint: .isDirectory)

    private final class Clock: @unchecked Sendable {
        var instant = ContinuousClock.now
        func advance(_ seconds: Int) { instant += .seconds(seconds) }
    }

    private static func fetches(_ runner: FakeProcessRunner) -> Int {
        runner.requests.count { $0.arguments.contains("fetch") }
    }

    @Test("A fetch within the minimum age is skipped, an older one runs; no age always runs")
    func throttle() async throws {
        let runner = FakeProcessRunner { _ in ProcessResult(status: 0) }
        let clock = Clock()
        let fetcher = RepositoryFetcher(git: CLIGitClient(runner: runner), now: { clock.instant })

        #expect(try await fetcher.fetch(repo, unlessFetchedWithin: .seconds(60)) == .unchanged)
        clock.advance(30)
        #expect(try await fetcher.fetch(repo, unlessFetchedWithin: .seconds(60)) == .skipped)
        #expect(try await fetcher.fetch(repo) == .unchanged)
        clock.advance(61)
        #expect(try await fetcher.fetch(repo, unlessFetchedWithin: .seconds(60)) == .unchanged)
        #expect(Self.fetches(runner) == 3)
    }

    @Test("A failed fetch counts for the throttle and rethrows")
    func failureThrottled() async throws {
        let runner = FakeProcessRunner { _ in ProcessResult(status: 128, stderr: Data("fatal: offline\n".utf8)) }
        let fetcher = RepositoryFetcher(git: CLIGitClient(runner: runner))
        await #expect(throws: GitError.self) { try await fetcher.fetch(repo, unlessFetchedWithin: .seconds(60)) }
        #expect(try await fetcher.fetch(repo, unlessFetchedWithin: .seconds(60)) == .skipped)
        #expect(Self.fetches(runner) == 1)
    }

    @Test("Overlapping requests share one git fetch")
    func coalescing() async throws {
        // The fetch holds until all three callers wait for it, however late each arrives.
        let open = Mutex(false)
        let runner = FakeProcessRunner { request in
            if request.arguments.contains("fetch") {
                while !open.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) }
            }
            return ProcessResult(status: 0)
        }
        let fetcher = RepositoryFetcher(git: CLIGitClient(runner: runner))
        async let first = fetcher.fetch(repo)
        async let second = fetcher.fetch(repo)
        async let third = fetcher.fetch(repo, unlessFetchedWithin: .seconds(60))
        #expect(await eventually { await fetcher.callers[repo.standardizedFileURL] == 3 })
        open.withLock { $0 = true }
        let results = try await [first, second, third]
        #expect(results.allSatisfy { $0 == .unchanged })
        #expect(Self.fetches(runner) == 1)
    }

    @Test(
        "A fetch that brings nothing says so; one that moves a remote branch, adds or prunes one says it updated",
        .enabled(if: TempRepository.gitAvailable)
    )
    func outcome() async throws {
        let remote = try await TempRepository()
        try remote.write("a.txt", "one\n")
        try await remote.commitAll("one")
        let mine = remote.sibling("mine")
        try await TempRepository.git(["clone", "--quiet", remote.url.path(), mine.path()], in: remote.url)
        let fetcher = RepositoryFetcher(git: TempRepository.client)

        #expect(try await fetcher.fetch(mine) == .unchanged)

        try remote.write("a.txt", "two\n")
        try await remote.commitAll("two")
        #expect(try await fetcher.fetch(mine) == .updated)
        #expect(try await fetcher.fetch(mine) == .unchanged)

        try await remote.git("branch", "feature")
        #expect(try await fetcher.fetch(mine) == .updated)
        try await remote.git("branch", "-D", "feature")
        #expect(try await fetcher.fetch(mine) == .updated)
        #expect(try await fetcher.fetch(mine) == .unchanged)
    }
}
