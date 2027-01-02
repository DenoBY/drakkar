#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

enum ReviewSwapScenario {
    static let feature = "feature/export-csv"
    static let app = "bookmarks/app.py"
    static let export = "bookmarks/export.py"
    static let test = "tests/test_export.py"
    static let readOnly = "Read only: the folder is on main"

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Review/ReviewStore+Compare.swift",
            "Sources/DrakkarState/Review/ReviewChanges+Load.swift",
            "Sources/DrakkarState/Review/ReviewFinishLine.swift",
            "Sources/DrakkarUI/Review/ReviewAheadHint.swift",
            "Sources/DrakkarUI/Review/ReviewParts.swift",
            "Sources/DrakkarUI/Review/ReviewPanelView.swift",
            "Sources/DrakkarUI/Review/ReviewFooter.swift",
            "Sources/DrakkarUI/Review/ReviewTreeMenu.swift",
        ).adding(Scenarios.hostGit),
        summary:
            "On main, \(feature) picked in the list of the compare switch: the panel says the branch is 3 commits ahead; "
            + "Show its changes lists the branch's files read-only, main still checked out; ⇄ brings main's side back"
    ) { s in
        let repo = try await s.prepare("Make shop on main, pushed, with \(feature) three commits ahead") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add the shop", writing: [app: "rows = 1\n"], in: repo)
            _ = try await s.disk.addOrigin("shop.git", to: repo)
            _ = try await s.disk.git(["switch", "-q", "-c", feature], in: repo)
            try await s.disk.commit("Read the rows", writing: [app: "rows = 2\n"], in: repo)
            try await s.disk.commit("Export them", writing: [export: "import csv\n"], in: repo)
            try await s.disk.commit("Test the export", writing: [test: "assert True\n"], in: repo)
            _ = try await s.disk.git(["switch", "-q", "main"], in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        try await pickFeature(window: window, s: s)
        try await showItsChanges(repo: repo, window: window, s: s)
        try await readsOnly(window: window, s: s)
        try await swapBack(repo: repo, window: window, s: s)
    }

    private static func pickFeature(window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Press ⌘4 (Review)") {
            try s.user.openReview(in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try s.ui.compareText(in: window),
                "main ⇄ origin/main",
                "the sides"
            )
        }
        try await s.step("Click main ⇄ origin/main") {
            try compareSwitch(in: window, s: s).pressBase()
        } expect: {
            _ = try s.ui.label("main has no changes against origin/main.", in: window)
        }
        try await s.step("Click it again") {
            try compareSwitch(in: window, s: s).pressBase()
        } expect: {
            _ = try s.ui.menuItem(feature, in: window)
        }
        try await s.step("Click \(feature)") {
            try s.user.press(try s.ui.menuItem(feature, in: window))
        } expect: {
            try requireNothingNew(in: window, s: s)
        }
        await s.shot("nothing-new", of: window)
    }

    private static func showItsChanges(repo: URL, window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click Show its changes") {
            try s.user.press(try s.ui.button("Show its changes", in: window))
        } expect: {
            for file in [app, export, test] { _ = try s.ui.changedFileRow(file, in: window) }
            try ScenarioCheckFailure.requireEqual(
                try s.ui.compareText(in: window),
                "\(feature) ⇄ main",
                "the sides"
            )
            _ = try s.ui.label("+3 −1", in: window)
            _ = try s.ui.label(readOnly, in: window)
            try ScenarioCheckFailure.requireEqual(
                try await s.disk.currentBranch(of: repo),
                "main",
                "the branch of the folder"
            )
        }
        await s.shot("its-changes", of: window)
    }

    private static func readsOnly(window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click \(app) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(app, in: window))
        } expect: {
            let diff = try s.ui.diffView(in: window)
            try s.check(!diff.rollsBackBlocks, "no ↶ in the diff", got: "↶")
            let added = diff.document?.diff.hunks.flatMap(\.lines).filter { $0.kind == .added }.map(\.text)
            try ScenarioCheckFailure.requireEqual(added, ["rows = 2"], "the added line")
        }
        try await s.step("Right-click \(app)") {
            try s.user.rightClick(at: try UIProbe.spot(of: try s.ui.changedFileRow(app, in: window)), in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                s.ui.menuTitles(in: window),
                ["Copy path", "Copy @path for agent"],
                "the menu"
            )
        }
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(s.ui.menuTitles(in: window).isEmpty, "the menu closed", got: "open")
        }
    }

    private static func swapBack(repo: URL, window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click ⇄") {
            try s.user.press(try swapButton(showing: "main", in: window, s: s))
        } expect: {
            try requireNothingNew(in: window, s: s)
            try s.check(s.ui.labels(readOnly, in: window).isEmpty, "no last line", got: readOnly)
            try ScenarioCheckFailure.requireEqual(
                try await s.disk.currentBranch(of: repo),
                "main",
                "the branch of the folder"
            )
        }
        await s.shot("back-on-main", of: window)
    }

    private static func requireNothingNew(in window: NSWindow, s: ScenarioContext) throws {
        _ = try s.ui.label("main has nothing new.", in: window)
        _ = try s.ui.label("\(feature) is 3 commits ahead.", in: window)
        _ = try s.ui.button("Show its changes", in: window)
        try ScenarioCheckFailure.requireEqual(try s.ui.compareText(in: window), "main ⇄ \(feature)", "the sides")
    }

    static func swapButton(showing branch: String, in window: NSWindow, s: ScenarioContext) throws -> ChromeButton {
        let swap = UIProbe.subtree(try compareSwitch(in: window, s: s)).compactMap { $0 as? ChromeButton }.first {
            $0.accessibilityLabel() == "Show the changes of \(branch)"
        }
        return try s.found(swap, "⇄ to \(branch) in the compare switch")
    }

    static func compareSwitch(in window: NSWindow, s: ScenarioContext) throws -> ReviewCompareSwitch {
        try s.found(
            s.ui.views(in: window).compactMap { $0 as? ReviewCompareSwitch }.first(where: UIProbe.isOnScreen),
            "the compare switch"
        )
    }
}
#endif
