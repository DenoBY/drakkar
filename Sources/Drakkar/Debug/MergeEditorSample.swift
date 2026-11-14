#if DEBUG
import AppKit
import DrakkarModel
import DrakkarUI

/// The Merge… editor of the Review harness's `merge-editor` states, on a sample file.
///
/// `ReviewStore.swift` of `fix-reattach` against `main`: five changes, two of them conflicts. Apply and Cancel
/// only close it. With `longLines`, the first conflict is a line wider than a column, its changed words past the edge.
@MainActor
enum MergeEditorSample {
    /// Shows the editor over `window`, then presses the buttons named, in order, as VoiceOver would; with
    /// `scrollsToEnd`, scrolls the rows to the last one, where the second conflict is.
    static func show(
        in window: NSWindow,
        pressing labels: [String] = [],
        longLines: Bool = false,
        scrollsToEnd: Bool = false
    ) {
        let dialog = MergeEditor.show(input(longLines: longLines), in: window, onApply: { _ in }, onCancel: {})
        window.contentView?.layoutSubtreeIfNeeded()
        for label in labels {
            _ = button(label, in: window.contentView)?.accessibilityPerformPress()
            window.contentView?.layoutSubtreeIfNeeded()
        }
        if scrollsToEnd, let scroll = rows(in: dialog), let document = scroll.documentView {
            let clip = scroll.contentView
            clip.scroll(to: NSPoint(x: 0, y: max(0, document.frame.height - clip.bounds.height)))
            scroll.reflectScrolledClipView(clip)
        }
    }

    /// The scroll view of the rows: the innermost one under `view`, holding no other.
    private static func rows(in view: NSView) -> NSScrollView? {
        for subview in view.subviews.reversed() {
            if let found = rows(in: subview) { return found }
        }
        return view as? NSScrollView
    }

    /// The first enabled control under `view` whose accessibility label is `label`.
    private static func button(_ label: String, in view: NSView?) -> NSView? {
        guard let view else { return nil }
        if let control = view as? NSControl, control.isEnabled, control.accessibilityLabel() == label { return control }
        for subview in view.subviews {
            if let found = button(label, in: subview) { return found }
        }
        return nil
    }

    /// A run of the file: lines both sides kept, or what a side or both changed them to.
    private enum Part {
        case same([String])
        case left(base: [String], [String])
        case right(base: [String], [String])
        case both(base: [String], left: [String], right: [String])
    }

    private static let parts: [Part] = [
        .same([
            "import DrakkarCore", "import Foundation", "import Observation", "", "/// What Review shows for one",
            "/// workspace: target, files", "/// and notes for the agent.", "@MainActor", "@Observable",
            "final class ReviewStore {", "    var target: Target", "    var notes: [Note] = []",
        ]),
        .left(base: [], ["    var isBusy = false"]),
        .same(["    var dialog: Dialog?"]),
        .right(base: [], ["    var pr: PullRequest?"]),
        .same([
            "    var files: [FileDiff] = []", "    var error: String?", "    let git: GitClient", "",
            "    init(git: GitClient) {", "        self.git = git", "        self.target = .main", "    }", "",
            "    func select(_ t: Target) {", "        target = t", "        notes = []", "    }", "",
            "    func merge() async {",
        ]),
        .both(
            base: ["        let way = Way.merge"],
            left: ["        let way = lastWay"],
            right: ["        let way = prefs.way"]
        ),
        .same(["        try await run(way)"]),
        .left(base: ["        dialog = nil"], ["        dialog = .merged"]),
        .same([
            "    }", "", "    func send() async {", "        if notes.isEmpty {", "            return", "        }",
            "        let text = notes.text", "        await agent.paste(text)", "        notes = []", "    }", "",
            "    func refresh() async {",
        ]),
        .both(
            base: ["        files = await diff()"],
            left: ["        files = await diff(ws)"],
            right: ["        files = try await diff()"]
        ),
        .same(["    }", "}", ""]),
    ]

    /// The first conflict as one long call that each side changed near its end.
    private static let longConflict = Part.both(
        base: ["        let way = Way.merge(into: target, squash: prefs.squash, message: draft.message, timeout: 30)"],
        left: ["        let way = Way.merge(into: target, squash: prefs.squash, message: draft.message, timeout: 60)"],
        right: ["        let way = Way.merge(into: target, squash: true, message: draft.message, timeout: 30)"]
    )

    private static func input(longLines: Bool) -> MergeEditorInput {
        var base: [String] = []
        var left: [String] = []
        var right: [String] = []
        var conflicts = 0
        for var part in parts {
            if case .both = part {
                conflicts += 1
                if longLines, conflicts == 1 { part = longConflict }
            }
            switch part {
            case .same(let lines):
                base += lines
                left += lines
                right += lines
            case .left(let original, let changed):
                base += original
                left += changed
                right += original
            case .right(let original, let changed):
                base += original
                left += original
                right += changed
            case .both(let original, let leftLines, let rightLines):
                base += original
                left += leftLines
                right += rightLines
            }
        }
        return MergeEditorInput(
            path: "Sources/DrakkarState/Review/ReviewStore.swift",
            base: base.joined(separator: "\n"),
            left: left.joined(separator: "\n"),
            right: right.joined(separator: "\n"),
            leftSide: MergeEditorInput.Side(name: "fix-reattach", role: "workspace"),
            rightSide: MergeEditorInput.Side(name: "main", role: "target")
        )
    }
}
#endif
