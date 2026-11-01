import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

/// Merge… on a file with two conflicts: one where the sides changed different words of a line, one where they
/// changed the same word.
///
/// Resolve simple joins the first and leaves the second, × puts the first back, and Apply
/// after a second Resolve simple writes the joined line, the second conflict's lines from before either branch.
enum MergeResolveSimpleScenario {
    static let file = "refresh.swift"
    static let simpleLine = "    files = await diff()"
    static let crossingLine = "    let way = Way.merge"
    static let base = [
        "func refresh() async {", simpleLine, "    status = \"ready\"", "    count = files.count",
        "    title = \"Changes\"", crossingLine, "}",
    ]
    /// Main passes the workspace and keeps the last way.
    static let mainLines = lines(["    files = await diff(ws)", "    let way = lastWay"])
    /// The topic marks the call as throwing and takes the way from the preferences.
    static let topicLines = lines(["    files = try await diff()", "    let way = prefs.way"])
    /// Both edits of the first conflict in one line.
    static let joinedLine = "    files = try await diff(ws)"

    /// The base with the lines of both conflicts replaced.
    static func lines(_ changed: [String]) -> [String] {
        var lines = base
        lines[1] = changed[0]
        lines[5] = changed[1]
        return lines
    }

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Files/MergeEditor.swift",
            "Sources/DrakkarUI/Files/MergeEditorLayout.swift",
            "Sources/DrakkarUI/Files/MergeControls.swift",
            "Sources/DrakkarState/Files/MergeEditorModel.swift",
            "Sources/DrakkarState/Files/WordMerge.swift"
        ),
        summary:
            "Merge… with a conflict on different words and one on the same word: Resolve simple joins the first, "
            + "× puts it back, Apply after Resolve simple writes the joined line and the second conflict's base"
    ) { s in
        let repo = try await s.prepare("Make shop with \(file); topic and main change two of its lines apart") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add \(file)", writing: [file: text(base)], in: repo)
            _ = try await s.disk.git(["switch", "-q", "-c", "topic"], in: repo)
            try await s.disk.commit("Throwing diff", writing: [file: text(topicLines)], in: repo)
            _ = try await s.disk.git(["switch", "-q", "main"], in: repo)
            try await s.disk.commit("Diff the workspace", writing: [file: text(mainLines)], in: repo)
            return repo
        }
        try await s.prepare("Start git merge topic on main; it stops on \(file)") {
            try await s.disk.stopOnConflict(["merge", "topic"], leaving: "MERGE_HEAD", in: repo)
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let opened = "2 changes · 2 conflicts"
        let before = base.joined(separator: "\n")
        let joined = lines([joinedLine, crossingLine]).joined(separator: "\n")

        try await s.step("Press ⌘5 (Files)") {
            try s.user.press("5", .command, in: window)
        } expect: {
            try s.check(project.mode == .files, "the Files mode", got: "\(project.mode)")
            _ = try treeRow(in: window, s: s)
        }

        try await s.step("Click \(file) in the tree") {
            try s.user.press(try treeRow(in: window, s: s))
        } expect: {
            _ = try s.ui.button("Merge…", in: window)
        }

        try await s.step("Click Merge… over the file", within: .seconds(30)) {
            try s.user.press(try s.ui.button("Merge…", in: window))
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            _ = try s.ui.label(opened, in: window, inside: editor)
            try ScenarioCheckFailure.requireEqual(try result(in: editor, s: s), before, "the Result")
            let resolve = try control("Resolve simple", in: editor, s: s)
            try s.check(resolve.isEnabled, "Resolve simple enabled", got: "disabled")
        }

        try await s.step("Click Resolve simple") {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try s.user.press(try control("Resolve simple", in: editor, s: s))
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            _ = try s.ui.label("1 conflict left", in: window, inside: editor)
            try ScenarioCheckFailure.requireEqual(
                try result(in: editor, s: s),
                joined,
                "the Result: the first conflict joined, the second as before"
            )
            let resolve = try control("Resolve simple", in: editor, s: s)
            try s.check(!resolve.isEnabled, "Resolve simple disabled", got: "enabled")
            // The undo button is made anew with the gutters and laid out on the next pass.
            _ = try control("Undo Resolve simple", in: editor, s: s)
        }
        await s.shot("merge-simple-resolved", of: window)

        try await s.step("Click × on the joined conflict") {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try s.user.press(try control("Undo Resolve simple", in: editor, s: s))
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            _ = try s.ui.label(opened, in: window, inside: editor)
            try ScenarioCheckFailure.requireEqual(try result(in: editor, s: s), before, "the Result")
            let resolve = try control("Resolve simple", in: editor, s: s)
            try s.check(resolve.isEnabled, "Resolve simple enabled", got: "disabled")
            let undo = UIProbe.subtree(editor).contains { view in
                UIProbe.isOnScreen(view) && view.accessibilityLabel() == "Undo Resolve simple"
            }
            try s.check(!undo, "no × of a joined conflict", got: "still there")
        }

        try await s.step("Click Resolve simple again") {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try s.user.press(try control("Resolve simple", in: editor, s: s))
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            _ = try s.ui.label("1 conflict left", in: window, inside: editor)
            try ScenarioCheckFailure.requireEqual(try result(in: editor, s: s), joined, "the Result")
        }

        let question = "Apply with 1 unresolved conflict?"
        try await s.step("Click Apply") {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try s.user.press(try s.ui.button("Apply", in: window, inside: editor))
        } expect: {
            let ask = try s.ui.requireDialog(question, in: window)
            _ = try s.ui.button("Apply anyway", in: window, inside: ask)
        }

        try await s.step("Click Apply anyway", within: .seconds(30)) {
            let ask = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Apply anyway", in: window, inside: ask))
        } expect: {
            try s.check(s.ui.dialog(question, in: window) == nil, "the question closed", got: "still open")
            try s.check(s.ui.dialog("Merge \(file)", in: window) == nil, "Merge… closed", got: "still open")
            // The unresolved conflict keeps the lines from before either branch changed them.
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: repo), joined + "\n", file)
            let unmerged = try await s.disk.git(["diff", "--name-only", "--diff-filter=U"], in: repo)
            try ScenarioCheckFailure.requireEqual(unmerged, "", "the unmerged files")
        }
    }

    /// The file's contents made of `lines`.
    private static func text(_ lines: [String]) -> String {
        lines.joined(separator: "\n") + "\n"
    }

    /// The tree row of the file, whatever status follows its name.
    private static func treeRow(in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let row = s.ui.treeRows(in: window).first { $0.accessibilityLabel()?.hasPrefix(file) == true }
        return try s.found(row, "a tree row \(file)", got: s.ui.treeRowNames(in: window).joined(separator: " | "))
    }

    /// The control VoiceOver calls `label` in Merge…, such as Resolve simple in its toolbar.
    private static func control(_ label: String, in editor: NSView, s: ScenarioContext) throws -> NSControl {
        let found = UIProbe.subtree(editor).compactMap { $0 as? NSControl }.first { view in
            UIProbe.isOnScreen(view) && view.accessibilityLabel() == label
        }
        let labels = UIProbe.subtree(editor).compactMap { $0 as? NSControl }.compactMap { $0.accessibilityLabel() }
        return try s.found(found, "“\(label)” in Merge…", got: labels.joined(separator: " | "))
    }

    /// The text of Merge…'s Result: its one editable column.
    private static func result(in editor: NSView, s: ScenarioContext) throws -> String {
        let text = UIProbe.subtree(editor).compactMap { $0 as? NSTextView }.first(where: \.isEditable)
        return try s.found(text, "the Result column").string
    }
}
