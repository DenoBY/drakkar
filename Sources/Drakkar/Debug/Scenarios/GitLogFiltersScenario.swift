import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

/// The filters of the Git log: the Branch popover lists the branches, typing narrows them and a press picks
/// one; the Paths popover checks a file and stays open.
enum GitLogFiltersScenario {
    static let branch = "topic"
    static let file = "README.md"

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/GitLogFilters.swift",
            "Sources/DrakkarUI/Git/GitLogPanel.swift",
            "Sources/DrakkarUI/Components/DrawnList.swift",
            "Sources/DrakkarUI/Components/DrawnRowElement.swift",
            "Sources/DrakkarUI/Components/TextStamp.swift",
            "Sources/DrakkarState/Git/GitLogStore.swift",
        ),
        summary: "Git log filters: Branch lists, narrows and picks a branch; Paths checks a file and stays open"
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
            try s.check(project.isGitLogOpen, "the Git log open", got: "closed")
            _ = try chip("Branch", in: window, s: s)
        }

        try await s.step("Click the Branch filter") {
            try s.user.press(try chip("Branch", in: window, s: s))
        } expect: {
            let rows = try options("Branch", in: window, s: s)
            try ScenarioCheckFailure.requireEqual(rows.map(\.name), ["All branches", "main", branch], "the branches")
            try s.check(rows.first?.isSelected == true, "All branches selected", got: names(rows))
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
    }

    private static func chip(_ name: String, in window: NSWindow, s: ScenarioContext) throws -> FilterChip {
        try s.found(
            s.ui.views(in: window).lazy.compactMap { $0 as? FilterChip }.first { $0.name == name },
            "the \(name) filter"
        )
    }

    /// The rows of the popover of the filter `name`, as VoiceOver reads them.
    private static func options(_ name: String, in window: NSWindow, s: ScenarioContext) throws -> [AccessibleElement] {
        try s.found(s.ui.drawnRows(inListLabeled: name, in: window), "the \(name) popover")
    }

    private static func names(_ rows: [AccessibleElement]) -> String {
        rows.map { $0.isSelected ? "[\($0.name)]" : $0.name }.joined(separator: " | ")
    }
}
