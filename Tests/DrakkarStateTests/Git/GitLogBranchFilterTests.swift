import DrakkarModel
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

    @Test("A double-click adds the branch to the filter, and git reads every branch in it")
    func adds() async {
        let (log, harness) = await openLog()
        log.addBranch(main)
        #expect(log.filters.branches == [main])
        log.addBranch(topic)
        #expect(log.filters.branches == [main, topic])
        #expect(GitLogStore.query(for: log.filters.gitSide, now: Date()).scope == .revisions(["main", "topic"]))
        withExtendedLifetime(harness) {}
    }

    @Test("HEAD in the filter is read with the branches the repository still has, as no ref list names it")
    func head() {
        let refs = ["main", "topic"].map {
            BranchRef(name: $0, fullName: "refs/heads/\($0)", kind: .local, target: "abc")
        }
        #expect(GitLogStore.held([LogBranch.head, "main", "gone"], in: refs) == [LogBranch.head, "main"])
        #expect(GitLogStore.held([LogBranch.head], in: []) == [LogBranch.head])
    }

    @Test("A double-click on a branch in the filter leaves the filter as it was")
    func keeps() async {
        let (log, harness) = await openLog()
        log.filters.branches = [main, topic]
        log.addBranch(topic)
        #expect(log.filters.branches == [main, topic])
        withExtendedLifetime(harness) {}
    }

    @Test("A double-click touches the branch filter alone")
    func leavesOtherFilters() async {
        let (log, harness) = await openLog()
        log.filters.author = "anna"
        log.addBranch(topic)
        #expect(log.filters.branches == [topic])
        #expect(log.filters.author == "anna")
        withExtendedLifetime(harness) {}
    }

    @Test("In a folder of several a branch counts per project; one filtered in every project covers them all")
    func projects() async {
        let (log, harness) = await openLog()
        let web = LogBranch(ref: "main", project: "web")
        let api = LogBranch(ref: "main", project: "api")
        log.addBranch(web)
        log.addBranch(api)
        #expect(log.filters.branches == [web, api])
        log.filters.branches = [main]
        log.addBranch(web)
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
