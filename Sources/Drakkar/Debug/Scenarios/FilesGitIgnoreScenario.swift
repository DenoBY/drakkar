#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Git › of the Files tree's menu: on a file git does not track, Add to .git/info/exclude writes `/scratch.py` at the
/// end of `.git/info/exclude`, says so in a notice and turns the row the ignored colour; Git › then greys both Adds
/// with the rule that ignores it; Add to .gitignore of another new file writes its line to `.gitignore`, which git
/// shows changed; a tracked file's Adds are greyed with why.
///
/// A file deleted outside the app shows in Changes struck through with its lines; a press opens nothing, and Git ›
/// Rollback… is there to bring it back.
enum FilesGitIgnoreScenario {
    static let excluded = "scratch.py"
    static let ignored = "notes.txt"

    static let scenario = Scenario(
        block: .files,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Git/GitIgnore.swift",
            "Sources/DrakkarHost/Git/CLIGitClient+Ignore.swift",
            "Sources/DrakkarHost/Workspaces/InfoExclude.swift",
            "Sources/DrakkarState/Files/FilesStore+Ignore.swift",
            "Sources/DrakkarUI/Files/FilesSidebarView.swift",
            "Sources/DrakkarUI/Files/FilesSidebarView+Git.swift",
            "Sources/DrakkarState/Files/FileTree.swift",
            "Sources/DrakkarUI/Components/PopupMenu.swift",
            "Sources/DrakkarUI/Components/MenuItem.swift",
            "Sources/DrakkarUI/Components/MenuOutline.swift",
            "Sources/DrakkarUI/Components/MenuParts.swift",
            "Sources/DrakkarUI/Components/MenuRowView.swift",
            "Sources/DrakkarUI/Components/MenuSearchRow.swift",
            "Sources/DrakkarUI/Components/SubmenuPanel.swift",
        ),
        summary: "Git › in the tree: Add to .git/info/exclude and Add to .gitignore write the file's line, the row "
            + "turns ignored with a notice; tracked and ignored files grey both Adds with why; a deleted file in "
            + "Changes opens nothing and offers Rollback…"
    ) { s in
        let repo = try await s.prepare("Make shop: README.md, .gitignore; \(excluded) and \(ignored) new") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit(
                "Add the shop",
                writing: ["README.md": "# Shop\n", ".gitignore": "logs/\n"],
                in: repo
            )
            try s.disk.write("print(1)\n", to: excluded, in: repo)
            try s.disk.write("todo\n", to: ignored, in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let mode = try s.ui.files(of: project)
        let branch = try s.found(project.main.branch, "the checked-out branch")

        try await s.step("Press ⇧⌘E (Files)") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            _ = try s.ui.treeRow("\(excluded) · not in git", in: window)
        }

        try await openGit(of: excluded, window: window, s: s, shot: "git-submenu") { submenu in
            let exclude = try s.ui.menuItem("Add to .git/info/exclude", in: window)
            try s.check(exclude.isAccessibilityEnabled(), "Add to .git/info/exclude enabled", got: "disabled")
            try ScenarioCheckFailure.requireEqual(
                exclude.toolTip,
                "Adds /\(excluded) to .git/info/exclude: ignored only on this Mac, in this project and its "
                    + "workspaces; never committed",
                "its tooltip"
            )
            let gitignore = try s.ui.menuItem("Add to .gitignore", in: window)
            try ScenarioCheckFailure.requireEqual(
                gitignore.toolTip,
                "Adds /\(excluded) to .gitignore at the repository root: ignored for everyone once committed",
                "its tooltip"
            )
            let rollback = try s.ui.menuItem("Rollback…", in: window)
            try s.check(!rollback.isAccessibilityEnabled(), "Rollback… greyed", got: "enabled")
            try s.check(
                rollback.toolTip?.hasPrefix("Not in git yet: nothing to go back to.") == true,
                "Rollback… saying the file is not in git",
                got: rollback.toolTip ?? "no tip"
            )
            // All three in the submenu's own window, the Adds first.
            try s.check(
                [exclude, gitignore, rollback].allSatisfy { $0.window === submenu },
                "the items in the submenu",
                got: "elsewhere"
            )
        }

        try await s.step("Click Add to .git/info/exclude") {
            try s.user.press(try s.ui.menuItem("Add to .git/info/exclude", in: window))
        } expect: {
            let exclude = try s.disk.read(".git/info/exclude", in: repo)
            try s.check(
                exclude.hasSuffix("\n/\(excluded)\n"),
                "/\(excluded) at the end of .git/info/exclude",
                got: exclude
            )
            let row = try s.found(mode.rows.first { $0.id == excluded }, "the row \(excluded)")
            try ScenarioCheckFailure.requireEqual(row.mark, .ignored, "\(excluded)'s colour")
            _ = try s.notice("Added to .git/info/exclude", saying: "shop · \(branch) · /\(excluded)", in: window)
            try s.check((try? s.ui.menuItem("Git", in: window)) == nil, "the menus closed", got: "still open")
        }
        await s.shot("added-to-exclude", of: window)

        try await openGit(of: excluded, window: window, s: s, waitingForRule: true) { _ in
            for title in ["Add to .gitignore", "Add to .git/info/exclude"] {
                let item = try s.ui.menuItem(title, in: window)
                try s.check(!item.isAccessibilityEnabled(), "\(title) greyed", got: "enabled")
                try ScenarioCheckFailure.requireEqual(
                    item.toolTip,
                    "Already ignored by .git/info/exclude",
                    "why \(title) is off"
                )
            }
        }
        try await closeMenus(window: window, s: s)

        try await openGit(of: "README.md", window: window, s: s) { _ in
            let item = try s.ui.menuItem("Add to .gitignore", in: window)
            try s.check(!item.isAccessibilityEnabled(), "Add to .gitignore greyed", got: "enabled")
            try ScenarioCheckFailure.requireEqual(item.toolTip, "Tracked by git: ignoring it won't hide it.", "why")
        }
        try await closeMenus(window: window, s: s)

        try await openGit(of: ignored, window: window, s: s) { _ in
            let item = try s.ui.menuItem("Add to .gitignore", in: window)
            try s.check(item.isAccessibilityEnabled(), "Add to .gitignore enabled", got: "disabled")
        }
        try await s.step("Click Add to .gitignore") {
            try s.user.press(try s.ui.menuItem("Add to .gitignore", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read(".gitignore", in: repo),
                "logs/\n/\(ignored)\n",
                ".gitignore"
            )
            let row = try s.found(mode.rows.first { $0.id == ignored }, "the row \(ignored)")
            try ScenarioCheckFailure.requireEqual(row.mark, .ignored, "\(ignored)'s colour")
            let gitignore = try s.found(mode.rows.first { $0.id == ".gitignore" }, "the row .gitignore")
            try ScenarioCheckFailure.requireEqual(gitignore.mark, .modified, ".gitignore changed in git")
            _ = try s.notice("Added to .gitignore", saying: "shop · \(branch) · /\(ignored)", in: window)
        }
        await s.shot("added-to-gitignore", of: window)
        try await deletedFile(repo: repo, mode: mode, window: window, s: s)
    }

    /// A file deleted outside the app: Changes lists it struck through with its lines, a press opens nothing, its
    /// menu is its path and Git ›, whose Rollback… brings it back.
    private static func deletedFile(repo: URL, mode: FilesStore, window: NSWindow, s: ScenarioContext) async throws {
        let deleted = "README.md · deleted"
        try await s.prepare("Delete README.md outside the app") {
            try FileManager.default.removeItem(at: repo.appending(path: "README.md"))
        }
        try await s.step("Press Changes over the tree") {
            try s.user.press(try changesSegment(in: window, s: s))
        } expect: {
            _ = try s.ui.treeRow(deleted, in: window)
            let row = try s.found(mode.rows.first { $0.id == "README.md" }, "the row README.md")
            try s.check(row.isDeleted && row.deletions == 1, "README.md deleted, −1", got: "\(row)")
        }
        await s.shot("deleted-file", of: window)
        try await s.step("Press README.md") {
            try s.user.press(try s.ui.treeRow(deleted, in: window))
        } expect: {
            try s.check(!mode.tabs.contains { $0.path == "README.md" }, "no tab of README.md", got: "one opened")
            _ = try s.ui.treeRow(deleted, in: window)
        }
        try await s.step("Right-click README.md") {
            try s.user.rightClick(try s.ui.treeRow(deleted, in: window))
        } expect: {
            for title in ["Open", "Reveal in Finder", "Rename…", "Delete…"] {
                try s.check((try? s.ui.menuItem(title, in: window)) == nil, "no \(title)", got: "there is one")
            }
            _ = try s.ui.menuItem("Copy path", in: window)
        }
        try await s.step("Click Git") {
            try s.user.press(try s.ui.menuItem("Git", in: window))
        } expect: {
            let rollback = try s.ui.menuItem("Rollback…", in: window)
            try s.check(rollback.isAccessibilityEnabled(), "Rollback… enabled", got: "disabled")
        }
        try await closeMenus(window: window, s: s, leaving: deleted)
    }

    /// The Changes segment over the tree.
    private static func changesSegment(in window: NSWindow, s: ScenarioContext) throws -> NSView {
        try s.found(
            s.ui.views(in: window).lazy.compactMap { $0 as? FilesSidebarView }.flatMap(UIProbe.subtree).first {
                $0.accessibilityRole() == .radioButton && $0.accessibilityLabel() == "Changes"
            },
            "the Changes segment over the tree"
        )
    }

    /// Right-clicks `file` in the tree and clicks Git in its menu: Git › opens in a window of its own beside the
    /// menu, and `expect` checks it. `waitingForRule` waits, before the click, for git to name the rule that
    /// ignores the file; `shot` names pictures of the menu and of the submenu.
    private static func openGit(
        of file: String,
        window: NSWindow,
        s: ScenarioContext,
        waitingForRule: Bool = false,
        shot: String? = nil,
        expect: @escaping (NSWindow) throws -> Void
    ) async throws {
        try await s.step("Right-click \(file) in the tree") {
            try s.user.rightClick(try s.ui.treeRow(startingWith: file, in: window))
        } expect: {
            let git = try s.ui.menuItem("Git", in: window)
            try s.check(git.isAccessibilityEnabled(), "Git enabled", got: "disabled")
            // In a group of its own right before Rename… and Delete….
            let rename = try s.ui.menuItem("Rename…", in: window).convert(NSPoint.zero, to: nil).y
            try s.check(git.convert(NSPoint.zero, to: nil).y > rename, "Git above Rename…", got: "below it")
            if waitingForRule {
                let sidebar = s.ui.views(in: window).lazy.compactMap { $0 as? FilesSidebarView }.first
                let asked = sidebar?.menuIgnoreRule
                try s.check(
                    asked?.row == file && asked?.rule != nil,
                    "git named the rule",
                    got: String(describing: asked)
                )
            }
        }
        var submenu: NSWindow?
        try await s.step("Click Git") {
            try s.user.press(try s.ui.menuItem("Git", in: window))
        } expect: {
            let rollback = try s.ui.menuItem("Rollback…", in: window)
            let panel = try s.found(rollback.window, "the submenu's window")
            try s.check(panel !== window && panel.parent === window, "a child window", got: "\(panel)")
            let git = try s.ui.menuItem("Git", in: window)
            let row = window.convertToScreen(git.convert(git.bounds, to: nil))
            try s.check(
                panel.frame.minX >= row.maxX || panel.frame.maxX <= row.minX,
                "the submenu beside the menu",
                got: "\(panel.frame) over the row \(row)"
            )
            try expect(panel)
            submenu = panel
        }
        if let shot, let submenu {
            await s.shot("\(shot)-menu", of: window)
            await s.shot(shot, of: submenu)
        }
    }

    /// Esc closes Git ›, a second Esc the menu; the tree is as it was, the row `leaving` on it.
    private static func closeMenus(
        window: NSWindow,
        s: ScenarioContext,
        leaving row: String = "README.md"
    ) async throws {
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check((try? s.ui.menuItem("Rollback…", in: window)) == nil, "Git › closed", got: "still open")
            _ = try s.ui.menuItem("Git", in: window)
        }
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check((try? s.ui.menuItem("Git", in: window)) == nil, "the menu closed", got: "still open")
            _ = try s.ui.treeRow(startingWith: row, in: window)
        }
    }
}
#endif
