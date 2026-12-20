import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Git log filter popovers", .hangGuard)
struct GitLogFilterMenuTests {
    private func openLog(tracked: [String] = []) async -> (GitLogStore, Harness) {
        let harness = Harness(repository: FakeRepository())
        let project = await harness.open()
        let services = GitScreenServices(details: FakeDetails(tracked: tracked), files: NoFiles())
        let log = GitLogStore(project: project, services: services)
        await log.reload()
        return (log, harness)
    }

    private static func ref(_ name: String, _ kind: Ref.Kind, current: Bool = false) -> BranchRef {
        let prefix = kind == .local ? "refs/heads/" : kind == .remote ? "refs/remotes/" : "refs/tags/"
        return BranchRef(name: name, fullName: prefix + name, kind: kind, target: "abc", isCurrent: current)
    }

    private static func choice(_ choices: [LogPathChoice], _ path: String) throws -> LogPathChoice {
        try #require(choices.first { $0.path == path })
    }

    @Test("A popover shown is the open one; closing it closes the range fields too")
    func openAndClose() async {
        let (log, harness) = await openLog()
        let menu = GitLogFilterMenu(store: log)
        menu.show(.date)
        #expect(menu.open == .date)
        #expect(!menu.rangeChoice().isShown)
        menu.toggleRange()
        #expect(menu.rangeChoice().isShown)
        menu.closed()
        #expect(menu.open == nil)
        #expect(!menu.isRangeOpen)
        withExtendedLifetime(harness) {}
    }

    @Test("The × of a chip clears its filter alone")
    func clearChip() async {
        let (log, harness) = await openLog()
        let menu = GitLogFilterMenu(store: log)
        log.filters.projects = ["api"]
        log.filters.branches = [LogBranch(ref: "main")]
        log.filters.author = "Ann"
        log.filters.date = .last7Days
        log.filters.paths = ["src/"]
        log.filters.text = "fix"

        menu.clear(.branch)
        #expect(log.filters.branches.isEmpty && log.filters.author == "Ann")
        menu.clear(.project)
        menu.clear(.user)
        menu.clear(.date)
        menu.clear(.paths)
        #expect(log.filters.projects.isEmpty && log.filters.author == nil && log.filters.date == nil)
        #expect(log.filters.paths.isEmpty && log.filters.text == "fix")
        withExtendedLifetime(harness) {}
    }

    @Test("Paths reads the tracked files when shown, and lists nothing until they come")
    func pathsRead() async {
        let (log, harness) = await openLog(tracked: ["README.md", "src/a.swift", "src/b.swift"])
        let menu = GitLogFilterMenu(store: log)
        #expect(menu.pathChoices("") == nil)
        menu.show(.paths)
        #expect(await eventually { menu.pathChoices("") != nil })
        #expect(menu.pathChoices("")?.map(\.title) == ["src/", "README.md"])
        withExtendedLifetime(harness) {}
    }

    @Test("A folder opens to its files, a search opens every folder that matches; a file of a checked folder keeps")
    func pathsCheck() async throws {
        let (log, harness) = await openLog(tracked: ["README.md", "src/a.swift", "src/b.swift", "web/c.ts"])
        let menu = GitLogFilterMenu(store: log)
        await log.loadTrackedFiles()

        menu.toggleFolder("src/")
        let open = try #require(menu.pathChoices(""))
        #expect(open.map(\.title) == ["src/", "a.swift", "b.swift", "web/", "README.md"])
        #expect(open[0].isOpen == true && open[3].isOpen == false && open[1].isOpen == nil)
        #expect(try #require(menu.pathChoices("c.ts")).map(\.path) == ["web/", "web/c.ts"])

        menu.togglePath(try Self.choice(open, "src/"))
        #expect(log.filters.paths == ["src/"])
        let checked = try #require(menu.pathChoices(""))
        #expect(try Self.choice(checked, "src/a.swift").check == .all)
        menu.togglePath(try Self.choice(checked, "src/a.swift"))
        #expect(log.filters.paths == ["src/b.swift"])
        #expect(try Self.choice(try #require(menu.pathChoices("")), "src/").check == .some)
        menu.togglePath(try Self.choice(checked, "README.md"))
        #expect(log.filters.paths == ["src/b.swift", "README.md"])
        #expect(GitLogFilterMenu.pathsValue(log.filters.paths) == "src/b.swift +1")
        withExtendedLifetime(harness) {}
    }

    @Test("Paths lists at most 400 rows; typing finds the others")
    func pathsLimit() async {
        let files = (0..<500).map { "f\($0).txt" }
        let (log, harness) = await openLog(tracked: files)
        let menu = GitLogFilterMenu(store: log)
        await log.loadTrackedFiles()
        #expect(menu.pathChoices("")?.count == GitLogFilterMenu.pathRowsLimit)
        #expect(menu.pathChoices("f499")?.map(\.path) == ["f499.txt"])
        withExtendedLifetime(harness) {}
    }

    @Test("Branch lists LOCAL, REMOTE and TAGS that match, the filter's on; a press makes it the filter")
    func branches() async throws {
        let (log, harness) = await openLog()
        log.refs = [
            Self.ref("main", .local, current: true), Self.ref("topic", .local), Self.ref("origin/main", .remote),
            Self.ref("v1.0", .tag),
        ]
        let menu = GitLogFilterMenu(store: log)

        #expect(menu.branchChoices("").map(\.title) == ["LOCAL", "REMOTE", "TAGS"])
        let found = menu.branchChoices("main")
        #expect(found.map(\.title) == ["LOCAL", "REMOTE"])
        #expect(menu.isAllBranches)
        let topic = try #require(menu.branchChoices("topic").first?.choices.first)
        menu.choose(topic)
        #expect(log.filters.branches == [LogBranch(ref: "topic")])
        #expect(menu.branchChoices("topic").first?.choices.first?.isOn == true)
        #expect(!menu.isAllBranches)
        #expect(GitLogFilterMenu.branchesValue(log.filters.branches) == "topic")
        menu.chooseAllBranches()
        #expect(log.filters.branches.isEmpty)
        withExtendedLifetime(harness) {}
    }

    @Test("A folder of several lists each project's branches under its name, filtered per project")
    func projectBranches() async throws {
        let (log, harness) = await openLog()
        log.projects = ["api", "web"].map {
            LogProject(
                name: $0,
                folder: URL(filePath: "/tmp/\($0)"),
                prefix: "\($0)/",
                refs: [Self.ref("main", .local)],
                remotes: []
            )
        }
        log.projectCounts = ["api": 3, "web": 2]
        let menu = GitLogFilterMenu(store: log)

        let groups = menu.branchChoices("")
        #expect(groups.map(\.title) == ["API", "WEB"])
        menu.choose(try #require(groups.last?.choices.first))
        #expect(log.filters.branches == [LogBranch(ref: "main", project: "web")])
        #expect(GitLogFilterMenu.branchesValue(log.filters.branches) == "main · web")

        #expect(menu.allProjectCommits == 5)
        menu.toggleProject("api")
        #expect(menu.projectChoices().map(\.isOn) == [true, false])
        #expect(!menu.isAllProjects)
        menu.toggleProject("web")
        #expect(GitLogFilterMenu.projectsValue(log.filters.projects) == "2")
        menu.toggleProject("api")
        #expect(log.filters.projects == ["web"])
        menu.chooseAllProjects()
        #expect(menu.isAllProjects)
        withExtendedLifetime(harness) {}
    }

    @Test("User offers me first when it matches, then the authors that do; a press shows theirs")
    func authors() async {
        let (log, harness) = await openLog()
        log.userName = "Anna"
        log.authors = [AuthorCount(name: "Anna", commits: 4), AuthorCount(name: "Boris", commits: 1)]
        let menu = GitLogFilterMenu(store: log)

        #expect(menu.meChoice("me")?.name == "Anna")
        #expect(menu.meChoice("bor") == nil)
        #expect(menu.authorChoices("bor").map(\.name) == ["Boris"])
        menu.chooseAuthor("Boris")
        #expect(menu.authorChoices("").map(\.isOn) == [false, true])
        withExtendedLifetime(harness) {}
    }

    @Test("The range fields start at yesterday; a range is applied earliest day first and shows its days")
    func dates() async throws {
        let (log, harness) = await openLog()
        let menu = GitLogFilterMenu(store: log)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let calendar = Calendar(identifier: .gregorian)
        let fresh = menu.rangeChoice(now: now, calendar: calendar)
        #expect(fresh.to == now && fresh.from == calendar.date(byAdding: .day, value: -1, to: now))
        #expect(!fresh.isOn)

        let earlier = now.addingTimeInterval(-3 * 86_400)
        menu.chooseRange(now, earlier)
        #expect(log.filters.date == .range(from: earlier, to: now))
        let range = menu.rangeChoice(now: now, calendar: calendar)
        #expect(range.isOn && range.isShown && range.from == earlier)
        menu.chooseDate(.last7Days)
        #expect(menu.date == .last7Days)
        withExtendedLifetime(harness) {}
    }
}
