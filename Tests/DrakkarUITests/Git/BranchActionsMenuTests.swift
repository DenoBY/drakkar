import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("One menu of a branch in the branch menu and the Git log")
struct BranchActionsMenuTests {
    /// A repository on `main` with `feature/a` and `feature/b` at its commit, and `feature/held` checked out in
    /// the worktree `held` beside it.
    private struct Fixture {
        let bench: BenchProject
        let feature: GitFeature
        let hooks = WindowHooks()
        var project: ProjectStore { bench.store }

        init() async throws {
            bench = try BenchProject(name: "menu")
            try await bench.run(["init", "-q", "-b", "main"])
            try await bench.run(["commit", "-q", "--allow-empty", "-m", "initial"])
            try await bench.run(["branch", "feature/a"])
            try await bench.run(["branch", "feature/b"])
            let held = bench.base.appending(path: "held", directoryHint: .isDirectory)
            try await bench.run(["worktree", "add", "-q", "-b", "feature/held", held.path])
            feature = GitFeature(
                services: GitScreenServices(details: bench.git, files: DiskFiles(runner: SystemProcessRunner())),
                hooks: hooks
            )
            await bench.store.refreshRepository()
            await bench.store.refreshGit()
            await feature.log(of: bench.store).reload()
        }

        func ref(_ name: String, kind: Ref.Kind = .local, isCurrent: Bool = false) -> BranchRef {
            let prefix = kind == .remote ? "refs/remotes/" : "refs/heads/"
            return BranchRef(name: name, fullName: prefix + name, kind: kind, target: "", isCurrent: isCurrent)
        }

        func key(_ ref: BranchRef) -> BranchKey { BranchKey(project: nil, ref: ref.fullName) }
    }

    /// The Review that Diff with asks for a branch.
    private final class ReviewSpy: ReviewPerformer {
        private(set) var against: [(ProjectStore, String)] = []

        func perform(_ action: ReviewAction) {
            guard case .reviewAgainst(let project, let branch) = action else { return }
            against.append((project, branch))
        }

        func changesPanel(for project: ProjectStore) -> NSView { NSView() }

        func showLine(_ line: Int?, of path: String, in copy: URL, of project: ProjectStore) -> Bool { false }
    }

    /// The items of `entries`, dividers and headers left out.
    private static func items(_ entries: [MenuEntry]) -> [MenuItem] {
        entries.compactMap { entry in
            guard case .item(let item) = entry else { return nil }
            return item
        }
    }

    private static func item(_ title: String, in entries: [MenuEntry]) throws -> MenuItem {
        try #require(items(entries).first { $0.title == title })
    }

    @Test("A local branch has Rename… above Delete; the Git log's menu is the same but for Show in Git log and Merge")
    func sameMenu() async throws {
        let fixture = try await Fixture()
        defer { fixture.bench.remove() }
        let ref = fixture.ref("feature/a")

        let branchMenu = fixture.feature.branchEntries(fixture.project, ref: ref, in: .branchMenu)
        let log = fixture.feature.log(of: fixture.project)
        let gitLog = fixture.feature.branchEntries(fixture.project, ref: ref, in: .gitLog(log, fixture.key(ref)))

        #expect(
            Self.items(branchMenu).map(\.title) == [
                "Checkout", "New branch from feature/a…", "Show in Git log", "Diff with 'feature/a'",
                "Rebase 'main' onto 'feature/a'", "Merge 'feature/a' into 'main'", "Add to favourites", "Rename…",
                "Delete",
            ]
        )
        let onlyInBranchMenu: Set = [
            "Show in Git log", "Rebase 'main' onto 'feature/a'", "Merge 'feature/a' into 'main'",
        ]
        #expect(
            Self.items(gitLog).map(\.title)
                == Self.items(branchMenu).map(\.title).filter { !onlyInBranchMenu.contains($0) }
        )
        #expect(
            Self.items(gitLog).map(\.isEnabled)
                == Self.items(branchMenu).filter { !onlyInBranchMenu.contains($0.title) }.map(\.isEnabled)
        )
        for entries in [branchMenu, gitLog] {
            let rename = try Self.item("Rename…", in: entries)
            #expect(rename.isEnabled)
            #expect(rename.icon == .pencil)
            #expect(rename.note == nil)
        }
        #expect(try Self.item("Add to favourites", in: branchMenu).keepsParentMenuOpen)
        #expect(try Self.item("Add to favourites", in: gitLog).keepsParentMenuOpen == false)
    }

    @Test("The main branch keeps its name; a remote branch has no Rename…")
    func mainAndRemote() async throws {
        let fixture = try await Fixture()
        defer { fixture.bench.remove() }

        let main = fixture.feature.branchEntries(
            fixture.project,
            ref: fixture.ref("main", isCurrent: true),
            in: .branchMenu
        )
        let rename = try Self.item("Rename…", in: main)
        #expect(rename.isEnabled == false)
        #expect(rename.note == "main branch")
        #expect(rename.hint == "main is the main branch: Merge and new workspaces start from it.")
        #expect(try Self.item("Checkout", in: main).isEnabled == false)
        #expect(try Self.item("Delete", in: main).note == "current branch")

        let remote = fixture.feature.branchEntries(
            fixture.project,
            ref: fixture.ref("origin/main", kind: .remote),
            in: .branchMenu
        )
        #expect(Self.items(remote).contains { $0.title == "Rename…" } == false)
        guard case .header(let title, _, _, _, _) = remote.first else {
            Issue.record("no header")
            return
        }
        #expect(title == "REMOTE BRANCH")
    }

    @Test("Diff with a branch opens Review against it from both menus; none on the current branch's menu")
    func diffWith() async throws {
        let fixture = try await Fixture()
        defer { fixture.bench.remove() }
        let review = ReviewSpy()
        var parts = WindowParts.none
        parts.review = review
        fixture.hooks.install(parts)
        let ref = fixture.ref("feature/a")
        let log = fixture.feature.log(of: fixture.project)

        for place in [BranchMenuPlace.branchMenu, .gitLog(log, fixture.key(ref))] {
            let entries = fixture.feature.branchEntries(fixture.project, ref: ref, in: place)
            let diff = try Self.item("Diff with 'feature/a'", in: entries)
            #expect(diff.icon == .review)
            #expect(diff.hint == nil)
            diff.action?()
        }
        #expect(review.against.map(\.1) == ["feature/a", "feature/a"])
        #expect(review.against.allSatisfy { $0.0 === fixture.project })

        let main = fixture.feature.branchEntries(
            fixture.project,
            ref: fixture.ref("main", isCurrent: true),
            in: .branchMenu
        )
        #expect(Self.items(main).contains { $0.title.hasPrefix("Diff with") } == false)
        let remote = fixture.feature.branchEntries(
            fixture.project,
            ref: fixture.ref("origin/staging", kind: .remote),
            in: .branchMenu
        )
        #expect(Self.items(remote).contains { $0.title == "Diff with 'origin/staging'" })
        let long = String(repeating: "very-long-branch-name/", count: 4) + "end"
        let cut = try #require(
            Self.items(fixture.feature.branchEntries(fixture.project, ref: fixture.ref(long), in: .branchMenu))
                .first { $0.icon == .review }
        )
        #expect(cut.title.contains("…"))
        #expect(cut.hint == "Diff with '\(long)'")
    }

    @Test("A branch a worktree holds: Checkout and Delete off with where it is, Rename… on")
    func held() async throws {
        let fixture = try await Fixture()
        defer { fixture.bench.remove() }
        #expect(fixture.project.branchHolders["feature/held"] == "held")

        let entries = fixture.feature.branchEntries(fixture.project, ref: fixture.ref("feature/held"), in: .branchMenu)

        let checkout = try Self.item("Checkout", in: entries)
        #expect(checkout.isEnabled == false)
        #expect(checkout.note == "in held")
        #expect(checkout.hint == GitText.heldByAnotherWorktree)
        let delete = try Self.item("Delete", in: entries)
        #expect(delete.isEnabled == false)
        #expect(delete.note == "checked out in a worktree")
        #expect(try Self.item("Rename…", in: entries).isEnabled)
    }

    @Test("Several branches picked in the Git log: Delete N branches alone")
    func several() async throws {
        let fixture = try await Fixture()
        defer { fixture.bench.remove() }
        let log = fixture.feature.log(of: fixture.project)
        let first = fixture.ref("feature/a")
        let keys: Set<BranchKey> = [fixture.key(first), fixture.key(fixture.ref("feature/b"))]

        let entries = fixture.feature.logBranchEntries(log, keys: keys, branch: first, owner: fixture.project)

        #expect(Self.items(entries).map(\.title) == ["Delete 2 branches"])
        #expect(entries.count == 1)
    }

    @Test("Rebase and Merge stand in their own group with their icons; none on the current branch's menu")
    func integrationGroup() async throws {
        let fixture = try await Fixture()
        defer { fixture.bench.remove() }

        let entries = fixture.feature.branchEntries(fixture.project, ref: fixture.ref("feature/a"), in: .branchMenu)
        let rebase = try Self.item("Rebase 'main' onto 'feature/a'", in: entries)
        let merge = try Self.item("Merge 'feature/a' into 'main'", in: entries)
        #expect(rebase.icon == .rebase)
        #expect(merge.icon == .merge)
        #expect(rebase.isEnabled && merge.isEnabled)
        #expect(rebase.hint == nil)
        let rebaseIndex = try #require(
            entries.firstIndex { if case .item(let item) = $0 { item.icon == .rebase } else { false } }
        )
        guard case .divider = entries[rebaseIndex - 1] else {
            Issue.record("no divider above Rebase")
            return
        }

        let main = fixture.feature.branchEntries(
            fixture.project,
            ref: fixture.ref("main", isCurrent: true),
            in: .branchMenu
        )
        #expect(Self.items(main).contains { $0.icon == .rebase || $0.icon == .merge } == false)
        let remote = fixture.feature.branchEntries(
            fixture.project,
            ref: fixture.ref("origin/main", kind: .remote),
            in: .branchMenu
        )
        #expect(Self.items(remote).contains { $0.title == "Merge 'origin/main' into 'main'" })
    }

    @Test("Update all projects and a Checkout keep Checkout, Rebase and Merge off while they run")
    func offWhileGitRuns() async throws {
        let fixture = try await Fixture()
        defer { fixture.bench.remove() }
        let git = fixture.feature.state(of: fixture.project)
        let titles = ["Checkout", "Rebase 'main' onto 'feature/a'", "Merge 'feature/a' into 'main'"]
        for running in [\GitActions.isUpdatingAll, \GitActions.isCheckingOut] {
            git.actions[keyPath: running] = true
            #expect(git.isBusy)
            let entries = fixture.feature.branchEntries(fixture.project, ref: fixture.ref("feature/a"), in: .branchMenu)
            for title in titles {
                #expect(try Self.item(title, in: entries).isEnabled == false, "\(title)")
            }
            git.actions[keyPath: running] = false
        }
        #expect(!git.isBusy)
    }

    @Test("A merge stopped in the main checkout turns Rebase and Merge off with the stop as their note")
    func integrationOffOnStop() async throws {
        let fixture = try await Fixture()
        defer { fixture.bench.remove() }
        fixture.project.gitState.inProgress = GitOperation(
            kind: .merge,
            branch: "main",
            incoming: "feature/b",
            incomingCommit: "abc",
            unmergedPaths: ["a.txt"],
            conflictedPaths: ["a.txt"]
        )

        let entries = fixture.feature.branchEntries(fixture.project, ref: fixture.ref("feature/a"), in: .branchMenu)
        for title in ["Rebase 'main' onto 'feature/a'", "Merge 'feature/a' into 'main'"] {
            let item = try Self.item(title, in: entries)
            #expect(item.isEnabled == false)
            #expect(item.note == "merging")
            #expect(item.hint == "A merge is stopped in your main checkout. Continue or abort it first")
        }
    }

    @Test("A long branch name is cut in its middle so the direction stays whole; the menu grows up to 360")
    func longName() async throws {
        let fixture = try await Fixture()
        defer { fixture.bench.remove() }
        let name = "feature/fix-reattach-after-sleep-and-wake-on-a-very-slow-network-and-more"
        let entries = fixture.feature.branchEntries(fixture.project, ref: fixture.ref(name), in: .branchMenu)

        let merge = try #require(Self.items(entries).first { $0.icon == .merge })
        #expect(merge.title.hasPrefix("Merge 'feature/"))
        #expect(merge.title.hasSuffix("' into 'main'"))
        #expect(merge.title.contains("…"))
        #expect(merge.hint == "Merge '\(name)' into 'main'")
        let room = PopupMenu.titleRoom(inWidth: GitFeature.branchMenuWidths.upperBound)
        #expect(TextLabel(merge.title, style: DesignTokens.Text.body).fittingWidth <= room)

        let width = PopupMenu.width(fitting: Self.items(entries), in: GitFeature.branchMenuWidths)
        #expect(width == GitFeature.branchMenuWidths.upperBound)
        let short = fixture.feature.branchEntries(fixture.project, ref: fixture.ref("feature/a"), in: .branchMenu)
        #expect(PopupMenu.width(fitting: Self.items(short), in: GitFeature.branchMenuWidths) == 240)
        let pin = fixture.ref("feature/ghostty-pin")
        let middle = fixture.feature.branchEntries(fixture.project, ref: pin, in: .branchMenu)
        let middleWidth = PopupMenu.width(fitting: Self.items(middle), in: GitFeature.branchMenuWidths)
        #expect(middleWidth > GitFeature.branchMenuWidths.lowerBound)
        #expect(middleWidth < GitFeature.branchMenuWidths.upperBound)
    }

    @Test("Cherry-pick of a commit is off with a note for a commit in main, a merge commit and while a stop waits")
    func cherryPickOff() async throws {
        let fixture = try await Fixture()
        defer { fixture.bench.remove() }
        let commit = Commit(
            hash: "5e0b9d2aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            parents: ["p1"],
            author: "Ann",
            email: "ann@drakkar.dev",
            date: Date(),
            subject: "Pick me"
        )
        let item = fixture.feature.cherryPickItem(commit, in: fixture.project, holdsIt: false)
        #expect(item.isEnabled)
        #expect(item.icon == .cherryPick)
        #expect(item.hint == "Apply 5e0b9d2 onto main")

        let held = fixture.feature.cherryPickItem(commit, in: fixture.project, holdsIt: true)
        #expect(!held.isEnabled && held.note == "in main" && held.hint == "Already in main")

        var merge = commit
        merge.parents = ["p1", "p2"]
        let merged = fixture.feature.cherryPickItem(merge, in: fixture.project, holdsIt: false)
        #expect(!merged.isEnabled && merged.note == "merge commit")

        fixture.project.gitState.inProgress = GitOperation(
            kind: .cherryPick,
            branch: "main",
            incoming: "0a38321",
            incomingCommit: "0a38321",
            unmergedPaths: ["a.txt"],
            conflictedPaths: ["a.txt"]
        )
        let stopped = fixture.feature.cherryPickItem(commit, in: fixture.project, holdsIt: false)
        #expect(!stopped.isEnabled && stopped.note == "cherry-picking")
        let entries = fixture.feature.branchEntries(fixture.project, ref: fixture.ref("feature/a"), in: .branchMenu)
        #expect(try Self.item("Merge 'feature/a' into 'main'", in: entries).note == "cherry-picking")
    }

    @Test("A workspace's branch in the branch menu opens its menu and keeps its note")
    func workspaceRow() async throws {
        let fixture = try await Fixture()
        defer { fixture.bench.remove() }
        var parts = WindowParts.none
        parts.git = fixture.feature
        fixture.hooks.install(parts)
        let refs = [fixture.ref("main", isCurrent: true), fixture.ref("feature/held")]

        let rows = Self.items(BranchMenu.entries(for: fixture.project, refs: refs, hooks: fixture.hooks))

        let row = try #require(rows.first { $0.search.text == "feature/held" })
        #expect(row.isEnabled)
        #expect(row.showsMore)
        #expect(row.note == "in held")
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        var opened: PopupMenu?
        var shown = row
        let submenu = try #require(row.submenu)
        shown.submenu = {
            let menu = submenu()
            opened = menu
            return menu
        }
        let parent = PopupMenu([.item(shown)], width: 300)
        parent.show(in: window, anchor: nil, placement: .at(NSPoint(x: 300, y: 300)))
        parent.keyDown(with: try Bench.key(125, ""))
        parent.keyDown(with: try Bench.key(124, ""))
        #expect(opened?.superview != nil)
        parent.close()
    }
}
