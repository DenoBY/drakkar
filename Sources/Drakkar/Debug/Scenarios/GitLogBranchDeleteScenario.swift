import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// Branches of the Git log's tree picked and deleted: the commits of main not on origin yet are drawn green
/// down to origin/main; a click filters the log, ⇧ and ⌘ pick more branches and leave the log as it is; the
/// right-click menu deletes the merged ones at once, keeping main, and Undo brings them back with their
/// upstream; a branch with work of its own and its origin branch go after the question, on the remote too.
///
/// Everything is deleted in the scenario's own repository and its bare remote, both in the scenario's root.
enum GitLogBranchDeleteScenario {
    /// Merged into main, local only.
    static let cleanup = "cart-cleanup"
    /// Merged into main, pushed with an upstream.
    static let typo = "cart-typo"
    /// A commit of its own, pushed with an upstream.
    static let coupons = "coupons"
    static let pushed = "Add the cart"
    static let couponsCommit = "Add coupons"
    static let unpushed = ["Show the cart total", "Round the total to cents", "Name the cart in the title"]

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/GitLogPanel.swift",
            "Sources/DrakkarUI/Git/GitLogTable.swift",
            "Sources/DrakkarUI/Git/GitViews.swift",
            "Sources/DrakkarUI/Git/GitFeature.swift",
            "Sources/DrakkarUI/Git/BranchDeletionDialog.swift",
            "Sources/DrakkarUI/Git/BranchDeletionFlow.swift",
            "Sources/DrakkarState/Git/BranchDeletion.swift",
            "Sources/DrakkarState/Git/GitLogStore+Deletion.swift",
            "Sources/DrakkarServices/Git/CLIGitClient+Branches.swift",
        ),
        summary:
            "Git log branches: unpushed commits green down to origin/main; click filters, ⇧ and ⌘ pick without "
            + "filtering; Delete 2 branches with 1 kept, Undo brings them back with their upstream; an unmerged "
            + "branch and its origin branch go after Delete anyway, on the bare remote too"
    ) { s in
        let (repo, origin) = try await s.prepare(
            "Make shop pushed to a bare origin, with \(cleanup), \(typo) merged, \(coupons) unmerged and pushed, "
                + "and three commits of main not pushed"
        ) {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit(pushed, writing: ["cart.txt": "cart\n"], in: repo)
            let origin = try await s.disk.addOrigin("shop.git", to: repo)
            // Deleting on the remote goes only to this bare repository, in the scenario's root.
            let root = s.disk.repos.resolvingSymlinksInPath().path(percentEncoded: false)
            try s.check(
                origin.resolvingSymlinksInPath().path(percentEncoded: false).hasPrefix(root),
                "origin in the scenario's root \(root)",
                got: origin.path(percentEncoded: false)
            )
            _ = try await s.disk.git(["checkout", "-q", "-b", coupons], in: repo)
            try await s.disk.commit(couponsCommit, writing: ["coupons.txt": "coupons\n"], in: repo)
            _ = try await s.disk.git(["push", "-q", "-u", "origin", coupons], in: repo)
            _ = try await s.disk.git(["checkout", "-q", "main"], in: repo)
            _ = try await s.disk.git(["branch", cleanup], in: repo)
            _ = try await s.disk.git(["branch", typo], in: repo)
            _ = try await s.disk.git(["push", "-q", "-u", "origin", typo], in: repo)
            for (index, subject) in unpushed.reversed().enumerated() {
                try await s.disk.commit(subject, writing: ["total.txt": "\(index)\n"], in: repo)
            }
            return (repo, origin)
        }
        let hashes = try await s.prepare("Note where \(cleanup) and \(typo) point") {
            [cleanup: try await s.disk.hash(of: cleanup, in: repo), typo: try await s.disk.hash(of: typo, in: repo)]
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        try await s.step("Press ⌘9 (Git Log)") {
            try s.user.press("9", .command, in: window)
        } expect: {
            try s.check(project.isGitLogOpen, "the Git log open", got: "closed")
            let rows = try commits(in: window, s: s)
            try s.check(
                Set(rows.map(\.name)) == Set(unpushed + [couponsCommit, pushed, "Start shop"]),
                "every commit in the log",
                got: names(rows)
            )
            let green = try greens(in: window, s: s)
            for subject in unpushed {
                try s.check(
                    green[subject]?.dot == true,
                    "the dot of “\(subject)” green, not pushed",
                    got: "\(green)"
                )
            }
            try s.check(
                green[pushed]?.dot == false && green[pushed]?.above == true && green[pushed]?.below == false,
                "origin/main's “\(pushed)” with its own dot, the green line ending in it from above",
                got: "\(green[pushed].map { "\($0)" } ?? "no row")"
            )
            for subject in [couponsCommit, "Start shop"] {
                try s.check(green[subject]?.dot == false, "the dot of “\(subject)” not green", got: "\(green)")
            }
            try s.check(green["Start shop"]?.above == false, "no green below origin/main", got: "\(green)")
            _ = try treeRow(cleanup, in: window, s: s)
        }
        await s.shot("unpushed-green", of: window)

        try await s.step("Click \(cleanup) in the branch tree") {
            try s.user.press(try treeRow(cleanup, in: window, s: s))
        } expect: {
            try requireFilter(cleanup, in: window, s: s)
            try requirePicked([cleanup], in: window, s: s)
        }
        let filtered = try commits(in: window, s: s).map(\.name)

        try await s.step("⇧-click \(typo)") {
            let row = try treeRow(typo, in: window, s: s)
            try s.user.click(at: try UIProbe.emptySpot(of: row), modifiers: .shift, in: window)
        } expect: {
            try requirePicked([cleanup, typo], in: window, s: s)
            try requireFilter(cleanup, in: window, s: s)
            try ScenarioCheckFailure.requireEqual(try commits(in: window, s: s).map(\.name), filtered, "the commits")
        }

        try await s.step("⌘-click main") {
            let row = try treeRow("main", in: window, s: s)
            try s.user.click(at: try UIProbe.emptySpot(of: row), modifiers: .command, in: window)
        } expect: {
            try requirePicked([cleanup, typo, "main"], in: window, s: s)
            try requireFilter(cleanup, in: window, s: s)
            try ScenarioCheckFailure.requireEqual(try commits(in: window, s: s).map(\.name), filtered, "the commits")
        }

        try await s.step("Right-click \(typo)") {
            try s.user.rightClick(try treeRow(typo, in: window, s: s))
        } expect: {
            let item = try s.ui.menuItem("Delete 2 branches", in: window)
            let note = texts(in: item)
            try s.check(note.contains("1 kept"), "the note “1 kept”: main stays", got: note.joined(separator: ", "))
            try requirePicked([cleanup, typo, "main"], in: window, s: s)
        }
        await s.shot("delete-menu", of: window)

        var notice = ""
        try await s.step("Press Delete 2 branches") {
            try s.user.press(try s.ui.menuItem("Delete 2 branches", in: window))
        } expect: {
            let branches = try await s.disk.branches(of: repo)
            try s.check(
                !branches.contains(cleanup) && !branches.contains(typo) && branches.contains("main"),
                "\(cleanup) and \(typo) gone, main kept",
                got: branches.joined(separator: ", ")
            )
            notice = try noticeTexts("Deleted 2 branches", in: window, s: s).joined(separator: " | ")
            try requireFilter(nil, in: window, s: s)
        }
        try s.check(
            notice.contains("All were merged into main.") && notice.contains("Kept: main — current branch"),
            "the notice telling they were merged and main was kept",
            got: notice
        )
        await s.shot("deleted-notice", of: window)

        try await s.step("Click Undo in the notice") {
            let deleted = try noticeView("Deleted 2 branches", in: window, s: s)
            try s.user.press(try s.ui.button("Undo", in: window, inside: deleted))
        } expect: {
            for (branch, hash) in hashes {
                let now = try? await s.disk.hash(of: branch, in: repo)
                try s.check(now == hash, "\(branch) back on \(GitText.short(hash))", got: now ?? "no branch")
            }
            let upstream = try? await s.disk.git(["rev-parse", "--abbrev-ref", "\(typo)@{upstream}"], in: repo)
            try ScenarioCheckFailure.requireEqual(upstream, "origin/\(typo)", "the upstream of \(typo)")
            try s.check(s.ui.labels("Deleted 2 branches", in: window).isEmpty, "the notice closed", got: "still there")
            _ = try treeRow(typo, in: window, s: s)
        }

        try await s.step("Click Remote in the branch tree") {
            try s.user.press(try treeRow("Remote", in: window, s: s))
        } expect: {
            _ = try treeRow("origin/\(coupons)", in: window, s: s)
        }

        try await s.step("Click \(coupons)") {
            try s.user.press(try treeRow(coupons, in: window, s: s))
        } expect: {
            try requireFilter(coupons, in: window, s: s)
            try requirePicked([coupons], in: window, s: s)
        }

        try await s.step("⌘-click origin/\(coupons)") {
            let row = try treeRow("origin/\(coupons)", in: window, s: s)
            try s.user.click(at: try UIProbe.emptySpot(of: row), modifiers: .command, in: window)
        } expect: {
            try requirePicked([coupons, "origin/\(coupons)"], in: window, s: s)
            try requireFilter(coupons, in: window, s: s)
        }

        try await s.step("Right-click origin/\(coupons)") {
            try s.user.rightClick(try treeRow("origin/\(coupons)", in: window, s: s))
        } expect: {
            // The … says it asks first: work of coupons and a branch on origin go.
            let shown = texts(in: try s.ui.menuItem("Delete 2 branches…", in: window))
            try s.check(shown.count == 1, "no note: nothing kept", got: shown.joined(separator: ", "))
        }
        await s.shot("delete-menu-asks", of: window)

        try await s.step("Press Delete 2 branches…") {
            try s.user.press(try s.ui.menuItem("Delete 2 branches…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Delete 2 branches?", in: window)
            let shown = texts(in: dialog)
            for text in [
                "Undo brings back the local branches for 2 minutes. The ones on origin are deleted for everyone "
                    + "and do not come back.",
                "1 not merged — commits on no other branch\n\(coupons)  1 commit",
                "1 on origin — deleted on the server\norigin/\(coupons)",
                "Esc cancel",
            ] {
                try s.check(shown.contains(text), "“\(text)” in the dialog", got: shown.joined(separator: " | "))
            }
            _ = try s.ui.button("Cancel", in: window, inside: dialog)
            _ = try s.ui.button("Delete anyway", in: window, inside: dialog)
        }
        await s.shot("delete-dialog", of: window)

        try await s.step("Press Delete anyway") {
            let dialog = try s.ui.requireDialog("Delete 2 branches?", in: window)
            try s.user.press(try s.ui.button("Delete anyway", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Delete 2 branches?", in: window) == nil, "the dialog closed", got: "open")
            let local = try await s.disk.branches(of: repo)
            try s.check(!local.contains(coupons), "\(coupons) gone here", got: local.joined(separator: ", "))
            let remote = try await s.disk.branches(of: origin)
            try s.check(
                !remote.contains(coupons) && remote.contains(typo),
                "\(coupons) gone on the bare origin, \(typo) still there",
                got: remote.joined(separator: ", ")
            )
            notice = try noticeTexts("Deleted 2 branches", in: window, s: s).joined(separator: " | ")
            try requireFilter(nil, in: window, s: s)
        }
        try s.check(
            notice.contains("1 local, 1 on origin. Undo brings back the local ones."),
            "the notice telling one went on origin",
            got: notice
        )
        await s.shot("deleted-remote-notice", of: window)
    }

    // MARK: - The log

    /// The rows of the log, as VoiceOver reads them.
    private static func commits(in window: NSWindow, s: ScenarioContext) throws -> [AccessibleElement] {
        try s.found(s.ui.drawnRows(inListLabeled: "Commits", in: window), "the log's commits")
    }

    private static func names(_ rows: [AccessibleElement]) -> String {
        rows.map { $0.isSelected ? "[\($0.name)]" : $0.name }.joined(separator: " | ")
    }

    /// Where a row's graph is drawn in the unpushed green: its dot, the line above the dot and the line below it.
    private struct Green {
        let dot: Bool
        let above: Bool
        let below: Bool
    }

    /// Where the graph of each row of the log is drawn in the unpushed green, by subject.
    private static func greens(
        in window: NSWindow,
        s: ScenarioContext
    ) throws -> [String: Green] {
        let list = try s.found(
            s.ui.views(in: window).first { $0.accessibilityRole() == .list && $0.accessibilityLabel() == "Commits" },
            "the log's commits"
        )
        var found: [String: Green] = [:]
        for element in list.accessibilityChildren() ?? [] {
            guard let row = element as? NSAccessibilityElement, let subject = row.accessibilityLabel() else { continue }
            let frame = row.accessibilityFrameInParentSpace()
            // The graph is at the row's left; the subject, author and date are never green.
            let strip = NSRect(x: frame.minX, y: frame.minY, width: min(frame.width, 80), height: frame.height)
            found[subject] = try green(in: strip, of: list, s: s)
        }
        return found
    }

    /// Whether `rect` of `view` is drawn in the unpushed green: a dot is a run across the middle line wider
    /// than a lane's line; above and below are any green in the top and the bottom quarter.
    private static func green(
        in rect: NSRect,
        of view: NSView,
        s: ScenarioContext
    ) throws -> Green {
        let bitmap = try s.found(view.bitmapImageRepForCachingDisplay(in: rect), "a bitmap of the log")
        view.cacheDisplay(in: rect, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / rect.width
        // The bitmap holds the display's colours: the green is compared as drawn there.
        let target = try s.found(
            Theme.Color.statusDone.nsColor.usingColorSpace(bitmap.colorSpace),
            "the unpushed green in the log's colours"
        )
        func isGreen(_ x: Int, _ y: Int) -> Bool {
            guard let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0.9 else { return false }
            let tolerance = 0.06
            return abs(color.redComponent - target.redComponent) < tolerance
                && abs(color.greenComponent - target.greenComponent) < tolerance
                && abs(color.blueComponent - target.blueComponent) < tolerance
        }
        let height = bitmap.pixelsHigh
        let quarter = max(1, height / 4)
        func anyGreen(_ rows: Range<Int>) -> Bool {
            rows.contains { y in (0..<bitmap.pixelsWide).contains { x in isGreen(x, y) } }
        }
        // The bitmap's first line is the top of what it shows.
        let above = anyGreen(0..<quarter)
        let below = anyGreen((height - quarter)..<height)
        var widest = 0
        var run = 0
        for x in 0..<bitmap.pixelsWide {
            run = isGreen(x, height / 2) ? run + 1 : 0
            widest = max(widest, run)
        }
        // Lines are 2 points wide, dots 8 across.
        return Green(dot: CGFloat(widest) / scale > 4, above: above, below: below)
    }

    // MARK: - The branch tree and the filter

    /// The branch tree's rows top to bottom with their names: a remote branch's as `origin/x`.
    private static func treeRows(in window: NSWindow, s: ScenarioContext) throws -> [(name: String, row: NSView)] {
        let tree = try s.found(s.ui.views(in: window).lazy.compactMap { $0 as? BranchTree }.first, "the branch tree")
        // Remote's only folder is origin: the rows after it are its branches.
        var inRemote = false
        return tree.subviews.sorted { $0.frame.minY < $1.frame.minY }.compactMap { row in
            guard let title = row.subviews.lazy.compactMap({ $0 as? NSTextField }).first?.stringValue else {
                return nil
            }
            defer { if title == "Remote" { inRemote = true } }
            return (inRemote && title != "origin" ? "origin/\(title)" : title, row)
        }
    }

    /// The tree's row of the branch or group `name`, `origin/x` for a remote branch.
    private static func treeRow(_ name: String, in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let rows = try treeRows(in: window, s: s)
        return try s.found(
            rows.first { $0.name == name && UIProbe.isOnScreen($0.row) }?.row,
            "the row \(name) in the branch tree (rows: \(rows.map(\.name).joined(separator: ", ")))"
        )
    }

    /// Fails unless the branches picked in the tree, drawn selected, are `names`.
    private static func requirePicked(_ names: Set<String>, in window: NSWindow, s: ScenarioContext) throws {
        let rows = try treeRows(in: window, s: s)
        let picked = rows.filter { ($0.row as? Surface)?.background == Theme.Color.surfaceSelected }.map(\.name)
        try s.check(
            Set(picked) == names && picked.count == names.count,
            "picked: \(names.sorted().joined(separator: ", "))",
            got: picked.joined(separator: ", ")
        )
    }

    /// Fails unless the Branch filter shows `branch`, or no branch for `nil`.
    private static func requireFilter(_ branch: String?, in window: NSWindow, s: ScenarioContext) throws {
        let chip = try s.found(
            s.ui.views(in: window).lazy.compactMap { $0 as? FilterChip }.first { $0.name == "Branch" },
            "the Branch filter"
        )
        let shown = texts(in: chip).filter { $0 != "Branch" && $0 != "Branch:" }
        try s.check(
            branch.map { shown == [$0] } ?? shown.isEmpty,
            branch.map { "the Branch filter on \($0)" } ?? "the Branch filter cleared",
            got: shown.isEmpty ? "cleared" : shown.joined(separator: ", ")
        )
    }

    // MARK: - Texts

    /// The texts shown inside `view`.
    private static func texts(in view: NSView) -> [String] {
        UIProbe.subtree(view).compactMap { $0 as? NSTextField }
            .filter { !$0.isHiddenOrHasHiddenAncestor && !$0.stringValue.isEmpty }.map(\.stringValue)
    }

    /// The notice titled `title`.
    private static func noticeView(_ title: String, in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let label = try s.ui.label(title, in: window)
        return try s.found(
            sequence(first: label as NSView, next: \.superview).first { $0 is NoticeView },
            "the notice “\(title)”"
        )
    }

    /// What the notice titled `title` reads, its title first.
    private static func noticeTexts(_ title: String, in window: NSWindow, s: ScenarioContext) throws -> [String] {
        texts(in: try noticeView(title, in: window, s: s))
    }
}
