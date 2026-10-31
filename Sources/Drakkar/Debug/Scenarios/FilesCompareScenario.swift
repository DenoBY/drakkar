import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// Files' comparison with the version on disk: typed edits in three lines, then the agent rewrites the same lines
/// its own way.
///
/// Show difference waits for a side in each with Apply off; ✓ Use mine chooses yours, ↓ goes only
/// through the differences still waiting, a click on a difference's lines focuses it; once every difference has a
/// side ↑ ↓ are off and Apply writes the chosen sides.
enum FilesCompareScenario {
    static let file = "notes.txt"
    static let typed = "hello "
    static let lines = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh"].map { "\($0) line" }
    /// The lines both you and the agent change, each its own way: three differences.
    static let edited = [0, 3, 6]
    static let base = text(lines)
    /// Yours: the typed words before each edited line.
    static let mine = text(lines.enumerated().map { edited.contains($0) ? typed + $1 : $1 })
    /// The agent's version: the same lines, rewritten.
    static let theirs = text(lines.enumerated().map { edited.contains($0) ? $1 + ", rewritten" : $1 })
    /// What Apply writes: yours in the first two differences, the agent's in the last.
    static let applied = text(
        lines.enumerated().map { index, line in
            index == edited[2] ? line + ", rewritten" : edited.contains(index) ? typed + line : line
        }
    )

    private static func text(_ lines: [String]) -> String {
        lines.joined(separator: "\n") + "\n"
    }

    static let scenario = Scenario(
        block: .files,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Files/MergeView.swift",
            "Sources/DrakkarUI/Files/MergeViewLayout.swift",
            "Sources/DrakkarUI/Files/MergeViewCanvas.swift",
            "Sources/DrakkarUI/Files/MergeControls.swift",
            "Sources/DrakkarUI/Files/FilesBars.swift",
            "Sources/DrakkarUI/Files/FilesControls.swift",
            "Sources/DrakkarState/Files/FilesStore+Documents.swift"
        ),
        summary:
            "Files: the agent rewrites three lines you edited; Show difference waits for a side with Apply off, "
            + "✓ Use mine chooses yours, ↓ skips the chosen, a click on lines focuses them, Apply writes the choices"
    ) { s in
        let repo = try await s.prepare("Make shop with \(file)") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add \(file)", writing: [file: base], in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let mode = try s.ui.files(of: project)

        try await s.step("Press ⌘4 (Files)") {
            try s.user.press("4", .command, in: window)
        } expect: {
            try s.check(project.mode == .files, "the Files mode", got: "\(project.mode)")
            _ = try s.ui.treeRow(file, in: window)
        }

        try await s.step("Click \(file) in the tree") {
            try s.user.press(try s.ui.treeRow(file, in: window))
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.string, base, "the editor's text")
        }

        try await s.step("Press Return to go into the editor") {
            s.user.type("\n", in: window)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try s.check(
                window.firstResponder === editor,
                "the editor focused",
                got: "\(s.ui.focus(in: window)) focused"
            )
        }

        try await s.step("Type “\(typed)” at the start of lines 1, 4 and 7, going down with ↓ and ⌘←") {
            s.user.type(typed, in: window)
            for _ in 0..<2 {
                for _ in 0..<3 { s.user.pressInFocus(String(Arrow.down), [], in: window) }
                s.user.pressInFocus(String(Arrow.left), .command, in: window)
                s.user.type(typed, in: window)
            }
        } expect: {
            let active = try s.found(mode.active, "the open file")
            try ScenarioCheckFailure.requireEqual(active.buffer, mine, "the text the store holds")
            try s.check(active.isDirty, "unsaved edits", got: "\(active.saveState)")
        }

        try await s.prepare("The agent rewrites lines 1, 4 and 7 of \(file) on disk") {
            try s.disk.write(theirs, to: file, in: repo)
        }

        try await s.step("Wait for the banner over the editor") {
        } expect: {
            _ = try s.ui.button("Show difference", in: window)
        }

        try await s.step("Click Show difference") {
            try s.user.press(try s.ui.button("Show difference", in: window))
        } expect: {
            let merge = try comparison(mode, s: s)
            try ScenarioCheckFailure.requireEqual(merge.choices, [nil, nil, nil], "the chosen sides")
            try ScenarioCheckFailure.requireEqual(merge.current, 0, "the difference in focus")
            _ = try s.ui.label("3 differences · 3 to choose", in: window)
            let apply = try s.ui.button("Apply", in: window)
            try s.check(!apply.isEnabled, "Apply disabled", got: "enabled")
            try requireArrows(enabled: true, in: window, s: s)
            let ticks = try FilesCompareScenario.ticks(.mine, in: window, s: s)
            try s.check(
                ticks.allSatisfy { $0.accessibilityValue() as? String != "chosen" },
                "no Use mine chosen yet",
                got: "one chosen"
            )
        }
        await s.shot("compare-waiting", of: window)

        try await s.step("Click ✓ Use mine of the first difference") {
            try s.user.press(try tick(.mine, of: 0, in: window, s: s))
        } expect: {
            let merge = try comparison(mode, s: s)
            try ScenarioCheckFailure.requireEqual(merge.choices, [.mine, nil, nil], "the chosen sides")
            try ScenarioCheckFailure.requireEqual(merge.current, 0, "the difference in focus")
            _ = try s.ui.label("3 differences · 2 to choose", in: window)
            let chosen = try tick(.mine, of: 0, in: window, s: s)
            try ScenarioCheckFailure.requireEqual(chosen.accessibilityValue() as? String, "chosen", "Use mine's value")
            let apply = try s.ui.button("Apply", in: window)
            try s.check(!apply.isEnabled, "Apply disabled", got: "enabled")
        }

        let moves = [
            (1, "to the second"), (2, "to the third"), (1, "round the file past the chosen first to the second"),
        ]
        for (focused, what) in moves {
            try await s.step("Click ↓ (Next difference): \(what)") {
                try s.user.press(try arrow("Next difference", in: window, s: s))
            } expect: {
                let merge = try comparison(mode, s: s)
                try ScenarioCheckFailure.requireEqual(merge.current, focused, "the difference in focus")
                try ScenarioCheckFailure.requireEqual(merge.choices, [.mine, nil, nil], "the chosen sides")
                _ = try s.ui.label("3 differences · 2 to choose", in: window)
            }
        }

        try await s.step("Click the agent's lines of the third difference") {
            let agentTick = try tick(.theirs, of: 2, in: window, s: s)
            let frame = agentTick.convert(agentTick.bounds, to: nil)
            try s.user.click(at: NSPoint(x: frame.maxX + 40, y: frame.midY), in: window)
        } expect: {
            let merge = try comparison(mode, s: s)
            try ScenarioCheckFailure.requireEqual(merge.current, 2, "the difference in focus")
            try ScenarioCheckFailure.requireEqual(merge.choices, [.mine, nil, nil], "the chosen sides")
        }
        await s.shot("compare-focused", of: window)

        try await s.step("Click ✓ of the agent's side of the third difference") {
            try s.user.press(try tick(.theirs, of: 2, in: window, s: s))
        } expect: {
            let merge = try comparison(mode, s: s)
            try ScenarioCheckFailure.requireEqual(merge.choices, [.mine, nil, .theirs], "the chosen sides")
            _ = try s.ui.label("3 differences · 1 to choose", in: window)
            try requireArrows(enabled: true, in: window, s: s)
        }

        try await s.step("Click ✓ Use mine of the second difference") {
            try s.user.press(try tick(.mine, of: 1, in: window, s: s))
        } expect: {
            let merge = try comparison(mode, s: s)
            try ScenarioCheckFailure.requireEqual(merge.choices, [.mine, .mine, .theirs], "the chosen sides")
            _ = try s.ui.label("3 differences · all chosen", in: window)
            try requireArrows(enabled: false, in: window, s: s)
            let apply = try s.ui.button("Apply", in: window)
            try s.check(apply.isEnabled, "Apply enabled", got: "disabled")
        }
        await s.shot("compare-chosen", of: window)

        try await s.step("Click Apply") {
            try s.user.press(try s.ui.button("Apply", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: repo), applied, "\(file) on disk")
            let active = try s.found(mode.active, "the open file")
            try s.check(active.merge == nil, "the comparison closed", got: "still open")
            try s.check(active.conflict == nil, "the banner gone", got: "still there")
            try s.check(!active.isDirty && active.saveState == .saved, "saved", got: "\(active.saveState)")
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.string, applied, "the editor's text")
        }
    }

    /// The comparison open on the file in focus.
    private static func comparison(_ mode: FilesStore, s: ScenarioContext) throws -> MergeSession {
        let active = try s.found(mode.active, "the open file")
        return try s.found(active.merge, "the comparison open")
    }

    /// The ✓s of one side, one per difference, top to bottom: `Use mine`, or `Use claude's` (`Use disk's` without
    /// an agent) on the agent's side.
    private static func ticks(_ side: ThreeWayMerge.Side, in window: NSWindow, s: ScenarioContext) throws -> [NSView] {
        func isSide(_ label: String) -> Bool {
            side == .mine ? label == "Use mine" : label.hasPrefix("Use ") && label.hasSuffix("'s")
        }
        let buttons = s.ui.views(in: window).filter { $0.accessibilityRole() == .button }
        let ticks = buttons.filter { isSide($0.accessibilityLabel() ?? "") && UIProbe.isOnScreen($0) }
            .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
        let labels = buttons.compactMap { $0.accessibilityLabel() }.joined(separator: " | ")
        try s.check(ticks.count == 3, "a ✓ of \(side) per difference", got: "\(ticks.count) of them: \(labels)")
        return ticks
    }

    /// The ✓ of one side of the difference at `index`.
    private static func tick(_ side: ThreeWayMerge.Side, of index: Int, in window: NSWindow, s: ScenarioContext)
        throws -> NSView
    {
        try ticks(side, in: window, s: s)[index]
    }

    /// The comparison bar's ↑ or ↓, by what VoiceOver calls it.
    private static func arrow(_ label: String, in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let found = s.ui.views(in: window).first {
            $0.accessibilityRole() == .button && $0.accessibilityLabel() == label && UIProbe.isOnScreen($0)
        }
        return try s.found(found, "the bar's \(label)")
    }

    /// Fails unless the bar's ↑ and ↓ are both on, or both off.
    private static func requireArrows(enabled: Bool, in window: NSWindow, s: ScenarioContext) throws {
        for label in ["Previous difference", "Next difference"] {
            let arrow = try arrow(label, in: window, s: s)
            try s.check(
                arrow.isAccessibilityEnabled() == enabled,
                "\(label) \(enabled ? "on" : "off")",
                got: enabled ? "off" : "on"
            )
        }
    }
}
