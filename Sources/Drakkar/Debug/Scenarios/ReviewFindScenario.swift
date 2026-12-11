#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// ⌘F in Review's diff: the editor's find bar, without Replace, searches the rows the view shows.
///
/// `conn.py` has `retry` on line 2 (context), 20 and 25 (folded in Changes) and 38 (changed); `other.py` adds it once.
/// Changes finds 3, Whole file 5 (the removed line too), Final 4 (only the new text); ↵ goes round, ⌘G and ⇧⌘G
/// from the diff too; another view and another file keep the query; Esc closes and gives the diff the keyboard.
enum ReviewFindScenario {
    static let file = "conn.py"
    static let other = "other.py"
    static let query = "retry"
    static let committed: [String] = {
        var lines = (1...40).map { "value \($0)" }
        lines[1] = "retry once"
        lines[19] = "retry in the middle"
        lines[24] = "retry later"
        lines[37] = "retry = 3"
        return lines
    }()
    static let edited: [String] = {
        var lines = committed
        lines[3] = "value 4 edited"
        lines[37] = "retry = 5"
        return lines
    }()
    static let otherCommitted = (1...10).map { "item \($0)" }
    static let otherEdited = otherCommitted.enumerated().map { $0.offset == 4 ? "retry \($0.element)" : $0.element }

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Review/ReviewFind.swift",
            "Sources/DrakkarUI/Diff/DiffFindText.swift",
            "Sources/DrakkarUI/Files/FindBar.swift",
            "Sources/DrakkarUI/Files/FindQueryField.swift"
        ),
        summary:
            "⌘F in Review finds retry 3 times in Changes, 5 in Whole file, 4 in Final; ↵ ⌘G ⇧⌘G go round; "
            + "another file keeps the query from its first match; Esc closes, the diff keeps the keyboard"
    ) { s in
        let repo = try await s.prepare("Make shop with \(file) and \(other), then change both, uncommitted") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit(
                "Add files",
                writing: [file: text(committed), other: text(otherCommitted)],
                in: repo
            )
            try s.disk.write(text(edited), to: file, in: repo)
            try s.disk.write(text(otherEdited), to: other, in: repo)
            return repo
        }
        let window = try await s.openProject(repo)

        try await s.step("Choose View › Review") {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            _ = try s.ui.changedFileRow(file, in: window)
        }
        try await s.step("Click \(file) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(file, in: window))
        } expect: {
            try requireShown(file, in: window, s: s)
            try s.check(window.firstResponder is ChangedFilesTree, "CHANGED FILES focused", got: s.ui.focus(in: window))
        }
        try await s.step("Press Return to go into the diff") {
            s.user.type("\n", in: window)
        } expect: {
            let diff = try s.ui.diffView(in: window)
            try s.check(diff.hasKeyboard, "the diff has the keyboard", got: "\(s.ui.focus(in: window)) has it")
        }

        try await s.step("Press ⌘F") {
            try s.user.press("f", .command, in: window)
        } expect: {
            let bar = try findBar(in: window, s: s)
            try s.check(
                (window.firstResponder as? NSText)?.delegate is NSTextField,
                "the keyboard in the find field",
                got: s.ui.focus(in: window)
            )
            try s.check(
                !UIProbe.subtree(bar).contains { $0.toolTip?.hasPrefix("Replace") == true && UIProbe.isOnScreen($0) },
                "no Replace chevron",
                got: "one shown"
            )
        }

        // The search starts from the line cursor, on the first change: the next match is the removed line 38.
        try await s.step("Type “\(query)”") {
            s.user.type(query, in: window)
        } expect: {
            try requireCount("2 of 3", in: window, s: s)
        }
        await s.shot("review-find", of: window)

        for expected in ["3 of 3", "1 of 3"] {
            try await s.step("Press Return") {
                s.user.type("\n", in: window)
            } expect: {
                try requireCount(expected, in: window, s: s)
            }
        }

        for (title, mode, count) in [
            ("Whole file", DiffMode.wholeFile, 5), ("Final", .final, 4), ("Changes", .changes, 3),
        ] {
            try await s.step("Press \(title) in the header as VoiceOver does") {
                try s.user.press(try modeSegment(title, in: window, s: s))
            } expect: {
                try ScenarioCheckFailure.requireEqual(try s.ui.diffView(in: window).mode, mode, "the diff mode")
                try requireCount(" of \(count)", suffix: true, in: window, s: s)
                try requireQuery(in: window, s: s)
            }
        }

        try await s.step("Click \(other) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(other, in: window))
        } expect: {
            try requireShown(other, in: window, s: s)
            try requireCount("1 of 1", in: window, s: s)
            try requireQuery(in: window, s: s)
        }
        try await s.step("Click \(file) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(file, in: window))
        } expect: {
            try requireShown(file, in: window, s: s)
            try requireCount("1 of 3", in: window, s: s)
        }

        try await s.step("Press Return to go into the diff") {
            s.user.type("\n", in: window)
        } expect: {
            try s.check(
                try s.ui.diffView(in: window).hasKeyboard,
                "the diff has the keyboard",
                got: s.ui.focus(in: window)
            )
        }
        try await s.step("Press ⌘G") {
            s.user.pressInFocus("g", .command, in: window)
        } expect: {
            try requireCount("2 of 3", in: window, s: s)
        }
        try await s.step("Press ⇧⌘G") {
            s.user.pressInFocus("g", [.command, .shift], in: window)
        } expect: {
            try requireCount("1 of 3", in: window, s: s)
        }

        try await s.step("Press ⌘F to go back to the field") {
            try s.user.press("f", .command, in: window)
        } expect: {
            try s.check(
                (window.firstResponder as? NSText)?.delegate is NSTextField,
                "the keyboard in the find field",
                got: s.ui.focus(in: window)
            )
        }
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(
                s.ui.views(in: window).first { $0 is FindBar && UIProbe.isOnScreen($0) } == nil,
                "the find bar closed",
                got: "still shown"
            )
            try s.check(
                try s.ui.diffView(in: window).hasKeyboard,
                "the diff has the keyboard",
                got: s.ui.focus(in: window)
            )
        }
    }

    private static func text(_ lines: [String]) -> String {
        lines.joined(separator: "\n") + "\n"
    }

    @MainActor
    private static func requireShown(_ path: String, in window: NSWindow, s: ScenarioContext) throws {
        let shown = try s.found(try s.ui.diffView(in: window).document, "a file in the diff")
        try ScenarioCheckFailure.requireEqual(shown.diff.change.path, path, "the file in the diff")
    }

    @MainActor
    private static func findBar(in window: NSWindow, s: ScenarioContext) throws -> NSView {
        try s.found(s.ui.views(in: window).first { $0 is FindBar && UIProbe.isOnScreen($0) }, "the find bar")
    }

    /// The find bar's counter reads `expected`, or ends with it when `suffix`.
    @MainActor
    private static func requireCount(
        _ expected: String,
        suffix: Bool = false,
        in window: NSWindow,
        s: ScenarioContext
    ) throws {
        let texts = UIProbe.subtree(try findBar(in: window, s: s)).compactMap { ($0 as? NSTextField)?.stringValue }
        try s.check(
            texts.contains { suffix ? $0.hasSuffix(expected) : $0 == expected },
            "the counter reading “\(expected)”",
            got: texts.joined(separator: " | ")
        )
    }

    @MainActor
    private static func requireQuery(in window: NSWindow, s: ScenarioContext) throws {
        let texts = UIProbe.subtree(try findBar(in: window, s: s)).compactMap { ($0 as? NSTextField)?.stringValue }
        try s.check(texts.contains(query), "the field reading “\(query)”", got: texts.joined(separator: " | "))
    }

    @MainActor
    private static func modeSegment(_ title: String, in window: NSWindow, s: ScenarioContext) throws -> NSView {
        try s.found(
            s.ui.views(in: window).first {
                $0.accessibilityRole() == .radioButton && $0.accessibilityLabel() == title && UIProbe.isOnScreen($0)
            },
            "the \(title) segment in the review header"
        )
    }
}
#endif
