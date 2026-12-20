#if DEBUG
import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

/// The filters of the Git log: Esc in the search clears its text, and once it is empty leaves the field; the
/// Branch popover lists the branches, typing narrows them and a press picks one; the Paths popover checks a
/// file and stays open; a double-click in the branch tree adds a branch, or HEAD, to the filter.
enum GitLogFiltersScenario {
    static let branch = "topic"
    static let file = "README.md"

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/GitLogFilters.swift",
            "Sources/DrakkarUI/Git/GitLogPanel.swift",
            "Sources/DrakkarUI/Git/GitLogFilterMenus.swift",
            "Sources/DrakkarState/Git/GitLogFilterMenu.swift",
            "Sources/DrakkarState/Git/GitLogBranchTree.swift",
            "Sources/DrakkarState/Git/GitLogChip.swift",
            "Sources/DrakkarUI/Git/GitLogFilterBar.swift",
            "Sources/DrakkarState/Git/BranchTreeSelection.swift",
            "Sources/DrakkarUI/Git/GitLogMetrics.swift",
            "Sources/DrakkarUI/Git/BranchTree.swift",
            "Sources/DrakkarUI/Components/DrawnList.swift",
            "Sources/DrakkarUI/Components/DrawnRowElement.swift",
            "Sources/DrakkarUI/Components/TextStamp.swift",
            "Sources/DrakkarState/Git/GitLogStore.swift",
            "Sources/DrakkarState/Git/GitLogStore+BranchTree.swift",
            "Sources/DrakkarState/Git/GitLogStore+BranchFilter.swift",
            "Sources/Drakkar/Debug/Scenarios/GitLogFiltersScenario+BranchTree.swift",
        ),
        summary:
            "Git log filters: Esc clears the search, Esc again leaves it; Branch lists, narrows and picks a branch; "
            + "Paths checks a file and stays open; a click in the branch tree picks, a double-click adds a branch to "
            + "the filter, picked rows read as one block; HEAD's row is picked and filters as a branch's"
    ) { s in
        let repo = try await s.prepare("Make the repository shop with the branch \(branch)") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.git(["branch", branch], in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        try await s.step("Press ⌘9 (Git Log)") {
            try s.user.press("9", .command, in: window)
        } expect: {
            try s.check(project.viewState.isGitLogOpen, "the Git log open", got: "closed")
            _ = try chip("Branch", in: window, s: s)
        }
        try await searchEscape(in: window, s: s)

        try await s.step("Click the Branch filter") {
            try s.user.press(try chip("Branch", in: window, s: s))
        } expect: {
            let rows = try options("Branch", in: window, s: s)
            try ScenarioCheckFailure.requireEqual(rows.map(\.name), ["All branches", "main", branch], "the branches")
            // The fill follows the pointer; the choice that is on says so itself.
            try s.check(rows.first?.value == "selected", "All branches selected", got: names(rows))
        }
        await s.shot("branch-filter", of: window)

        try await s.step("Type top") {
            s.user.type("top", in: window)
        } expect: {
            let rows = try options("Branch", in: window, s: s)
            try ScenarioCheckFailure.requireEqual(rows.map(\.name), ["All branches", branch], "the branches")
        }

        try await s.step("Press \(branch)") {
            try s.user.press(try s.ui.drawnRow(branch, inListLabeled: "Branch", in: window))
        } expect: {
            try s.check(s.ui.drawnRows(inListLabeled: "Branch", in: window) == nil, "the popover closed", got: "open")
            _ = try s.ui.label(branch, in: window, inside: try chip("Branch", in: window, s: s))
        }

        try await s.step("Click the Paths filter") {
            try s.user.press(try chip("Paths", in: window, s: s))
        } expect: {
            let rows = try options("Paths", in: window, s: s)
            try s.check(rows.contains { $0.name == file }, "a \(file) row", got: names(rows))
        }

        try await s.step("Press \(file)") {
            try s.user.press(try s.ui.drawnRow(file, inListLabeled: "Paths", in: window))
        } expect: {
            let row = try s.ui.drawnRow(file, inListLabeled: "Paths", in: window)
            try ScenarioCheckFailure.requireEqual(row.value, "checked", "\(file)")
            _ = try s.ui.label(file, in: window, inside: try chip("Paths", in: window, s: s))
        }
        await s.shot("paths-filter", of: window)
        try await branchTree(repo: repo, in: window, s: s)
    }

    /// Esc in the search with text clears it and shows every commit again; Esc on the empty search leaves it.
    private static func searchEscape(in window: NSWindow, s: ScenarioContext) async throws {
        let commit = "Start shop"
        try await s.step("Click the search") {
            try s.user.focus(try search(in: window, s: s))
        } expect: {
            try s.check(
                try isEditing(search(in: window, s: s), in: window),
                "the search focused",
                got: s.ui.focus(in: window)
            )
        }

        try await s.step("Type nothing-matches") {
            s.user.type("nothing-matches", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try search(in: window, s: s).stringValue,
                "nothing-matches",
                "the search"
            )
            let rows = s.ui.drawnRows(inListLabeled: "Commits", in: window) ?? []
            try s.check(rows.isEmpty, "no commit matching", got: names(rows))
        }

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try search(in: window, s: s).stringValue, "", "the search")
            let rows = try s.found(s.ui.drawnRows(inListLabeled: "Commits", in: window), "the log's commits")
            try ScenarioCheckFailure.requireEqual(rows.map(\.name), [commit], "the commits, unfiltered")
            try s.check(
                try isEditing(search(in: window, s: s), in: window),
                "the search still focused",
                got: s.ui.focus(in: window)
            )
        }

        try await s.step("Press Esc on the empty search") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(
                !(try isEditing(search(in: window, s: s), in: window)),
                "the search left",
                got: s.ui.focus(in: window)
            )
        }
    }

    private static func search(in window: NSWindow, s: ScenarioContext) throws -> NSTextField {
        try s.found(
            s.ui.views(in: window).lazy.compactMap { $0 as? NSTextField }.first {
                $0.placeholderAttributedString?.string == "Text or hash"
            },
            "the search “Text or hash”"
        )
    }

    /// True while the keyboard is in `field`: its field editor has it.
    private static func isEditing(_ field: NSTextField, in window: NSWindow) -> Bool {
        (window.firstResponder as? NSTextView)?.delegate === field
    }

    static func chip(_ name: String, in window: NSWindow, s: ScenarioContext) throws -> FilterChip {
        try s.ui.filterChip(name, in: window)
    }

    /// The rows of the popover of the filter `name`, as VoiceOver reads them.
    private static func options(_ name: String, in window: NSWindow, s: ScenarioContext) throws -> [AccessibleElement] {
        try s.found(s.ui.drawnRows(inListLabeled: name, in: window), "the \(name) popover")
    }

    private static func names(_ rows: [AccessibleElement]) -> String {
        rows.map { $0.value == "selected" ? "[\($0.name)]" : $0.name }.joined(separator: " | ")
    }
}
#endif
