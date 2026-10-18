import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The branch menu of the title bar: New branch… makes `feature/x` without switching, the branch's
/// `›` menu checks it out, and the same way leads back to main.
enum BranchSwitchScenario {
    static let branch = "feature/x"

    static let scenario = Scenario(
        summary: "Branch menu: New branch… feature/x, Checkout… feature/x from its › menu, then back to main"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeGitRepository("shop")
        }
        let window = try await s.openProject(repo)

        try await s.step("Click the branch in the title bar") {
            try s.user.press(try s.ui.titleBranch(in: window).button)
        } expect: {
            try ScenarioCheckFailure.requireEqual(try s.ui.titleBranch(in: window).text, "main", "the title bar")
            _ = try s.ui.menuItem("New branch…", in: window)
            _ = try s.ui.menuItem("Checkout tag or revision…", in: window)
        }
        await s.shot("branch-menu", of: window)

        try await s.step("Click New branch…") {
            try s.user.press(try s.ui.menuItem("New branch…", in: window))
        } expect: {
            _ = try s.ui.requireDialog("New branch", in: window)
            try s.check(window.firstResponder is NSTextView, "the name field focused", got: "\(focus(in: window))")
        }

        try await s.step("Type \(branch) and untick Checkout branch") {
            s.user.type(branch, in: window)
            let dialog = try s.ui.requireDialog("New branch", in: window)
            try s.user.press(try s.ui.checkbox("Checkout branch", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("New branch", in: window)
            let field = try s.found(window.firstResponder as? NSTextView, "the name field focused")
            try ScenarioCheckFailure.requireEqual(field.string, branch, "the name field")
            let checkout = try s.ui.checkbox("Checkout branch", in: window, inside: dialog)
            try s.check(!checkout.isOn, "Checkout branch unticked", got: "ticked")
            try s.check(
                try s.ui.button("Create", in: window, inside: dialog).isEnabled,
                "Create enabled",
                got: "disabled"
            )
        }

        try await s.step("Click Create") {
            let dialog = try s.ui.requireDialog("New branch", in: window)
            try s.user.press(try s.ui.button("Create", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("New branch", in: window) == nil, "the dialog closed", got: "still open")
            let branches = try await s.disk.branches(of: repo)
            try s.check(branches.contains(branch), "a \(branch) branch", got: branches.joined(separator: ", "))
            try ScenarioCheckFailure.requireEqual(try await s.disk.currentBranch(of: repo), "main", "git's branch")
            try ScenarioCheckFailure.requireEqual(try s.ui.titleBranch(in: window).text, "main", "the title bar")
        }

        try await checkOut(branch, row: "x", repo: repo, window: window, s: s)
        await s.shot("on-feature-x", of: window)
        try await checkOut("main", row: "main", repo: repo, window: window, s: s)
    }

    /// Checks out `branch` as the user does it: the branch menu, the branch's row (`row`, its name in its
    /// folder), Checkout… in its `›` menu, Checkout in the window.
    private static func checkOut(
        _ branch: String,
        row: String,
        repo: URL,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Click the branch in the title bar") {
            try s.user.press(try s.ui.titleBranch(in: window).button)
        } expect: {
            _ = try s.ui.menuItem(row, in: window)
        }

        try await s.step("Click \(branch) in the branch menu") {
            try s.user.press(try s.ui.menuItem(row, in: window))
        } expect: {
            let checkout = try s.ui.menuItem("Checkout…", in: window)
            try s.check(checkout.isAccessibilityEnabled(), "Checkout… enabled", got: "disabled")
            _ = try s.ui.menuItem("New branch from \(branch)…", in: window)
        }

        try await s.step("Click Checkout…") {
            try s.user.press(try s.ui.menuItem("Checkout…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Checkout tag or revision", in: window)
            let checkout = try s.ui.button("Checkout", in: window, inside: dialog)
            try s.check(checkout.isEnabled, "Checkout enabled", got: "disabled")
            // Its hint is the command it runs: the branch picked.
            try ScenarioCheckFailure.requireEqual(checkout.toolTip, "git checkout \(branch)", "Checkout's hint")
        }

        try await s.step("Click Checkout") {
            let dialog = try s.ui.requireDialog("Checkout tag or revision", in: window)
            try s.user.press(try s.ui.button("Checkout", in: window, inside: dialog))
        } expect: {
            try s.check(
                s.ui.dialog("Checkout tag or revision", in: window) == nil,
                "the dialog closed",
                got: "still open"
            )
            try ScenarioCheckFailure.requireEqual(try await s.disk.currentBranch(of: repo), branch, "git's branch")
            let project = try s.ui.project(at: repo)
            try ScenarioCheckFailure.requireEqual(project.main.branch, branch, "the branch of the main checkout")
            try ScenarioCheckFailure.requireEqual(try s.ui.titleBranch(in: window).text, branch, "the title bar")
        }
    }

    private static func focus(in window: NSWindow) -> String {
        window.firstResponder.map { String(describing: type(of: $0)) } ?? "nothing"
    }
}
