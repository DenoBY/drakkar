import DrakkarModel
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Git log branch tree")
struct GitLogBranchTreeTests {
    private static func local(_ name: String, current: Bool = false) -> BranchRef {
        BranchRef(name: name, fullName: "refs/heads/\(name)", kind: .local, target: "abc", isCurrent: current)
    }

    private static func remote(_ name: String) -> BranchRef {
        BranchRef(name: name, fullName: "refs/remotes/\(name)", kind: .remote, target: "abc")
    }

    private static func project(_ name: String, refs: [BranchRef]) -> LogProject {
        LogProject(
            name: name,
            folder: URL(filePath: "/tmp/\(name)"),
            prefix: "\(name)/",
            refs: refs,
            remotes: ["origin"]
        )
    }

    private func openLog(refs: [BranchRef]) async -> (GitLogStore, Harness) {
        let harness = Harness(repository: FakeRepository())
        let project = await harness.open()
        let log = GitLogStore(project: project, services: .fake)
        await log.reload()
        log.refs = refs
        log.remotes = ["origin"]
        return (log, harness)
    }

    private static func titles(_ rows: [BranchTreeRow]) -> [String] {
        rows.map { String(repeating: "  ", count: $0.depth) + $0.title }
    }

    @Test("One repository: HEAD, Local open with favourites first and folders, Remote closed until opened")
    func singleRepository() async {
        let refs = [
            Self.local("feature/login", current: true), Self.local("fix/typo"), Self.local("release"),
            Self.remote("origin/topic"),
        ]
        let (log, harness) = await openLog(refs: refs)
        log.project?.gitState.toggleFavourite(Self.local("release"))
        let tree = GitLogBranchTree(store: log)

        let rows = tree.rows()
        #expect(
            Self.titles(rows) == [
                "HEAD (current branch)", "Local", "  release", "  feature", "    login", "  fix", "Remote",
            ]
        )
        #expect(rows[0].isHead && rows[0].ref == LogBranch.head)
        #expect(rows[2].isFavourite && rows[2].key == BranchKey(project: nil, ref: "refs/heads/release"))
        #expect(rows[3].icon == .folder && rows[4].icon == .branch)
        #expect(!rows[5].isOpen && !rows[6].isOpen)

        tree.toggle(group: "Remote")
        #expect(Self.titles(tree.rows()).suffix(3) == ["Remote", "  origin", "    topic"])
        tree.toggle(group: "Local")
        #expect(Self.titles(tree.rows()) == ["HEAD (current branch)", "Local", "Remote", "  origin", "    topic"])
        withExtendedLifetime(harness) {}
    }

    @Test("A folder of several: each project with its branch, closed; opened, its branches and Remote")
    func severalRepositories() async {
        let (log, harness) = await openLog(refs: [])
        log.projects = [
            Self.project("api", refs: [Self.local("main", current: true), Self.remote("origin/topic")]),
            Self.project("web", refs: [Self.local("dev", current: true)]),
        ]
        let tree = GitLogBranchTree(store: log)

        let rows = tree.rows()
        #expect(Self.titles(rows) == ["HEAD of each project", "api", "web"])
        #expect(rows[1].isProject && rows[1].detail == "main" && rows[1].group == "Project/api")
        tree.toggle(group: "Project/api")
        let open = tree.rows()
        #expect(Self.titles(open) == ["HEAD of each project", "api", "  main", "  Remote", "web"])
        #expect(open[2].key == BranchKey(project: "api", ref: "refs/heads/main"))
        withExtendedLifetime(harness) {}
    }

    private static func key(_ name: String) -> BranchKey {
        BranchKey(project: nil, ref: "refs/heads/\(name)")
    }

    private static func row(_ rows: [BranchTreeRow], _ title: String) throws -> BranchTreeRow {
        try #require(rows.first { $0.title == title })
    }

    @Test("A click picks one branch, ⇧ the shown ones from the last clicked, ⌘ adds or removes one; HEAD alone")
    func clicks() async throws {
        let refs = ["a", "b", "c", "d"].map { Self.local($0) }
        let (log, harness) = await openLog(refs: refs)
        let tree = GitLogBranchTree(store: log)
        let rows = tree.rows()

        tree.click(try Self.row(rows, "b"))
        #expect(tree.selection.keys == [Self.key("b")])
        tree.click(try Self.row(rows, "d"), .range)
        #expect(tree.selection.keys == [Self.key("b"), Self.key("c"), Self.key("d")])
        tree.click(try Self.row(rows, "c"), .toggle)
        #expect(tree.selection.keys == [Self.key("b"), Self.key("d")])
        tree.click(rows[0], [.range, .toggle])
        #expect(tree.selection.isHeadPicked && tree.selection.keys.isEmpty)
        // ⇧ without a branch clicked before acts as ⌘.
        tree.click(try Self.row(rows, "a"), [.range, .toggle])
        #expect(tree.selection.keys == [Self.key("a")])
        tree.click(try Self.row(rows, "Local"))
        #expect(tree.selection.keys == [Self.key("a")])
        #expect(log.filters.branches.isEmpty)
        withExtendedLifetime(harness) {}
    }

    @Test("⇧ picks among the rows shown: a branch read after they showed stays out of the range")
    func rangeOverShownRows() async throws {
        let (log, harness) = await openLog(refs: ["a", "c"].map { Self.local($0) })
        let tree = GitLogBranchTree(store: log)
        let rows = tree.rows()

        tree.click(try Self.row(rows, "a"))
        log.refs = ["a", "b", "c"].map { Self.local($0) }
        tree.click(try Self.row(rows, "c"), .range)
        #expect(tree.selection.keys == [Self.key("a"), Self.key("c")])
        withExtendedLifetime(harness) {}
    }

    @Test("A double-click adds the branch to the filter and picks it alone; HEAD's adds HEAD")
    func doubleClick() async throws {
        let (log, harness) = await openLog(refs: ["a", "b"].map { Self.local($0) })
        let tree = GitLogBranchTree(store: log)
        let rows = tree.rows()

        tree.click(try Self.row(rows, "a"))
        tree.click(try Self.row(rows, "b"), .toggle)
        tree.doubleClick(try Self.row(rows, "b"))
        #expect(tree.selection.keys == [Self.key("b")])
        #expect(log.filters.branches == [LogBranch(ref: "b")])
        tree.doubleClick(rows[0])
        #expect(tree.selection.isHeadPicked)
        #expect(log.filters.branches == [LogBranch(ref: "b"), LogBranch(ref: LogBranch.head)])
        tree.doubleClick(try Self.row(rows, "Local"))
        #expect(tree.selection.isHeadPicked)
        withExtendedLifetime(harness) {}
    }

    @Test("A filter set elsewhere picks its branch once; branches gone after a reload leave the picks")
    func follow() async throws {
        let (log, harness) = await openLog(refs: ["a", "b", "c"].map { Self.local($0) })
        let tree = GitLogBranchTree(store: log)

        log.filters.branches = [LogBranch(ref: "b")]
        tree.follow()
        #expect(tree.selection.keys == [Self.key("b")])
        tree.click(try Self.row(tree.rows(), "c"))
        tree.follow()
        #expect(tree.selection.keys == [Self.key("c")])
        // A filter of several leaves the picks alone.
        log.filters.branches = [LogBranch(ref: "a"), LogBranch(ref: "b")]
        tree.follow()
        #expect(tree.selection.keys == [Self.key("c")])
        log.refs = ["a", "b"].map { Self.local($0) }
        tree.follow()
        #expect(tree.selection.keys.isEmpty && tree.selection.anchor == nil)
        withExtendedLifetime(harness) {}
    }

    @Test("The menu of a picked row acts on every pick; of another row, on that row alone, now picked")
    func menuTarget() async throws {
        let (log, harness) = await openLog(refs: ["a", "b", "c"].map { Self.local($0) })
        let project = try #require(log.project)
        let tree = GitLogBranchTree(store: log)
        let rows = tree.rows()

        tree.click(try Self.row(rows, "a"))
        tree.click(try Self.row(rows, "b"), .toggle)
        let both = try #require(tree.menuTarget(for: try Self.row(rows, "b")))
        #expect(both.keys == [Self.key("a"), Self.key("b")])
        #expect(both.branch.name == "b" && both.owner === project)
        let alone = try #require(tree.menuTarget(for: try Self.row(rows, "c")))
        #expect(alone.keys == [Self.key("c")])
        #expect(tree.selection.keys == [Self.key("c")])
        #expect(tree.menuTarget(for: rows[0]) == nil)
        withExtendedLifetime(harness) {}
    }
}
