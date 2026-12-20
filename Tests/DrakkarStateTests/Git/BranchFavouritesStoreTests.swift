import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
struct BranchFavouritesStoreTests {
    private static func local(_ name: String) -> BranchRef {
        BranchRef(name: name, fullName: "refs/heads/\(name)", kind: .local, target: "abc")
    }

    @Test("main is a favourite from the start; stars are saved per project and come back")
    func savedStars() async {
        let harness = Harness(repository: FakeRepository(branches: ["main", "feature/x", "release"]))
        let project = await harness.open()
        let refs = await project.gitState.branchRefs()
        #expect(refs.filter(project.gitState.isFavourite).map(\.name) == ["main"])
        project.gitState.toggleFavourite(Self.local("feature/x"))
        project.gitState.toggleFavourite(Self.local("main"))
        #expect(refs.filter(project.gitState.isFavourite).map(\.name) == ["feature/x"])
        let saved = harness.store.preferences.preferences(for: project.project.root)
        #expect(saved.favouriteBranches == ["refs/heads/feature/x"])
        #expect(saved.unstarredBranches == ["refs/heads/main"])

        let again = ProjectStore(project: project.project, services: project.services, app: harness.store)
        #expect(refs.filter(again.gitState.isFavourite).map(\.name) == ["feature/x"])
    }

    @Test("Favourites come first, the default branch ahead of the others")
    func order() async {
        let harness = Harness(repository: FakeRepository(branches: ["feature/x", "main", "release"]))
        let project = await harness.open()
        project.gitState.toggleFavourite(Self.local("feature/x"))
        let parts = project.gitState.favouritesFirst(await project.gitState.branchRefs())
        #expect(parts.favourites.map(\.name) == ["main", "feature/x"])
        #expect(parts.others.map(\.name) == ["release"])
    }

    @Test("A deleted branch loses its star when the branches are read again")
    func deletedBranch() async {
        let harness = Harness(repository: FakeRepository(branches: ["main", "old"]))
        let project = await harness.open()
        project.gitState.toggleFavourite(Self.local("old"))
        harness.git.repository.withLock { $0.branches = ["main"] }
        _ = await project.gitState.branchRefs()
        #expect(project.gitState.branchFavourites.starred.isEmpty)
        #expect(harness.store.preferences.preferences(for: project.project.root).favouriteBranches.isEmpty)
        harness.git.repository.withLock { $0.branches = ["main", "old"] }
        #expect(!project.gitState.isFavourite(Self.local("old")))
    }

    private static let keys: CommandKeys = { ["push": "⇧⌘K", "update": "⌥⌘T"][$0.rawValue] }

    @Test("Tooltip line of the branch: both counts, one, none, no upstream, a gone one, status not read yet")
    func upstreamHint() {
        let main = UpstreamState.tracking("origin/main")
        #expect(
            UpstreamText.branchHint(main, ahead: 2, behind: 3, branch: "main", keys: Self.keys)
                == "2 commits to push to origin/main, 3 to pull from it"
        )
        #expect(
            UpstreamText.branchHint(main, ahead: 1, behind: 0, branch: "main", keys: Self.keys)
                == "1 commit to push to origin/main"
        )
        #expect(
            UpstreamText.branchHint(main, ahead: 0, behind: 3, branch: "main", keys: Self.keys)
                == "3 commits to pull from origin/main: Update project (⌥⌘T)"
        )
        #expect(
            UpstreamText.branchHint(main, ahead: 0, behind: 0, branch: "main", keys: Self.keys)
                == "Up to date with origin/main"
        )
        #expect(
            UpstreamText.branchHint(.unset, ahead: 0, behind: 0, branch: "x", keys: Self.keys)
                == "Not on origin yet: Push… (⇧⌘K) puts it there"
        )
        #expect(
            UpstreamText.branchHint(.unset, ahead: 0, behind: 0, branch: "x", keys: { _ in nil })
                == "Not on origin yet: Push… puts it there"
        )
        #expect(UpstreamText.branchHint(.unset, ahead: 0, behind: 0, branch: nil, keys: Self.keys) == nil)
        #expect(UpstreamText.branchHint(nil, ahead: 0, behind: 0, branch: "main", keys: Self.keys) == nil)
        #expect(
            UpstreamText.branchHint(
                .gone("origin/ghostty-pin"),
                ahead: 0,
                behind: 0,
                branch: "ghostty-pin",
                keys: Self.keys
            )
                == "origin/ghostty-pin is gone from origin"
        )
    }
}
