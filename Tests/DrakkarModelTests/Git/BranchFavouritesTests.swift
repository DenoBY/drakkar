import DrakkarModel
import Foundation
import Testing

struct BranchFavouritesTests {
    private static func ref(_ name: String, remote: Bool = false) -> BranchRef {
        BranchRef(
            name: name,
            fullName: remote ? "refs/remotes/\(name)" : "refs/heads/\(name)",
            kind: remote ? .remote : .local,
            target: "aaa"
        )
    }

    @Test("The default branch and its origin copy are favourites from the start, each on its own")
    func defaults() {
        let defaults = BranchFavourites.defaults(defaultBranch: "trunk", remote: "origin")
        #expect(defaults == ["refs/heads/trunk", "refs/remotes/origin/trunk"])
        var favourites = BranchFavourites()
        #expect(favourites.contains("refs/heads/trunk", defaults: defaults))
        #expect(favourites.contains("refs/remotes/origin/trunk", defaults: defaults))
        #expect(!favourites.contains("refs/heads/main", defaults: defaults))
        favourites.toggle("refs/heads/trunk", defaults: defaults)
        #expect(!favourites.contains("refs/heads/trunk", defaults: defaults))
        #expect(favourites.contains("refs/remotes/origin/trunk", defaults: defaults))
        #expect(favourites.unstarred == ["refs/heads/trunk"])
        favourites.toggle("refs/heads/trunk", defaults: defaults)
        #expect(favourites == BranchFavourites())
    }

    @Test("Without a remote HEAD, main and master stand in for the default branch")
    func fallbackDefaults() {
        let defaults = BranchFavourites.defaults(defaultBranch: nil, remote: "origin")
        #expect(defaults.contains("refs/heads/main"))
        #expect(defaults.contains("refs/heads/master"))
        #expect(defaults.contains("refs/remotes/origin/master"))
    }

    @Test("A starred branch is kept by full name; the star comes off again")
    func toggle() {
        var favourites = BranchFavourites()
        favourites.toggle("refs/heads/feature/x", defaults: [])
        #expect(favourites.starred == ["refs/heads/feature/x"])
        #expect(!favourites.contains("refs/remotes/feature/x", defaults: []))
        favourites.toggle("refs/heads/feature/x", defaults: [])
        #expect(favourites.starred.isEmpty)
    }

    @Test("Favourites come first, default ones ahead, the rest keep their order")
    func split() {
        let refs = [Self.ref("feature/x"), Self.ref("ghostty-pin"), Self.ref("main"), Self.ref("release")]
        let favourites = BranchFavourites(starred: ["refs/heads/feature/x"])
        let defaults = BranchFavourites.defaults(defaultBranch: "main", remote: "origin")
        let parts = favourites.split(refs, defaults: defaults)
        #expect(parts.favourites.map(\.name) == ["main", "feature/x"])
        #expect(parts.others.map(\.name) == ["ghostty-pin", "release"])
    }

    @Test("A deleted branch loses its star; an empty list drops nothing")
    func prune() {
        var favourites = BranchFavourites(starred: ["refs/heads/gone", "refs/remotes/origin/kept"])
        let prunedByEmpty = favourites.prune(keeping: [])
        #expect(!prunedByEmpty)
        #expect(favourites.starred.count == 2)
        let pruned = favourites.prune(keeping: [Self.ref("origin/kept", remote: true), Self.ref("main")])
        #expect(pruned)
        #expect(favourites.starred == ["refs/remotes/origin/kept"])
    }

    @Test("Upstream state: unset, tracking, gone")
    func upstreamState() {
        #expect(StatusSnapshot(branch: "x", head: "a").upstreamState == .unset)
        #expect(StatusSnapshot(branch: "x", head: "a", upstream: "origin/x").upstreamState == .tracking("origin/x"))
        let gone = StatusSnapshot(branch: "x", head: "a", upstream: "origin/x", isUpstreamGone: true)
        #expect(gone.upstreamState == .gone("origin/x"))
    }
}
