#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Excluded folders of one project and of every one: Mark as excluded in a folder's menu of the Files tree draws it
/// with a bright rim round a dark red-brown fill and keeps it in the project's preferences; Cancel exclusion lets a built-in one (`vendor`) back
/// into this project; Settings › Files lists every project's folders and the project's own marks.
enum ExcludedFoldersScenario {
    static let marked = "docs"

    static let scenario = Scenario(
        block: .files,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Files/ExcludedFolders.swift",
            "Sources/DrakkarState/Files/ExcludedFolderMarks.swift",
            "Sources/DrakkarState/Files/FileTree.swift",
            "Sources/DrakkarUI/Files/FilesSidebarView.swift",
            "Sources/DrakkarUI/Settings/SettingsFilesPage.swift",
            "Sources/DrakkarUI/Components/FileIcons/FileIcon.swift",
        ),
        summary: "Mark as excluded and Cancel exclusion in the tree; Settings › Files lists both scopes"
    ) { s in
        let repo = try await s.prepare("Make shop: app/, docs/ with old/, vendor/ git ignores") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit(
                "Add the shop",
                writing: [
                    ".gitignore": "vendor/\n", "app/a.php": "<?php\n", "docs/a.md": "# A\n", "docs/old/b.md": "# B\n",
                ],
                in: repo
            )
            try s.disk.write("<?php\n", to: "vendor/autoload.php", in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let mode = try s.ui.files(of: project)

        try await s.step("Press ⇧⌘E (Files)") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            _ = try s.ui.treeRow("\(marked)/", in: window)
        }

        try await s.step("Click the eye (Show excluded folders)") {
            try s.user.press(try s.ui.treeButton("Show excluded folders", in: window))
        } expect: {
            _ = try s.ui.treeRow("vendor/ · excluded", in: window)
            let vendor = try s.found(mode.rows.first { $0.id == "vendor/" }, "the row vendor/")
            try s.check(vendor.excludesItself, "vendor/ drawn excluded", got: "an ordinary folder")
        }

        try await s.step("Right-click \(marked)/ in the tree") {
            try s.user.rightClick(try s.ui.treeRow("\(marked)/", in: window))
        } expect: {
            let item = try s.ui.menuItem("Mark as excluded", in: window)
            // In a group of its own after Reveal in Finder, before Rename….
            let rename = try s.ui.menuItem("Rename…", in: window).convert(NSPoint.zero, to: nil).y
            try s.check(item.convert(NSPoint.zero, to: nil).y > rename, "Mark as excluded above Rename…", got: "below")
        }
        await s.shot("tree-menu", of: window)

        try await s.step("Click Mark as excluded") {
            try s.user.press(try s.ui.menuItem("Mark as excluded", in: window))
        } expect: {
            _ = try s.ui.treeRow("\(marked)/ · excluded", in: window)
            let row = try s.found(mode.rows.first { $0.id == "\(marked)/" }, "the row \(marked)/")
            try s.check(row.excludesItself, "\(marked)/ drawn excluded", got: "an ordinary folder")
            try s.check(!row.showsIgnored, "its name in git's colour only", got: "the ignored colour")
            try ScenarioCheckFailure.requireEqual(
                s.app.store.preferences.excludedFolderMarks(of: repo).excluded,
                ["/\(marked)"],
                "the project's marks"
            )
        }
        await s.shot("tree-excluded", of: window)

        try await s.step("Right-click vendor/ in the tree") {
            try s.user.rightClick(try s.ui.treeRow("vendor/ · excluded", in: window))
        } expect: {
            _ = try s.ui.menuItem("Cancel exclusion", in: window)
        }

        try await s.step("Click Cancel exclusion") {
            try s.user.press(try s.ui.menuItem("Cancel exclusion", in: window))
        } expect: {
            _ = try s.ui.treeRow("vendor/ · ignored", in: window)
            try ScenarioCheckFailure.requireEqual(
                s.app.store.preferences.excludedFolderMarks(of: repo).included,
                ["/vendor"],
                "the built-in lines the project cancelled"
            )
        }

        var settings: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: window)
        } expect: {
            settings = try s.ui.settingsWindow()
        }
        let settingsWindow = try s.found(settings, "the Settings window")
        s.ui.exposeSwiftUIAccessibility()

        try await s.step("Click Files in the list") {
            try s.user.press(try s.ui.accessibleButton("Files", in: settingsWindow))
        } expect: {
            try s.ui.requireSettingsPage("Files", in: settingsWindow)
            for text in ["IN EVERY PROJECT", "IN ONE PROJECT", "/\(marked)", "/vendor", "not excluded"] {
                try s.check(s.ui.showsText(text, in: settingsWindow), "“\(text)” on the page", got: "missing")
            }
            let folded = "Built-in, node_modules, vendor, .idea, dist +17"
            let builtIn = s.ui.showsText(startingWith: folded, in: settingsWindow)
            try s.check(builtIn, "the built-in folders folded in one row", got: "missing")
        }
        await s.shot("settings-files", of: settingsWindow)
    }
}
#endif
