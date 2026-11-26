#if DEBUG
import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

/// Hide branches, first in the Git log's bar: a click closes the branches column and the log takes its width, the
/// button off with `Show branches`; the Branch filter still filters; a second click opens the column at the width it
/// had, the button lit with `Hide branches`.
enum GitLogHideBranchesScenario {
    private static let branch = "topic"

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/GitLogPanel.swift",
            "Sources/DrakkarState/AppStore.swift",
            "Sources/DrakkarServices/Persistence/AppState.swift",
        ),
        summary:
            "Git log Hide branches: a click closes the branches column, the log starts at the panel's left edge, the "
            + "button reads Show branches; the Branch filter still filters the log; a second click opens the column "
            + "at its width, the button lit, Hide branches"
    ) { s in
        let repo = try await s.prepare("Make the repository shop with the branch \(branch) one commit ahead") {
            let repo = try await s.disk.makeGitRepository("shop")
            _ = try await s.disk.git(["checkout", "-q", "-b", branch], in: repo)
            try await s.disk.commit("Add the topic", writing: ["topic.txt": "topic\n"], in: repo)
            _ = try await s.disk.git(["checkout", "-q", "main"], in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        var width: CGFloat = 0

        try await s.step("Press ⌘9 (Git Log)") {
            try s.user.press("9", .command, in: window)
        } expect: {
            try s.check(project.isGitLogOpen, "the Git log open", got: "closed")
            let button = try toggle(in: window, s: s)
            try UIProbe.requireWhole(button, "Hide branches")
            try ScenarioCheckFailure.requireEqual(button.toolTip, "Hide branches", "the tooltip")
            try s.check(button.isOn, "the button lit while the branches show", got: "off")
            let column = try treeColumn(in: window, s: s)
            try s.check(!column.isHidden && column.frame.width > 100, "the branches column", got: "\(column.frame)")
            try s.check(
                try togglesFirst(in: window, s: s),
                "Hide branches first in the bar, before the search",
                got: "after it"
            )
            width = column.frame.width
        }
        await s.shot("branches-shown", of: window)

        try await s.step("Click Hide branches") {
            try s.user.press(try toggle(in: window, s: s))
        } expect: {
            // Closed, the column is off screen: no branch tree among the views shown.
            let column = s.ui.views(in: window).lazy.compactMap { $0 as? BranchTree }.first?.enclosingScrollView
            try s.check(column == nil, "the branches column closed", got: "\(column?.frame ?? .zero)")
            let log = try logColumn(in: window, s: s)
            try s.check(log.frame.minX < 1, "the log from the panel's left edge", got: "\(log.frame)")
            let button = try toggle(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(button.toolTip, "Show branches", "the tooltip")
            try s.check(!button.isOn, "the button off", got: "lit")
            try s.check(s.app.store.gitTreeHidden, "the choice kept for the app", got: "shown")
        }
        await s.shot("branches-hidden", of: window)

        try await s.step("Click the Branch filter") {
            try s.user.press(try s.ui.filterChip("Branch", in: window))
        } expect: {
            _ = try s.ui.drawnRow(branch, inListLabeled: "Branch", in: window)
        }

        try await s.step("Press \(branch)") {
            try s.user.press(try s.ui.drawnRow(branch, inListLabeled: "Branch", in: window))
        } expect: {
            _ = try s.ui.label(branch, in: window, inside: try s.ui.filterChip("Branch", in: window))
            let rows = try s.found(s.ui.drawnRows(inListLabeled: "Commits", in: window), "the log's commits")
            try s.check(rows.first?.name == "Add the topic", "the log of \(branch)", got: rows.map(\.name).description)
        }

        try await s.step("Click Show branches") {
            try s.user.press(try toggle(in: window, s: s))
        } expect: {
            let column = try treeColumn(in: window, s: s)
            try s.check(
                !column.isHidden && abs(column.frame.width - width) < 1,
                "the branches column back at \(width)",
                got: "\(column.isHidden ? "hidden" : "shown") \(column.frame)"
            )
            let button = try toggle(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(button.toolTip, "Hide branches", "the tooltip")
            try s.check(button.isOn, "the button lit", got: "off")
            try s.check(!s.app.store.gitTreeHidden, "the choice kept for the app", got: "hidden")
        }
        await s.shot("branches-back", of: window)
    }

    /// Hide branches or Show branches in the Git log's bar.
    private static func toggle(in window: NSWindow, s: ScenarioContext) throws -> ChromeButton {
        try s.found(
            s.ui.views(in: window).lazy.compactMap { $0 as? ChromeButton }
                .first { ["Hide branches", "Show branches"].contains($0.accessibilityLabel()) },
            "the Hide branches button"
        )
    }

    /// The scroll view of the branches column.
    private static func treeColumn(in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let tree = try s.found(s.ui.views(in: window).lazy.compactMap { $0 as? BranchTree }.first, "the branch tree")
        return try s.found(tree.enclosingScrollView, "the branches column")
    }

    /// The bar over the log: the parent of the search, framed in the panel.
    private static func logColumn(in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let button = try toggle(in: window, s: s)
        return try s.found(button.superview, "the log's bar")
    }

    /// Whether Hide branches stands left of the search in the bar.
    private static func togglesFirst(in window: NSWindow, s: ScenarioContext) throws -> Bool {
        let button = try toggle(in: window, s: s)
        let bar = try logColumn(in: window, s: s)
        let others = bar.subviews.filter { $0 !== button && !$0.isHidden && $0.frame.width > 0 }
        return others.allSatisfy { $0.frame.minX >= button.frame.maxX }
    }
}
#endif
