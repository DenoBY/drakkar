#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// Review of uncommitted changes on main: CHANGED FILES and `+N −M`; ⇧⌘C and ⌥⇧⌘C in the diff copy the reference of
/// the line under the cursor, the second with that line as a diff; then one block of one file rolled back to HEAD with ⌥⌘Z
/// in the diff, without a question; the file's other block and the other file stay as they were.
enum ReviewRollbackScenario {
    static let notes = "notes.txt"
    static let todo = "todo.txt"
    /// Ten lines, so the two changed lines below sit in two blocks with unchanged lines between.
    static let committed = (1...10).map { "line \($0)\n" }.joined()
    static let edited = committed.replacingOccurrences(of: "line 2\n", with: "line two\n")
        .replacingOccurrences(of: "line 9\n", with: "line nine\n")
    /// `edited` with its first block back as in HEAD.
    static let firstBlockBack = committed.replacingOccurrences(of: "line 9\n", with: "line nine\n")
    static let todoEdited = "buy milk\nwrite the scenario\n"
    /// What ⇧⌘C copies with the cursor on the first change.
    static let reference = "@\(notes)#L2"
    /// What ⌥⇧⌘C copies there: the reference and the cursor's removed line as a `diff` block.
    static let referenceWithDiff = "\(reference)\n```diff\n-line 2\n```"

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Review/",
            "Sources/DrakkarUI/Diff/",
            "Sources/DrakkarState/Review/",
            "Sources/DrakkarUI/Components/ChangeMapScale.swift",
            "Sources/DrakkarUI/Components/TreeControls.swift",
            "Sources/DrakkarUI/Components/TreeActions.swift",
            "Sources/DrakkarUI/Components/FileIcons/",
            "Sources/DrakkarState/TreeNavigation.swift",
        ).adding(Scenarios.notices, Scenarios.hostFiles, Scenarios.hostReview),
        summary:
            "Review two uncommitted files: CHANGED FILES, +3 −2, the panel's header on the tab strip's line, the view "
            + "switch whole over the diff; "
            + "⇧⌘C copies @notes.txt#L2, ⌥⇧⌘C the same with -line 2 as a diff block; "
            + "⌥⌘Z rolls back one block, the rest stays"
    ) { s in
        let repo = try await s.prepare("Make shop with \(notes) and \(todo), then change both without committing") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add notes", writing: [notes: committed, todo: "buy milk\n"], in: repo)
            try s.disk.write(edited, to: notes, in: repo)
            try s.disk.write(todoEdited, to: todo, in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        try await s.step("Press ⌘4 (Review)") {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            try s.check(project.viewState.isChangesPanelShown, "the Changes panel", got: "hidden")
            _ = try s.ui.changedFileRow(notes, in: window)
            _ = try s.ui.changedFileRow(todo, in: window)
            // notes.txt: two lines changed (+2 −2); todo.txt: one line added (+1).
            _ = try s.ui.label("+3 −2", in: window)
        }

        try await s.step("Click \(notes) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(notes, in: window))
        } expect: {
            let diff = try s.ui.diffView(in: window)
            let shown = try s.found(diff.document, "a file in the diff")
            try ScenarioCheckFailure.requireEqual(shown.diff.change.path, notes, "the file in the diff")
            // As after a click, the keyboard is in the tree: arrows and Return work from there.
            try s.check(
                window.firstResponder is ChangedFilesTree,
                "CHANGED FILES focused",
                got: "\(s.ui.focus(in: window)) focused"
            )
            try requireHeaders(in: window, s: s)
        }
        await s.shot("review", of: window)

        for (title, mode) in [("Whole file", DiffMode.wholeFile), ("Changes", .changes)] {
            try await s.step("Press \(title) over the diff as VoiceOver does") {
                try s.user.press(try modeSegment(title, in: window, s: s))
            } expect: {
                let diff = try s.ui.diffView(in: window)
                try ScenarioCheckFailure.requireEqual(diff.mode, mode, "the diff mode")
                let selected = try modeSegment(title, in: window, s: s).accessibilityValue() as? Bool
                try s.check(selected == true, "\(title) selected", got: "\(String(describing: selected))")
            }
        }

        try await s.step("Press Return to go into the diff") {
            s.user.type("\n", in: window)
        } expect: {
            let diff = try s.ui.diffView(in: window)
            try s.check(diff.hasKeyboard, "the diff has the keyboard", got: "\(s.ui.focus(in: window)) has it")
            let rows = try s.found(diff.pick, "the cursor on a line").rows
            try s.check(
                rows.contains { $0.change != nil && ["line 2", "line two"].contains($0.text) },
                "the cursor on the first change, line 2 → line two",
                got: rows.map(\.text).joined(separator: " | ")
            )
        }

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("dev.drakkar.scenarios.diff"))
        try await s.prepare("Give the diff a pasteboard of its own, so copies leave the user's clipboard alone") {
            pasteboard.clearContents()
            try s.ui.diffView(in: window).pasteboard = pasteboard
        }
        try await s.step("Press ⇧⌘C (Copy reference)") {
            s.user.pressInFocus("c", [.command, .shift], in: window)
        } expect: {
            let copied = pasteboard.string(forType: .string)
            try ScenarioCheckFailure.requireEqual(copied, reference, "the copied reference")
        }
        try await s.step("Press ⌥⇧⌘C (Copy reference with code)") {
            s.user.pressInFocus("c", [.command, .option, .shift], in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                pasteboard.string(forType: .string),
                referenceWithDiff,
                "the copied reference with the diff"
            )
        }

        // The notice goes after a while; the counts come after the reload, which may take longer under load.
        var sawNotice = false
        try await s.step("Press ⌥⌘Z (Rollback this change)") {
            s.user.pressInFocus("z", [.command, .option], in: window)
        } expect: {
            if !s.ui.labels("Change rolled back", in: window).isEmpty { sawNotice = true }
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read(notes, in: repo),
                firstBlockBack,
                "\(notes) with its first block back"
            )
            try ScenarioCheckFailure.requireEqual(try s.disk.read(todo, in: repo), todoEdited, "\(todo) untouched")
            try s.check(sawNotice, "the notice “Change rolled back”", got: "none yet")
            _ = try s.ui.label("+2 −1", in: window)
        }
        await s.shot("rolled-back", of: window)
    }

    /// Fails unless the panel's header is as tall as the inner tab strip with the target and the counts on its line,
    /// level with the rail icons, and the line over the diff names the file and holds Whole file / Changes / Final
    /// whole, as tall as the compare switch and in the middle of its height.
    @MainActor
    private static func requireHeaders(in window: NSWindow, s: ScenarioContext) throws {
        let chip = try s.ui.reviewTargetChip(in: window)
        let panelHeader = try s.found(chip.superview, "the panel's header")
        try s.ui.requireStripHigh(panelHeader, in: window)
        try s.ui.requireOnStripLine(chip, in: window)
        let counts = panelHeader.subviews.filter { $0 is NSTextField && !$0.isHidden }
        try s.check(!counts.isEmpty, "the counts in the panel's header", got: "no text")
        for text in counts { try s.ui.requireOnStripLine(text, in: window) }

        let (name, modes) = try s.ui.diffHeader(in: window)
        try ScenarioCheckFailure.requireEqual(name, notes, "the name over the diff")
        try UIProbe.requireWhole(modes, "Whole file / Changes / Final")
        // As the compare switch: 24-point segments in a track of 2-point padding and a 1-point border.
        let wanted = DesignTokens.Size.s30
        try s.check(
            abs(modes.frame.height - wanted) <= 0.5,
            "Whole file / Changes / Final \(wanted) tall, as the compare switch",
            got: "\(modes.frame.height)"
        )
        let header = try s.found(modes.superview, "the line over the diff")
        // Its bottom divider aside.
        let middle = (header.bounds.height - 1) / 2
        try s.check(
            abs(modes.frame.midY - middle) <= 1,
            "the switch in the middle of its line, \(middle)",
            got: "\(modes.frame.midY)"
        )
    }

    /// The segment `title` of Whole file / Changes / Final over the diff.
    @MainActor
    private static func modeSegment(_ title: String, in window: NSWindow, s: ScenarioContext) throws -> NSView {
        try s.found(
            s.ui.views(in: window).first {
                $0.accessibilityRole() == .radioButton && $0.accessibilityLabel() == title && UIProbe.isOnScreen($0)
            },
            "the \(title) segment over the diff"
        )
    }
}
#endif
