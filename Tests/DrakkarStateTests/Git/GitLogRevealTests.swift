import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Git log on a commit")
struct GitLogRevealTests {
    /// A log of `count` commits, newest first; the first seven characters of each hash are its own.
    private func history(_ count: Int) -> [Commit] {
        (0..<count).map { index in
            Commit(
                hash: String(format: "%07x", index) + "0123456789abcdef",
                parents: [],
                author: "anna",
                email: "a@example.com",
                date: Date(timeIntervalSince1970: TimeInterval(2_000_000_000 - index)),
                subject: "Commit \(index)"
            )
        }
    }

    private func openLog(_ commits: [Commit]) async -> (GitLogStore, Harness) {
        var repository = FakeRepository()
        repository.commits = commits
        let harness = Harness(repository: repository)
        let project = await harness.open()
        let log = GitLogStore(project: project, services: .fake)
        await log.reload()
        return (log, harness)
    }

    @Test("A commit older than those read is read back to, twice as far each time, and selected")
    func readsBackToAnOldCommit() async {
        let commits = history(2500)
        let (log, harness) = await openLog(commits)
        #expect(log.commits.count == GitLogStore.limit)
        #expect(log.isTruncated)
        let old = commits[2200]
        log.reveal(old.hash)
        #expect(await eventually { log.selectedHash == old.hash })
        #expect(log.commits.count == 2500)
        #expect(!log.isTruncated)
        #expect(log.revealCount == 1)
        #expect(harness.git.repository.withLock { $0.logLimits }.suffix(3) == [1000, 2000, 4000])
        #expect(await eventually { harness.git.repository.withLock { $0.diffedCommits }.last == old.hash })
    }

    @Test("A commit the filters hide clears them and is selected by the start of its hash")
    func clearsFiltersThatHideIt() async {
        let commits = history(20)
        let (log, _) = await openLog(commits)
        log.filters.text = "Commit 3"
        #expect(log.selectedHash == commits[3].hash)
        log.reveal(String(commits[12].hash.prefix(7)).uppercased())
        #expect(log.filters == LogFilters())
        #expect(log.selectedHash == commits[12].hash)
        #expect(log.revealCount == 1)
    }

    @Test("A hash not in the history reads the log to its end and leaves the selection")
    func unknownCommit() async {
        let commits = history(1500)
        let (log, harness) = await openLog(commits)
        let first = log.selectedHash
        log.reveal("fffffff")
        #expect(await eventually { harness.git.repository.withLock { $0.logLimits }.last == 2000 })
        #expect(await eventually { !log.isTruncated && log.commits.count == 1500 })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(harness.git.repository.withLock { $0.logLimits }.count == 3)
        #expect(log.selectedHash == first)
        #expect(log.revealCount == 0)
    }
}
