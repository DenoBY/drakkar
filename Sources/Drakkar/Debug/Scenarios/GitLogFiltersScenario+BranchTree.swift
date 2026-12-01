#if DEBUG
import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

/// The branch tree and the Branch filter: a click only picks, a double-click adds a branch and never takes one out,
/// a folder only folds and unfolds, the popover takes a branch out; picked rows next to each other read as one block.
/// HEAD's row is picked and filtered by as a branch's.
extension GitLogFiltersScenario {
    private static let alpha = "alpha"
    private static let beta = "beta"
    private static let gamma = "gamma"
    private static let start = "Start shop"
    private static let head = "HEAD (current branch)"

    private static func subject(_ branch: String) -> String { "Add \(branch)" }

    static func branchTree(repo: URL, in window: NSWindow, s: ScenarioContext) async throws {
        try await s.prepare("Give shop the branches \(alpha), \(beta) and \(gamma), each with a commit") {
            for name in [alpha, beta, gamma] {
                _ = try await s.disk.git(["checkout", "-q", "-b", name, "main"], in: repo)
                try await s.disk.commit(subject(name), writing: ["\(name).txt": "\(name)\n"], in: repo)
            }
            _ = try await s.disk.git(["checkout", "-q", "main"], in: repo)
        }
        try await s.step("Close the Paths popover and clear the Branch and Paths filters") {
            try s.user.press(try chip("Paths", in: window, s: s))
            try s.user.press(try clearButton(of: "Branch", in: window, s: s))
            try s.user.press(try clearButton(of: "Paths", in: window, s: s))
        } expect: {
            try GitLogBranchDeleteScenario.requireFilter(nil, in: window, s: s)
            _ = try GitLogBranchDeleteScenario.treeRow(gamma, in: window, s: s)
        }
        try await doubleClicks(in: window, s: s)
        try await solidSelection(in: window, s: s)
        try await popoverAndClick(in: window, s: s)
    }

    private static func doubleClicks(in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click \(alpha) in the branch tree") {
            try s.user.press(try GitLogBranchDeleteScenario.treeRow(alpha, in: window, s: s))
        } expect: {
            try requireLog(filter: nil, picked: [alpha], branches: [alpha, beta, gamma], in: window, s: s)
        }
        try await s.step("Double-click \(alpha)") {
            try doubleClick(alpha, in: window, s: s)
        } expect: {
            try requireLog(filter: alpha, picked: [alpha], branches: [alpha], in: window, s: s)
        }
        try await s.step("Double-click \(beta)") {
            try doubleClick(beta, in: window, s: s)
        } expect: {
            try requireLog(filter: "\(alpha) +1", picked: [beta], branches: [alpha, beta], in: window, s: s)
        }
        try await s.step("Double-click \(alpha) again, already in the filter") {
            try doubleClick(alpha, in: window, s: s)
        } expect: {
            try requireLog(filter: "\(alpha) +1", picked: [alpha], branches: [alpha, beta], in: window, s: s)
        }
        try await s.step("Double-click the Local group") {
            try doubleClick("Local", in: window, s: s)
        } expect: {
            _ = try GitLogBranchDeleteScenario.treeRow(alpha, in: window, s: s)
            try requireLog(filter: "\(alpha) +1", picked: [alpha], branches: [alpha, beta], in: window, s: s)
        }
    }

    private static func solidSelection(in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("⇧-click \(gamma)") {
            let row = try GitLogBranchDeleteScenario.treeRow(gamma, in: window, s: s)
            try s.user.click(at: try UIProbe.emptySpot(of: row), modifiers: .shift, in: window)
        } expect: {
            try GitLogBranchDeleteScenario.requirePicked([alpha, beta, gamma], in: window, s: s)
            try requireCorners([alpha: .top, beta: [], gamma: .bottom], in: window, s: s)
        }
        await s.shot("solid-selection", of: window)

        try await s.step("⌘-click \(beta), out of the middle") {
            let row = try GitLogBranchDeleteScenario.treeRow(beta, in: window, s: s)
            try s.user.click(at: try UIProbe.emptySpot(of: row), modifiers: .command, in: window)
        } expect: {
            try GitLogBranchDeleteScenario.requirePicked([alpha, gamma], in: window, s: s)
            try requireCorners([alpha: .all, gamma: .all], in: window, s: s)
        }

        try await s.step("Double-click \(gamma), one of the two picked") {
            try doubleClick(gamma, in: window, s: s)
        } expect: {
            try requireLog(filter: "\(alpha) +2", picked: [gamma], branches: [alpha, beta, gamma], in: window, s: s)
            try requireCorners([gamma: .all], in: window, s: s)
        }
    }

    private static func popoverAndClick(in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click the Branch filter") {
            try s.user.press(try chip("Branch", in: window, s: s))
        } expect: {
            let rows = try s.found(s.ui.drawnRows(inListLabeled: "Branch", in: window), "the Branch popover")
            let selected = rows.filter { $0.value == "selected" }.map(\.name)
            try ScenarioCheckFailure.requireEqual(selected, [alpha, beta, gamma], "the branches on")
        }
        try await s.step("Press \(beta), one of the three on") {
            try s.user.press(try s.ui.drawnRow(beta, inListLabeled: "Branch", in: window))
        } expect: {
            try s.check(s.ui.drawnRows(inListLabeled: "Branch", in: window) == nil, "the popover closed", got: "open")
            try requireLog(filter: "\(alpha) +1", picked: [gamma], branches: [alpha, gamma], in: window, s: s)
        }
        try await s.step("Click main in the branch tree") {
            try s.user.press(try GitLogBranchDeleteScenario.treeRow("main", in: window, s: s))
        } expect: {
            try requireLog(filter: "\(alpha) +1", picked: ["main"], branches: [alpha, gamma], in: window, s: s)
        }
        try await s.step("Click \(head)") {
            try s.user.press(try GitLogBranchDeleteScenario.treeRow(head, in: window, s: s))
        } expect: {
            try requireLog(filter: "\(alpha) +1", picked: [head], branches: [alpha, gamma], in: window, s: s)
        }
        try await s.step("Clear the Branch filter") {
            try s.user.press(try clearButton(of: "Branch", in: window, s: s))
        } expect: {
            try GitLogBranchDeleteScenario.requireFilter(nil, in: window, s: s)
        }
        try await s.step("Double-click \(head): main is checked out") {
            try doubleClick(head, in: window, s: s)
        } expect: {
            try requireLog(filter: "HEAD", picked: [head], branches: [], in: window, s: s)
        }
    }

    /// Double-clicks the tree's row `name` as the window delivers it: the first click builds the rows again, so
    /// the second goes to the row now at that point.
    static func doubleClick(_ name: String, in window: NSWindow, s: ScenarioContext) throws {
        let row = try GitLogBranchDeleteScenario.treeRow(name, in: window, s: s)
        let point = try UIProbe.emptySpot(of: row)
        try s.user.click(at: point, in: window)
        let view = try s.user.viewAt(point, in: window)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try s.found(
                NSEvent.mouseEvent(
                    with: type,
                    location: point,
                    modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber,
                    context: nil,
                    eventNumber: 0,
                    clickCount: 2,
                    pressure: 1
                ),
                "a second click"
            )
            if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
        }
    }

    private static func requireLog(
        filter: String?,
        picked: Set<String>,
        branches: Set<String>,
        in window: NSWindow,
        s: ScenarioContext
    ) throws {
        try GitLogBranchDeleteScenario.requirePicked(picked, in: window, s: s)
        try requireFilterAndCommits(filter, branches: branches, in: window, s: s)
    }

    /// Fails unless the Branch chip reads `filter` and the log shows the commits of `branches` and the first one.
    private static func requireFilterAndCommits(
        _ filter: String?,
        branches: Set<String>,
        in window: NSWindow,
        s: ScenarioContext
    ) throws {
        try GitLogBranchDeleteScenario.requireFilter(filter, in: window, s: s)
        let rows = try s.found(s.ui.drawnRows(inListLabeled: "Commits", in: window), "the log's commits")
        try ScenarioCheckFailure.requireEqual(
            rows.map(\.name).sorted(),
            (branches.map(subject) + [start]).sorted(),
            "the commits"
        )
    }

    /// Fails unless the rows named round only the corners given.
    private static func requireCorners(
        _ corners: [String: CACornerMask],
        in window: NSWindow,
        s: ScenarioContext
    ) throws {
        for (name, expected) in corners {
            let row = try GitLogBranchDeleteScenario.treeRow(name, in: window, s: s)
            let shown = try s.found(row as? Surface, "the row \(name) as a surface").roundedCorners
            try s.check(shown == expected, "\(name) rounding \(expected.rawValue)", got: "\(shown.rawValue)")
        }
    }

    private static func clearButton(
        of name: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws -> ChromeButton {
        try s.found(
            UIProbe.subtree(try chip(name, in: window, s: s)).lazy.compactMap { $0 as? ChromeButton }.first,
            "the × of the \(name) filter"
        )
    }
}
#endif
