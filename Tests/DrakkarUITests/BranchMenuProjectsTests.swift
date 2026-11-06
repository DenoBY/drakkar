import DrakkarCore
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Branch menu of a folder of several repositories")
struct BranchMenuProjectsTests {
    /// The items of `entries`, dividers and headers left out.
    private static func items(_ entries: [MenuEntry]) -> [MenuItem] {
        entries.compactMap { entry in
            guard case .item(let item) = entry else { return nil }
            return item
        }
    }

    @Test("Actions on all projects come first, then each project with its branch; its submenu acts on it alone")
    func rows() async throws {
        let folder = try BenchProject(name: "ivroshe")
        defer { folder.remove() }
        for name in ["api", "web"] {
            try await folder.run(["init", "-q", "-b", "main", name])
            try await folder.run(["-C", name, "commit", "-q", "--allow-empty", "-m", "initial"])
        }
        let root = folder.store
        await root.refreshRepository()
        defer { root.members.forEach { $0.close() } }
        let repositories = root.rootRepositories
        #expect(repositories.map(\.project.name) == ["api", "web"])
        let hooks = WindowHooks()

        let entries = BranchMenu.rootEntries(for: root, projects: repositories.map { ($0, []) }, hooks: hooks)

        let rows = Self.items(entries)
        #expect(
            rows.map(\.title) == [
                "Update all projects", "Commit…", "Push…", "New branch in all projects…", "Projects", "api", "web",
            ]
        )
        #expect(rows.map(\.key) == ["⌥⌘T", "⌘K", "⇧⌘K", "⌥⌘N", nil, nil, nil])
        // One commit across the projects: nothing is changed, so no project is named.
        #expect(rows[1].isEnabled)
        #expect(rows[1].detail == nil)
        // Nothing is ahead of an upstream: Push… has no project to push.
        #expect(rows[2].isEnabled == false)
        #expect(rows[2].note == "up to date")
        #expect(rows[4].note == "2")
        #expect(rows[5].note == "main")
        #expect(rows[5].submenu != nil)

        let api = try #require(repositories.first?.store)
        let own = Self.items(BranchMenu.entries(for: api, refs: [], hooks: hooks, asProject: true))
        #expect(
            own.prefix(5).map(\.title) == [
                "Update api", "Commit…", "Push…", "New branch…", "Checkout tag or revision…",
            ]
        )
        #expect(own.allSatisfy { $0.key == nil })
        #expect(own[1].isEnabled == false)
        #expect(own[1].note == "nothing to commit")
        // A branch without an upstream may still go out.
        #expect(own[2].isEnabled)
    }
}
