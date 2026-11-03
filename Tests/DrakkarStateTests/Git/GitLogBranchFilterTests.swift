import DrakkarCore
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Git log Branch filter")
struct GitLogBranchFilterTests {
    private let main = LogBranch(ref: "main")
    private let topic = LogBranch(ref: "topic")
    private let extra = LogBranch(ref: "extra")

    private func openLog() async -> (GitLogStore, Harness) {
        let harness = Harness(repository: FakeRepository())
        let project = await harness.open()
        return (GitLogStore(project: project, services: .fake), harness)
    }

    /// Both clicks of a double-click, as the tree delivers them.
    private func doubleClick(_ branch: LogBranch, in log: GitLogStore) {
        log.clickBranch(branch)
        log.addBranch(branch)
    }

    @Test("A click filters by the branch alone, and clears the filter when it is the branch filtered by")
    func click() async {
        let (log, harness) = await openLog()
        log.filters.branches = [main, topic]
        log.clickBranch(main)
        #expect(log.filters.branches == [main])
        log.clickBranch(main)
        #expect(log.filters.branches.isEmpty)
        withExtendedLifetime(harness) {}
    }

    @Test("A double-click adds the branch to the filter, whatever its first click did")
    func doubleClickAdds() async {
        let (log, harness) = await openLog()
        doubleClick(main, in: log)
        #expect(log.filters.branches == [main])
        doubleClick(topic, in: log)
        #expect(log.filters.branches == [main, topic])
        #expect(GitLogStore.query(for: log.filters.gitSide, now: Date()).scope == .revisions(["main", "topic"]))
        withExtendedLifetime(harness) {}
    }

    @Test("A double-click on a branch in the filter leaves the filter as it was")
    func doubleClickKeeps() async {
        let (log, harness) = await openLog()
        log.filters.branches = [main]
        doubleClick(main, in: log)
        #expect(log.filters.branches == [main])
        log.filters.branches = [main, topic]
        doubleClick(topic, in: log)
        #expect(log.filters.branches == [main, topic])
        // A third click arrives as one more add.
        log.addBranch(topic)
        #expect(log.filters.branches == [main, topic])
        withExtendedLifetime(harness) {}
    }

    @Test("A double-click touches the branch filter alone")
    func doubleClickLeavesOtherFilters() async {
        let (log, harness) = await openLog()
        log.filters.branches = [main]
        log.filters.author = "anna"
        doubleClick(topic, in: log)
        #expect(log.filters.branches == [main, topic])
        #expect(log.filters.author == "anna")
        withExtendedLifetime(harness) {}
    }

    @Test("A click is taken back only by a double-click on its branch while the filter is what the click left")
    func staleClick() async {
        let (log, harness) = await openLog()
        log.filters.branches = [extra]
        log.clickBranch(main)
        log.filters.branches = [topic]
        log.addBranch(main)
        #expect(log.filters.branches == [topic, main])

        log.filters.branches = [extra]
        log.clickBranch(main)
        log.addBranch(topic)
        #expect(log.filters.branches == [main, topic])
        withExtendedLifetime(harness) {}
    }

    @Test("In a folder of several a branch counts per project; one filtered in every project covers them all")
    func projects() async {
        let (log, harness) = await openLog()
        let web = LogBranch(ref: "main", project: "web")
        let api = LogBranch(ref: "main", project: "api")
        doubleClick(web, in: log)
        doubleClick(api, in: log)
        #expect(log.filters.branches == [web, api])
        log.filters.branches = [main]
        doubleClick(web, in: log)
        #expect(log.filters.branches == [main])

        var filters = LogFilters()
        filters.branches = [web, LogBranch(ref: "topic")]
        let own = GitLogStore.filters(filters, of: "api", prefix: "api/", nested: [])
        #expect(own?.branches == [LogBranch(ref: "topic")])
        filters.branches = [web]
        #expect(GitLogStore.filters(filters, of: "api", prefix: "api/", nested: []) == nil)
        withExtendedLifetime(harness) {}
    }

    @Test("A press in the popover takes one of several out; any other press makes it the filter alone")
    func choose() async {
        let (log, harness) = await openLog()
        log.filters.branches = [main, topic]
        log.chooseBranch(main)
        #expect(log.filters.branches == [topic])
        log.chooseBranch(topic)
        #expect(log.filters.branches == [topic])
        log.chooseBranch(extra)
        #expect(log.filters.branches == [extra])
        withExtendedLifetime(harness) {}
    }
}
