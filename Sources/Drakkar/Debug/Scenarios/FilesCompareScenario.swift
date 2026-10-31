import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// Files' comparison with the version on disk: typed edits, then the agent rewrites the same line; Show difference
/// on the banner waits for a side with Apply off, ✓ Use mine chooses yours, and Apply writes your version.
enum FilesCompareScenario {
    static let file = "notes.txt"
    static let base = "first line\nsecond line\nthird line\n"
    static let typed = "hello "
    /// The agent's version: the same first line, changed its own way.
    static let theirs = "first line, rewritten\nsecond line\nthird line\n"
    /// Yours: the typed words before the first line.
    static let mine = typed + base

    static let scenario = Scenario(
        block: .files,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Files/MergeView.swift",
            "Sources/DrakkarUI/Files/MergeViewLayout.swift",
            "Sources/DrakkarUI/Files/MergeViewCanvas.swift",
            "Sources/DrakkarUI/Files/MergeControls.swift",
            "Sources/DrakkarUI/Files/FilesBars.swift",
            "Sources/DrakkarState/Files/FilesStore+Documents.swift"
        ),
        summary:
            "Files: the agent rewrites a line you edited; Show difference waits for a side with Apply off, "
            + "✓ Use mine chooses yours, Apply writes it"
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

        try await s.step("Type “\(typed)”") {
            s.user.type(typed, in: window)
        } expect: {
            let active = try s.found(mode.active, "the open file")
            try ScenarioCheckFailure.requireEqual(active.buffer, mine, "the text the store holds")
            try s.check(active.isDirty, "unsaved edits", got: "\(active.saveState)")
        }

        try await s.prepare("The agent rewrites the first line of \(file) on disk") {
            try s.disk.write(theirs, to: file, in: repo)
        }

        try await s.step("Wait for the banner over the editor") {
        } expect: {
            _ = try s.ui.button("Show difference", in: window)
        }

        try await s.step("Click Show difference") {
            try s.user.press(try s.ui.button("Show difference", in: window))
        } expect: {
            let active = try s.found(mode.active, "the open file")
            let merge = try s.found(active.merge, "the comparison open")
            try ScenarioCheckFailure.requireEqual(merge.openCount, 1, "differences waiting for a side")
            _ = try s.ui.label("1 difference · 1 to choose", in: window)
            let apply = try s.ui.button("Apply", in: window)
            try s.check(!apply.isEnabled, "Apply disabled", got: "enabled")
            let tick = try useMine(in: window, s: s)
            try s.check(tick.accessibilityValue() as? String != "chosen", "Use mine not chosen yet", got: "chosen")
        }
        await s.shot("compare-waiting", of: window)

        try await s.step("Click ✓ Use mine") {
            try s.user.press(try useMine(in: window, s: s))
        } expect: {
            let active = try s.found(mode.active, "the open file")
            let merge = try s.found(active.merge, "the comparison open")
            try ScenarioCheckFailure.requireEqual(merge.choices, [.mine], "the chosen sides")
            _ = try s.ui.label("1 difference · all chosen", in: window)
            let apply = try s.ui.button("Apply", in: window)
            try s.check(apply.isEnabled, "Apply enabled", got: "disabled")
            let tick = try useMine(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(tick.accessibilityValue() as? String, "chosen", "Use mine's value")
        }
        await s.shot("compare-chosen", of: window)

        try await s.step("Click Apply") {
            try s.user.press(try s.ui.button("Apply", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: repo), mine, "\(file) on disk")
            let active = try s.found(mode.active, "the open file")
            try s.check(active.merge == nil, "the comparison closed", got: "still open")
            try s.check(active.conflict == nil, "the banner gone", got: "still there")
            try s.check(!active.isDirty && active.saveState == .saved, "saved", got: "\(active.saveState)")
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.string, mine, "the editor's text")
        }
    }

    /// The ✓ VoiceOver calls Use mine in the comparison.
    private static func useMine(in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let ticks = s.ui.views(in: window).filter { $0.accessibilityRole() == .button }
        let found = ticks.first { $0.accessibilityLabel() == "Use mine" }
        let labels = ticks.compactMap { $0.accessibilityLabel() }.joined(separator: " | ")
        return try s.found(found, "the ✓ Use mine", got: labels)
    }
}
