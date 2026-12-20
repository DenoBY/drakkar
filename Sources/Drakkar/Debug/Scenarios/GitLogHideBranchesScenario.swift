#if DEBUG
import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

/// Hide branches, first in the Git log's bar: a click closes the branches column and the log takes its width, the
/// button off with `Show branches`; the Branch filter still filters; a second click opens the column at the width it
/// had, the button lit with `Hide branches`, its rows across it; the Git log opened with the branches hidden
/// opens them the same.
enum GitLogHideBranchesScenario {
    private static let branch = "topic"

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/GitLogPanel.swift",
            "Sources/DrakkarState/Git/GitLogColumns.swift",
            "Sources/DrakkarUI/Git/GitLogFilterBar.swift",
            "Sources/DrakkarUI/Git/GitLogMetrics.swift",
            "Sources/DrakkarUI/Git/BranchTree.swift",
            "Sources/DrakkarState/AppStore.swift",
            "Sources/DrakkarState/App/AppPanels.swift",
            "Sources/DrakkarServices/Persistence/AppState.swift",
        ),
        summary:
            "Git log Hide branches: a click closes the branches column, the log starts at the panel's left edge, the "
            + "button reads Show branches; the Branch filter still filters the log; a second click opens the column "
            + "at its width, the button lit, Hide branches, the branch rows across it; the Git log opened with the "
            + "branches hidden opens them the same"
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
            try s.check(project.viewState.isGitLogOpen, "the Git log open", got: "closed")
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
            try s.check(s.app.store.panels.gitTreeHidden, "the choice kept for the app", got: "shown")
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
            try s.check(!s.app.store.panels.gitTreeHidden, "the choice kept for the app", got: "hidden")
            try requireTitled(in: window, s: s)
        }
        await s.shot("branches-back", of: window)

        try await s.step("Click Hide branches again") {
            try s.user.press(try toggle(in: window, s: s))
        } expect: {
            try s.check(s.app.store.panels.gitTreeHidden, "the branches hidden", got: "shown")
            let column = s.ui.views(in: window).lazy.compactMap { $0 as? BranchTree }.first?.enclosingScrollView
            try s.check(column == nil, "the branches column closed", got: "\(column?.frame ?? .zero)")
        }

        try await s.step("Press ⌘9 to close the Git log") {
            try s.user.press("9", .command, in: window)
        } expect: {
            try s.check(!project.viewState.isGitLogOpen, "the Git log closed", got: "open")
        }

        try await s.step("Press ⌘9 to open it with the branches hidden") {
            try s.user.press("9", .command, in: window)
        } expect: {
            try s.check(project.viewState.isGitLogOpen, "the Git log open", got: "closed")
            let button = try toggle(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(button.toolTip, "Show branches", "the tooltip")
            let column = s.ui.views(in: window).lazy.compactMap { $0 as? BranchTree }.first?.enclosingScrollView
            try s.check(column == nil, "the branches column closed", got: "\(column?.frame ?? .zero)")
        }

        try await s.step("Click Show branches in the Git log opened hidden") {
            try s.user.press(try toggle(in: window, s: s))
        } expect: {
            let column = try treeColumn(in: window, s: s)
            try s.check(
                !column.isHidden && abs(column.frame.width - width) < 1,
                "the branches column at \(width)",
                got: "\(column.isHidden ? "hidden" : "shown") \(column.frame)"
            )
            try requireTitled(in: window, s: s)
        }
        await s.shot("branches-opened-hidden", of: window)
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

    /// Fails unless the branch rows run across the column, one inset in from each side, and the title of main
    /// shows whole.
    private static func requireTitled(in window: NSWindow, s: ScenarioContext) throws {
        let column = try s.found(try treeColumn(in: window, s: s) as? NSScrollView, "the branches column")
        let row = try GitLogBranchDeleteScenario.treeRow("main", in: window, s: s)
        try s.check(
            abs(row.frame.minX + row.frame.maxX - column.contentSize.width) < 1,
            "the row of main across the column \(column.contentSize.width) wide",
            got: "\(row.frame)"
        )
        let title = try s.found(
            row.subviews.lazy.compactMap { $0 as? NSTextField }.first { $0.stringValue == "main" },
            "the title of main"
        )
        try UIProbe.requireWhole(title, "the title of main in the branch tree")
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
