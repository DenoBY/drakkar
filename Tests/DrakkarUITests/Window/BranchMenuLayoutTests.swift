import AppKit
import DrakkarModel
import DrakkarServices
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
            case .searchOnly(let ref, let depth): String(repeating: " ", count: depth) + "?" + ref.name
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
        let slots = BranchMenu.slots(refs, holders: [:], agents: AgentDefinitions.known.registry) {
            favourites.split($0, defaults: defaults)
        }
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
        let slots = BranchMenu.slots(refs, holders: ["ws": "ws-1"], agents: AgentDefinitions.known.registry) {
            (favourites: [], others: $0)
        }
        #expect(Self.lines(slots) == ["Recent/", " main", "Local/", " main", " ws", "Remote/", " origin/", "   main"])
        let folded = slots.compactMap { slot -> String? in
            guard case .group(let title, _, false, true) = slot else { return nil }
            return title
        }
        #expect(folded == ["Local", "Remote"])
    }

    @Test("The folders of Local and Remote start folded; those of Recent start open")
    func foldersStartFolded() {
        let refs = [
            Self.ref("feature/bots", .local),
            Self.ref("feat/login", .local, age: 1),
            Self.ref("origin/feature/bots", .remote),
        ]
        let slots = BranchMenu.slots(refs, holders: [:], agents: AgentDefinitions.known.registry) {
            (favourites: [], others: $0)
        }
        let folders = slots.compactMap { slot -> String? in
            guard case .group(let title, let depth, true, let isCollapsed) = slot else { return nil }
            return String(repeating: " ", count: depth) + title + (isCollapsed ? " folded" : " open")
        }
        #expect(
            folders == [
                " feature open", " feat open",
                " feature folded", " feat folded",
                " origin folded", "   feature folded",
            ]
        )
    }

    @Test("Agents' copy branches stay out of Recent and the folders; only a search finds them, last in their group")
    func hidesCopyBranches() {
        let refs = [
            Self.ref("main", .local),
            Self.ref("drakkar/agent-a1b2c3", .local, age: 1),
            Self.ref("drakkar/wf_run-1", .local, age: 2),
            Self.ref("drakkar/notes", .local, age: 3),
            Self.ref("origin/main", .remote),
            Self.ref("origin/drakkar/agent-a1b2c3", .remote),
        ]
        let slots = BranchMenu.slots(refs, holders: [:], agents: AgentDefinitions.known.registry) {
            (favourites: [], others: $0)
        }
        #expect(
            Self.lines(slots) == [
                "Recent/", " drakkar/", "   notes", " main",
                "Local/", " drakkar/", "   notes", " main", " ?drakkar/agent-a1b2c3", " ?drakkar/wf_run-1",
                "Remote/", " origin/", "   main", " ?origin/drakkar/agent-a1b2c3",
            ]
        )
        // A star the user put on one keeps it in its place among the favourites.
        let starred = refs[1]
        let withStar = BranchMenu.slots(refs, holders: [:], agents: AgentDefinitions.known.registry) { refs in
            (favourites: refs.filter { $0 == starred }, others: refs.filter { $0 != starred })
        }
        #expect(Self.lines(withStar).contains(" drakkar/agent-a1b2c3"))
        #expect(!Self.lines(withStar).contains(" ?drakkar/agent-a1b2c3"))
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

    @Test("A branch in a folder has its icon under the folder's name")
    func folderBranchUnderName() throws {
        var folder = MenuItem("feature", icon: .folder)
        folder.nesting.isCollapsible = true
        folder.nesting.showsDisclosure = true
        folder.nesting.indent = BranchMenu.indent(depth: 1)
        var branch = MenuItem("escape-fields", icon: .branch)
        branch.nesting.indent = BranchMenu.indent(depth: 3)
        let rows = [MenuRowView(item: folder, entryIndex: 0), MenuRowView(item: branch, entryIndex: 1)]
        for row in rows {
            row.frame = NSRect(x: 0, y: 0, width: 300, height: 28)
            row.layoutSubtreeIfNeeded()
        }
        let name = try #require(rows[0].subviews.compactMap { $0 as? TextLabel }.first { $0.stringValue == "feature" })
        let icon = try #require(rows[1].subviews.compactMap { $0 as? IconView }.first)
        #expect(icon.frame.minX == name.frame.minX)
    }
}
