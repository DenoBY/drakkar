import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Git log search")
struct GitLogSearchTests {
    private func commit(_ hash: String, _ subject: String) -> Commit {
        Commit(hash: hash, parents: [], author: "anna", email: "a@example.com", date: Date(), subject: subject)
    }

    @Test("Typing reads the files of the commit it lands on once, after the keys stop, not on every key")
    func typingReadsFilesOnce() async {
        var repository = FakeRepository()
        repository.commits = [
            commit("a1", "Add the order page"), commit("b2", "Fix the coupon total"),
            commit("c3", "Fix the coupon rounding"), commit("d4", "Docs"),
        ]
        let harness = Harness(repository: repository)
        let project = await harness.open()
        let log = GitLogStore(project: project, services: .fake)
        await log.reload()
        #expect(await eventually { harness.git.repository.withLock { $0.diffedCommits } == ["a1"] })
        for text in ["c", "co", "cou", "coup", "coupon r"] {
            log.filters.text = text
        }
        #expect(log.selectedHash == "c3")
        #expect(await eventually { harness.git.repository.withLock { $0.diffedCommits }.count == 2 })
        try? await Task.sleep(for: GitLogStore.typingPause * 2)
        #expect(harness.git.repository.withLock { $0.diffedCommits } == ["a1", "c3"])
    }
}
