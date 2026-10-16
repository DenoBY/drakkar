import Testing

@testable import DrakkarState

@Suite("FinishBlock")
struct FinishBlockTests {
    @Test("A fresh workspace has nothing to merge or push")
    func fresh() {
        #expect(FinishBlock.merge(commitsAhead: 0, hasUncommitted: false, isMerged: false) == .noCommits)
        #expect(FinishBlock.push(commitsAhead: 0, hasUncommitted: false, isMerged: false) == .noCommits)
    }

    @Test("Only uncommitted changes ask for a commit")
    func uncommittedOnly() {
        #expect(FinishBlock.merge(commitsAhead: 0, hasUncommitted: true, isMerged: false) == .commitFirst)
        #expect(FinishBlock.push(commitsAhead: 0, hasUncommitted: true, isMerged: false) == .commitFirst)
    }

    @Test("Commits ahead, or an unknown count, offer everything")
    func offered() {
        #expect(FinishBlock.merge(commitsAhead: 2, hasUncommitted: true, isMerged: false) == nil)
        #expect(FinishBlock.push(commitsAhead: 1, hasUncommitted: false, isMerged: false) == nil)
        #expect(FinishBlock.merge(commitsAhead: nil, hasUncommitted: false, isMerged: false) == nil)
    }

    @Test("A merged workspace cannot merge again")
    func merged() {
        #expect(FinishBlock.merge(commitsAhead: 3, hasUncommitted: false, isMerged: true) == .merged)
        #expect(FinishBlock.push(commitsAhead: 3, hasUncommitted: false, isMerged: true) == nil)
    }

    @Test("A merged workspace wholly in its base has nothing to push either, and says so")
    func mergedWhole() {
        #expect(FinishBlock.merge(commitsAhead: 0, hasUncommitted: false, isMerged: true) == .merged)
        #expect(FinishBlock.push(commitsAhead: 0, hasUncommitted: false, isMerged: true) == .merged)
        #expect(FinishBlock.push(commitsAhead: 0, hasUncommitted: true, isMerged: true) == .merged)
    }

    @Test("Reasons read as the menu shows them")
    func reasons() {
        #expect(FinishBlock.noCommits.reason == "No commits yet")
        #expect(FinishBlock.commitFirst.reason == "Commit first")
        #expect(FinishBlock.merged.reason == "Already merged")
    }
}
