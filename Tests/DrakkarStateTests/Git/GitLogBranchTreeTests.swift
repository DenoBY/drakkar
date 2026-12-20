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

    private func openLog(refs: [BranchRef]) async -> (GitLogStore, ProjectStore, Harness) {
        let harness = Harness(repository: FakeRepository())
        let project = await harness.open()
        let log = GitLogStore(project: project, services: .fake)
        await log.reload()
        log.refs = refs
        log.remotes = ["origin"]
        return (log, project, harness)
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
        let (log, project, harness) = await openLog(refs: refs)
        project.gitState.toggleFavourite(Self.local("release"))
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
        let (log, _, harness) = await openLog(refs: [])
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
}
