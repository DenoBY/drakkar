import DrakkarCore
import Foundation
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Layout of the branch menu")
struct BranchMenuLayoutTests {
    private static func ref(_ name: String, _ kind: Ref.Kind, age: TimeInterval = 0) -> BranchRef {
        let prefix = kind == .local ? "refs/heads/" : "refs/remotes/"
        return BranchRef(
            name: name,
            fullName: prefix + name,
            kind: kind,
            target: "abc",
            date: Date(timeIntervalSince1970: 1_000_000 - age)
        )
    }

    /// One line per row: the indent in spaces, the title, `/` after a folder or group.
    private static func lines(_ slots: [BranchMenu.Slot]) -> [String] {
        slots.map { slot in
            switch slot {
            case .group(let title, let depth, _, _): String(repeating: " ", count: depth) + title + "/"
            case .branch(_, let depth, let title, _): String(repeating: " ", count: depth) + title
            }
        }
    }

    @Test("Favourites lead Local and Remote under their full name; Recent and the folders stay as they were")
    func favouritesLead() {
        let refs = [
            Self.ref("main", .local),
            Self.ref("feature/x", .local, age: 1),
            Self.ref("feature/bots", .local, age: 2),
            Self.ref("release", .local, age: 3),
            Self.ref("origin/HEAD", .remote),
            Self.ref("origin/main", .remote),
            Self.ref("origin/feature/x", .remote),
        ]
        let favourites = BranchFavourites(starred: ["refs/heads/feature/x"])
        let defaults = BranchFavourites.defaults(defaultBranch: "main", remote: "origin")
        let slots = BranchMenu.slots(refs, holders: [:]) { favourites.split($0, defaults: defaults) }
        #expect(
            Self.lines(slots) == [
                "Recent/", " feature/", "   x", "   bots", " main",
                "Local/", " main", " feature/x", " feature/", "   bots", " release",
                "Remote/", " origin/main", " origin/", "   feature/", "     x",
            ]
        )
    }

    @Test("Local and Remote start folded; Recent leaves out a branch another copy holds")
    func foldsAndHolders() {
        let refs = [Self.ref("main", .local), Self.ref("ws", .local, age: 1), Self.ref("origin/main", .remote)]
        let slots = BranchMenu.slots(refs, holders: ["ws": "ws-1"]) { (favourites: [], others: $0) }
        #expect(Self.lines(slots) == ["Recent/", " main", "Local/", " main", " ws", "Remote/", " origin/", "   main"])
        let folded = slots.compactMap { slot -> String? in
            guard case .group(let title, _, false, true) = slot else { return nil }
            return title
        }
        #expect(folded == ["Local", "Remote"])
    }

    @Test("Update project counts ↓N in purple and Push… ↑N in green, only when not zero")
    func actionCounts() {
        let both = BranchMenu.counts(ahead: 2, behind: 3)
        #expect(both.behind?.text == "↓3")
        #expect(both.behind?.color == Theme.Color.statusRemote)
        #expect(both.ahead?.text == "↑2")
        #expect(both.ahead?.color == Theme.Color.statusDone)
        let none = BranchMenu.counts(ahead: 0, behind: 0)
        #expect(none.behind == nil)
        #expect(none.ahead == nil)
    }
}
