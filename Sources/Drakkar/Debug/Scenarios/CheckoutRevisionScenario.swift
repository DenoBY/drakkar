import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

/// Checkout tag or revision… from the branch menu: the window lists the tag and the recent commits; a
/// press on a commit selects it, typing narrows the matches to the tag, and Checkout leaves HEAD detached
/// at the tag.
enum CheckoutRevisionScenario {
    static let tag = "release-1"
    static let title = "Checkout tag or revision"

    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Git/CheckoutDialog.swift",
            "Sources/DrakkarUI/Components/DrawnList.swift",
            "Sources/DrakkarUI/Components/DrawnRowElement.swift",
            "Sources/DrakkarUI/Components/TextStamp.swift",
            "Sources/DrakkarState/Git/CheckoutStore.swift",
        ),
        summary: "Checkout tag or revision…: press a commit, type the tag, Checkout leaves HEAD at the tag"
    ) { s in
        let (repo, head) = try await s.prepare("Make the repository shop with the tag \(tag) and one commit after it") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.git(["tag", tag], in: repo)
            try await s.disk.commit("Add the receipt", writing: ["receipt.txt": "receipt\n"], in: repo)
            // The window names a commit by the first seven letters of its hash.
            let head = try await s.disk.git(["rev-parse", "HEAD"], in: repo)
            return (repo, String(head.prefix(7)))
        }
        let window = try await s.openProject(repo)

        try await s.step("Click the branch in the title bar") {
            try s.user.press(try s.ui.titleBranch(in: window).button)
        } expect: {
            _ = try s.ui.menuItem("Checkout tag or revision…", in: window)
        }

        try await s.step("Click Checkout tag or revision…") {
            try s.user.press(try s.ui.menuItem("Checkout tag or revision…", in: window))
        } expect: {
            _ = try s.ui.requireDialog(title, in: window)
            try s.check(window.firstResponder is NSTextView, "the field focused", got: "\(s.ui.focus(in: window))")
            let rows = try s.ui.checkoutRows(in: window)
            try s.check(rows.map(\.name).starts(with: [tag, head]), "\(tag), then \(head)", got: names(rows))
            try s.check(rows.first?.isSelected == true, "\(tag) selected", got: names(rows))
        }
        await s.shot("checkout-window", of: window)

        try await s.step("Press the commit \(head)") {
            try s.user.press(try s.ui.checkoutRow(head, in: window))
        } expect: {
            try s.check(try s.ui.checkoutRow(head, in: window).isSelected, "\(head) selected", got: "not selected")
            let note = "Detached HEAD at \(head). To keep commits made there, use New branch…."
            try s.check(s.ui.showsText(note, in: window), "the note on \(head)", got: "another note")
        }

        try await s.step("Type release") {
            s.user.type("release", in: window)
        } expect: {
            let rows = try s.ui.checkoutRows(in: window)
            try ScenarioCheckFailure.requireEqual(rows.map(\.name), [tag], "the matches")
            try s.check(rows.first?.isSelected == true, "\(tag) selected", got: names(rows))
            try s.check(s.ui.showsText("1 match", in: window), "1 match", got: "another count")
        }

        try await s.step("Click Checkout") {
            let dialog = try s.ui.requireDialog(title, in: window)
            try s.user.press(try s.ui.button("Checkout", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(title, in: window) == nil, "the window closed", got: "still open")
            let at = try await s.disk.git(["rev-parse", "HEAD"], in: repo)
            let tagged = try await s.disk.git(["rev-parse", "\(tag)^{commit}"], in: repo)
            try ScenarioCheckFailure.requireEqual(at, tagged, "HEAD")
        }
    }

    private static func names(_ rows: [AccessibleElement]) -> String {
        rows.map { $0.isSelected ? "[\($0.name)]" : $0.name }.joined(separator: " | ")
    }
}

extension UIProbe {
    /// The matches of Checkout tag or revision, as VoiceOver reads them: a tag, a branch or a short hash.
    func checkoutRows(in window: NSWindow) throws(ScenarioCheckFailure) -> [AccessibleElement] {
        let dialog = try requireDialog(CheckoutRevisionScenario.title, in: window)
        let list = Self.subtree(dialog).first {
            $0.accessibilityRole() == .list && $0.accessibilityLabel() == "Matches"
        }
        guard let list else { throw ScenarioCheckFailure(expected: "the list of matches", actual: summary(of: window)) }
        return (list.accessibilityChildren() ?? []).map { AccessibleElement(object: $0 as AnyObject, depth: 0) }
            .filter { $0.role == .button }
    }

    /// The match of Checkout tag or revision named `name`.
    func checkoutRow(_ name: String, in window: NSWindow) throws(ScenarioCheckFailure) -> AccessibleElement {
        let rows = try checkoutRows(in: window)
        guard let row = rows.first(where: { $0.name == name }) else {
            throw ScenarioCheckFailure(
                expected: "a “\(name)” match",
                actual: "matches: \(rows.map(\.name).joined(separator: " | "))"
            )
        }
        return row
    }
}
