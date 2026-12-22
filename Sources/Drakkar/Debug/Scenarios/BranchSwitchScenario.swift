#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The branch menu of the title bar: New branch… makes `feature/x` without switching; a click on the
/// branch opens its `›` submenu on the branch menu's right while the branch menu stays open, and Checkout
/// there closes both and switches at once, with no window; the same way leads back to main, while it runs
/// Checkout, Rebase and Merge of feature/x are off, and on again the moment it ends; main then leaves the favourites.
enum BranchSwitchScenario {
    static let branch = "feature/x"

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Git/",
            "Sources/DrakkarUI/Git/GitFeature.swift",
            "Sources/DrakkarUI/Git/NewBranchDialog.swift",
            "Sources/DrakkarUI/Git/CheckoutDialog.swift",
            "Sources/DrakkarUI/Git/GitViews.swift",
            "Sources/DrakkarUI/Git/GitIcon.swift",
            "Sources/DrakkarUI/Components/PopupMenu.swift",
            "Sources/DrakkarUI/Components/MenuItem.swift",
            "Sources/DrakkarUI/Components/MenuOutline.swift",
            "Sources/DrakkarUI/Components/MenuParts.swift",
            "Sources/DrakkarUI/Components/MenuRowView.swift",
            "Sources/DrakkarUI/Components/MenuSearchRow.swift",
            "Sources/DrakkarUI/Components/SubmenuPanel.swift",
            "Sources/DrakkarUI/Components/Dialog.swift",
            "Sources/DrakkarUI/Window/BranchMenuRefresh.swift",
            "Sources/DrakkarState/Git/NewBranchStore.swift",
            "Sources/DrakkarState/Git/CheckoutStore.swift",
            "Sources/DrakkarState/Git/GitScreenServices.swift",
            "Sources/DrakkarState/Git/PushStore.swift",
            "Sources/DrakkarState/Git/UpstreamText.swift",
            "Sources/DrakkarState/Project/Git/ProjectGitState.swift",
            "Sources/DrakkarState/Project/Git/ProjectGitState+Favourites.swift",
        ).adding(Scenarios.notices, Scenarios.hostGit),
        summary:
            "Branch menu: New branch… feature/x, Checkout feature/x from its › submenu, back to main with "
            + "feature/x's actions off while it runs and on right after, unstar main"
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
            try s.check(window.firstResponder is NSTextView, "the name field focused", got: "\(s.ui.focus(in: window))")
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

        try await checkOut(branch, row: "x", favourite: true, repo: repo, window: window, s: s)
        await s.shot("on-feature-x", of: window)
        try await s.prepare("shop's post-checkout hook waits until the scenario lets it go") {
            try await s.disk.holdHook("post-checkout", in: repo)
        }
        try await checkOut("main", row: "main", isHeld: true, repo: repo, window: window, s: s)
        try await unstarMain(repo: repo, window: window, s: s)
    }

    /// Takes main, the current branch, out of the favourites from its `›` submenu: the branch menu stays
    /// open, and Local unfolds with main tagged as the current branch and `feature/x` starred.
    private static func unstarMain(repo: URL, window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click the branch in the title bar") {
            try s.user.press(try s.ui.titleBranch(in: window).button)
        } expect: {
            _ = try s.ui.menuItem("main", in: window)
        }
        try await s.step("Click main in the branch menu") {
            try s.user.press(try s.ui.menuItem("main", in: window))
        } expect: {
            // The current branch has nothing to check out.
            let checkout = try s.ui.menuItem("Checkout", in: window)
            try s.check(!checkout.isAccessibilityEnabled(), "Checkout disabled", got: "enabled")
            _ = try s.ui.menuItem("Remove from favourites", in: window)
        }
        try await s.step("Click Remove from favourites") {
            try s.user.press(try s.ui.menuItem("Remove from favourites", in: window))
        } expect: {
            let menus = openMenus(in: window, s: s)
            try s.check(menus == 1, "the branch menu alone", got: "\(menus) menus")
            let unstarred = try s.ui.project(at: repo).gitState.branchFavourites.unstarred
            try s.check(
                unstarred.contains { $0.hasSuffix("/main") },
                "main out of the favourites",
                got: unstarred.sorted().joined(separator: ", ")
            )
        }
        try await s.step("Click Local in the branch menu") {
            try s.user.press(try s.ui.menuItem("Local", in: window))
        } expect: {
            // The open menu keeps its order while stars change: both still lead Local, as favourites did on opening.
            let titles = s.ui.menuItems(in: window).compactMap { $0.accessibilityLabel() }
            let local = try s.found(
                titles.firstIndex(of: "Local"),
                "Local in the menu",
                got: titles.joined(separator: " | ")
            )
            try ScenarioCheckFailure.requireEqual(
                Array(titles[local...]),
                ["Local", "main", branch],
                "the rows of Local"
            )
        }
        await s.shot("branch-menu-main-unstarred", of: window)
    }

    /// Checks out `branch` as the user does it: the branch menu, the branch's row (`row`, its name in its
    /// folder), Checkout in its `›` submenu; no Checkout tag or revision window opens on the way.
    /// `favourite` stars the branch from the submenu first; otherwise Esc closes the submenu once on the way.
    /// `isHeld`: a hook holds the checkout, and the other branch's actions are off until it ends.
    private static func checkOut(
        _ branch: String,
        row: String,
        favourite: Bool = false,
        isHeld: Bool = false,
        repo: URL,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Click the branch in the title bar") {
            try s.user.press(try s.ui.titleBranch(in: window).button)
        } expect: {
            _ = try s.ui.menuItem(row, in: window)
        }
        if favourite { try await unfoldLocal(window: window, s: s) }

        try await openActions(
            of: branch,
            row: row,
            star: favourite ? "Add to favourites" : nil,
            window: window,
            s: s,
            shot: favourite ? "branch-actions" : nil
        )
        if favourite {
            try await s.step("Click Add to favourites") {
                try s.user.press(try s.ui.menuItem("Add to favourites", in: window))
            } expect: {
                // Only the submenu closes: the branch menu stays, so stars can be set one after another.
                let menus = openMenus(in: window, s: s)
                try s.check(menus == 1, "the branch menu alone", got: "\(menus) menus")
                _ = try s.ui.menuItem(row, in: window)
                let project = try s.ui.project(at: repo)
                let starred = project.gitState.branchFavourites.starred
                try s.check(
                    starred.contains { $0.hasSuffix("/\(branch)") },
                    "\(branch) a favourite",
                    got: starred.sorted().joined(separator: ", ")
                )
            }
            try await openActions(of: branch, row: row, star: "Remove from favourites", window: window, s: s)
            try await s.step("Click main in the branch menu") {
                try s.user.press(try s.ui.menuItem("main", in: window))
            } expect: {
                // A click on another branch moves the submenu to it; resting the pointer there does not.
                let menus = openMenus(in: window, s: s)
                try s.check(menus == 2, "the branch menu and its submenu", got: "\(menus) menus")
                _ = try s.ui.menuItem("New branch from main…", in: window)
                try s.check(
                    (try? s.ui.menuItem("New branch from \(branch)…", in: window)) == nil,
                    "the submenu of \(branch) closed",
                    got: "still open"
                )
            }
            try await openActions(of: branch, row: row, star: "Remove from favourites", window: window, s: s)
        } else {
            try await s.step("Press Esc") {
                s.user.pressInFocus("\u{1b}", [], in: window)
            } expect: {
                // Esc closes only the submenu; the branch menu stays with its row.
                let menus = openMenus(in: window, s: s)
                try s.check(menus == 1, "the branch menu alone", got: "\(menus) menus")
                _ = try s.ui.menuItem(row, in: window)
            }
            try await openActions(of: branch, row: row, star: nil, window: window, s: s)
        }

        // A held checkout's notice was seen on the way.
        var sawNotice = isHeld
        if isHeld { try await heldCheckout(to: branch, repo: repo, window: window, s: s) }
        try await s.step(isHeld ? "Wait for the checkout" : "Click Checkout") {
            if !isHeld { try s.user.press(try s.ui.menuItem("Checkout", in: window)) }
        } expect: {
            let menus = openMenus(in: window, s: s)
            try s.check(menus == 0, "both menus closed", got: "\(menus) open")
            if !s.ui.labels("Switched to \(branch)", in: window).isEmpty { sawNotice = true }
            try s.check(
                s.ui.dialog("Checkout tag or revision", in: window) == nil,
                "no Checkout tag or revision window",
                got: "it opened"
            )
            try ScenarioCheckFailure.requireEqual(try await s.disk.currentBranch(of: repo), branch, "git's branch")
            let project = try s.ui.project(at: repo)
            try ScenarioCheckFailure.requireEqual(project.main.branch, branch, "the branch of the main checkout")
            try ScenarioCheckFailure.requireEqual(try s.ui.titleBranch(in: window).text, branch, "the title bar")
            try s.check(sawNotice, "the notice “Switched to \(branch)”", got: "none yet")
        }
    }

    /// Clicks Checkout of `branch` while a hook holds git: Checkout, Rebase and Merge of the other branch are off; once
    /// the hook lets go, they are on again as soon as the notice tells the checkout.
    private static func heldCheckout(to branch: String, repo: URL, window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click Checkout") {
            try s.user.press(try s.ui.menuItem("Checkout", in: window))
        } expect: {
            let menus = openMenus(in: window, s: s)
            try s.check(menus == 0, "both menus closed", got: "\(menus) open")
            try ScenarioCheckFailure.requireEqual(try await s.disk.currentBranch(of: repo), branch, "git's branch")
            try ScenarioCheckFailure.requireEqual(try s.ui.titleBranch(in: window).text, branch, "the title bar")
            try s.check(s.ui.labels("Switched to \(branch)", in: window).isEmpty, "no notice yet", got: "told")
        }
        try await otherBranchActions(on: false, window: window, s: s)
        try await s.prepare("The post-checkout hook lets go") {
            try await s.disk.openGate(of: repo)
        }
        // The checkout lets go of the Git actions before its notice, not after the log reads again.
        try await otherBranchActions(on: true, after: "Switched to \(branch)", window: window, s: s)
    }

    /// Opens the actions of feature/x from the branch menu on main, as soon as `notice` shows when given: Checkout,
    /// Rebase and Merge are `on` or off; Esc twice closes the menus.
    private static func otherBranchActions(
        on: Bool,
        after notice: String? = nil,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let click = "Click the branch in the title bar"
        try await s.step(notice.map { "\(click) as soon as the notice “\($0)” shows" } ?? click) {
            if let notice { try await s.whenShown(notice, in: window) }
            try s.user.press(try s.ui.titleBranch(in: window).button)
        } expect: {
            _ = try s.ui.menuItem("x", in: window)
        }
        try await s.step("Click \(branch) in the branch menu") {
            try s.user.press(try s.ui.menuItem("x", in: window))
        } expect: {
            for title in ["Checkout", "Rebase 'main' onto '\(branch)'", "Merge '\(branch)' into 'main'"] {
                let item = try s.ui.menuItem(title, in: window)
                let isOn = item.isAccessibilityEnabled()
                try s.check(isOn == on, "\(title) \(on ? "on" : "off")", got: isOn ? "on" : "off")
            }
        }
        try await s.step("Press Esc twice") {
            s.user.pressInFocus("\u{1b}", [], in: window)
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            let menus = openMenus(in: window, s: s)
            try s.check(menus == 0, "the menus closed", got: "\(menus) open")
        }
    }

    /// Clicks Local in the open branch menu: it unfolds, main (a favourite) first, then its `feature` folder
    /// still folded, as every folder of Local and Remote starts; Local stays lit under the lit current branch,
    /// the two as one shape.
    private static func unfoldLocal(window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click Local in the branch menu") {
            try s.user.press(try s.ui.menuItem("Local", in: window))
        } expect: {
            let titles = s.ui.menuItems(in: window).compactMap { $0.accessibilityLabel() }
            let local = try s.found(
                titles.firstIndex(of: "Local"),
                "Local in the menu",
                got: titles.joined(separator: " | ")
            )
            try ScenarioCheckFailure.requireEqual(
                Array(titles[max(0, local - 1)...]),
                ["main", "Local", "main", "feature"],
                "the rows from Recent's last on"
            )
        }
        await s.shot("branch-menu-local", of: window)
    }

    /// Clicks the branch's row in the open branch menu: its actions open as a submenu in a window of their
    /// own beside the branch menu, which stays open, the submenu's header level with the row. `star` is the
    /// favourites item the submenu should show, when it matters; `shot` names a picture of the submenu's window.
    private static func openActions(
        of branch: String,
        row: String,
        star: String?,
        window: NSWindow,
        s: ScenarioContext,
        shot: String? = nil
    ) async throws {
        try await s.step("Click \(branch) in the branch menu") {
            try s.user.press(try s.ui.menuItem(row, in: window))
        } expect: {
            let checkout = try s.ui.menuItem("Checkout", in: window)
            try s.check(checkout.isAccessibilityEnabled(), "Checkout enabled", got: "disabled")
            _ = try s.ui.menuItem("New branch from \(branch)…", in: window)
            if let star { _ = try s.ui.menuItem(star, in: window) }
            let menus = openMenus(in: window, s: s)
            try s.check(menus == 2, "the branch menu and its submenu", got: "\(menus) menus")
            _ = try s.ui.menuItem("New branch…", in: window)
            let submenu = try s.found(checkout.window, "the submenu's window")
            try s.check(submenu !== window && submenu.parent === window, "a child window", got: "\(submenu)")
            let branchRow = try screenFrame(of: try s.ui.menuItem(row, in: window), s: s)
            let actions = submenu.frame
            try s.check(
                actions.minX >= branchRow.maxX || actions.maxX <= branchRow.minX,
                "the submenu beside the branch menu",
                got: "\(actions) over the row \(branchRow)"
            )
            // Its padding above the header; one that reached the screen's bottom moved up instead.
            let level = abs(actions.maxY - DesignTokens.Space.s6 - branchRow.maxY) < 1
            let movedUp = actions.minY <= (submenu.screen?.visibleFrame.minY ?? 0) + 1
            try s.check(
                level || movedUp,
                "the submenu's header level with the row",
                got: "\(actions), row \(branchRow)"
            )
        }
        if let shot {
            // `shot` of the main window leaves the submenu out: it has a window of its own.
            await s.shot("\(shot)-menu", of: window)
            await s.shot(shot, of: try s.ui.menuItem("Checkout", in: window).window)
        }
    }

    /// The frame of `view` on screen.
    private static func screenFrame(of view: NSView, s: ScenarioContext) throws -> NSRect {
        let window = try s.found(view.window, "a window for \(view)")
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }

    /// How many pop-up menus are open in `window`.
    private static func openMenus(in window: NSWindow, s: ScenarioContext) -> Int {
        s.ui.views(in: window).count { $0 is PopupMenu }
    }
}
#endif
