#if DEBUG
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
            "Sources/DrakkarUI/Files/MergeEditorBody.swift",
            "Sources/DrakkarUI/Files/MergeEditorCanvas.swift",
            "Sources/DrakkarUI/Files/MergeEditorCanvas+Drawing.swift",
            "Sources/DrakkarUI/Files/MergeEditorToolbar.swift",
            "Sources/DrakkarUI/Files/MergeEditorHeader.swift",
            "Sources/DrakkarState/Files/MergeEditorModel+Ribbons.swift",
            "Sources/DrakkarState/Files/SharedEnds.swift",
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

        try await s.openMerge(of: file, project: project, in: window) { editor in
            _ = try s.ui.label(opened, in: window, inside: editor)
            try ScenarioCheckFailure.requireEqual(try s.ui.mergeResult(in: editor), before, "the Result")
            let resolve = try s.ui.mergeControl("Resolve simple", in: editor)
            try s.check(resolve.isEnabled, "Resolve simple enabled", got: "disabled")
        }

        try await s.step("Click Resolve simple") {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try s.user.press(try s.ui.mergeControl("Resolve simple", in: editor))
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            _ = try s.ui.label("1 conflict left", in: window, inside: editor)
            try ScenarioCheckFailure.requireEqual(
                try s.ui.mergeResult(in: editor),
                joined,
                "the Result: the first conflict joined, the second as before"
            )
            let resolve = try s.ui.mergeControl("Resolve simple", in: editor)
            try s.check(!resolve.isEnabled, "Resolve simple disabled", got: "enabled")
            // The undo button is made anew with the gutters and laid out on the next pass.
            _ = try s.ui.mergeControl("Undo Resolve simple", in: editor)
        }
        await s.shot("merge-simple-resolved", of: window)

        try await s.step("Click × on the joined conflict") {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try s.user.press(try s.ui.mergeControl("Undo Resolve simple", in: editor))
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            _ = try s.ui.label(opened, in: window, inside: editor)
            try ScenarioCheckFailure.requireEqual(try s.ui.mergeResult(in: editor), before, "the Result")
            let resolve = try s.ui.mergeControl("Resolve simple", in: editor)
            try s.check(resolve.isEnabled, "Resolve simple enabled", got: "disabled")
            let undo = UIProbe.subtree(editor).contains { view in
                UIProbe.isOnScreen(view) && view.accessibilityLabel() == "Undo Resolve simple"
            }
            try s.check(!undo, "no × of a joined conflict", got: "still there")
        }

        try await s.step("Click Resolve simple again") {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            try s.user.press(try s.ui.mergeControl("Resolve simple", in: editor))
        } expect: {
            let editor = try s.ui.requireDialog("Merge \(file)", in: window)
            _ = try s.ui.label("1 conflict left", in: window, inside: editor)
            try ScenarioCheckFailure.requireEqual(try s.ui.mergeResult(in: editor), joined, "the Result")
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
}
#endif
