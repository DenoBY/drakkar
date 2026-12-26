import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// What the Merge… editor joins, and how it names the file and the sides.
///
/// Texts break lines with line feeds; the result comes back the same way, so line endings, a byte order mark
/// and the executable bit are the caller's to keep.
package struct MergeEditorInput {
    /// One version beside the result: its branch, and what it is to the user.
    package struct Side {
        /// The branch or commit, over the column: `fix-reattach`.
        package var name: String
        /// What the version is, muted after the name: `workspace`, `target`.
        package var role: String
        /// The agent that wrote the version, its mark before the name; `nil` for none.
        package var agent: AgentKind?

        package init(name: String, role: String, agent: AgentKind? = nil) {
            self.name = name
            self.role = role
            self.agent = agent
        }
    }

    /// The file's path in its folder: the title names the file and its folder, the code is coloured by its type.
    package var path: String
    /// The tag after the folder: `synced file`, `changed on disk`; `nil` for none.
    package var tag: String?
    /// The version both sides grew from; the result starts as it.
    package var base: String
    /// The version on the left: the workspace's, or HEAD's.
    package var left: String
    /// The version on the right: the target's, or the incoming one.
    package var right: String
    package var leftSide: Side
    package var rightSide: Side
    /// What the result is, muted after `Result`: `fix-reattach after the merge`.
    package var resultRole: String
    /// What the question on Apply says the result keeps where a change is left unaccepted.
    package var applyNote: String
    /// Whether the changes only one side made are taken on opening, so only the conflicts wait.
    package var takesNonConflicting: Bool

    /// Creates the input; the result's role defaults to `<left> after the merge`, the note on Apply to what a
    /// merge of branches keeps.
    ///
    /// - Parameters:
    ///   - path: The file's path in its folder.
    ///   - tag: The tag after the folder; `nil` for none.
    ///   - base: The version both sides grew from.
    ///   - left: The left version.
    ///   - right: The right version.
    ///   - leftSide: The name and role of the left version.
    ///   - rightSide: The name and role of the right version.
    ///   - resultRole: What the result is; `nil` for `<left> after the merge`.
    ///   - applyNote: What the question on Apply says the result keeps; `nil` for what a merge of branches keeps.
    ///   - takesNonConflicting: Whether the changes only one side made are taken on opening.
    package init(
        path: String,
        tag: String? = nil,
        base: String,
        left: String,
        right: String,
        leftSide: Side,
        rightSide: Side,
        resultRole: String? = nil,
        applyNote: String? = nil,
        takesNonConflicting: Bool = false
    ) {
        self.path = path
        self.tag = tag
        self.base = base
        self.left = left
        self.right = right
        self.leftSide = leftSide
        self.rightSide = rightSide
        self.resultRole = resultRole ?? "\(leftSide.name) after the merge"
        self.applyNote =
            applyNote
            ?? "Where nothing was picked, the Result keeps the lines from before either branch changed them, and "
            + "\((path as NSString).lastPathComponent) counts as resolved."
        self.takesNonConflicting = takesNonConflicting
    }
}

extension MergeEditorInput {
    /// Creates the input for `file`, its sides named `left` and `right`.
    ///
    /// - Parameters:
    ///   - file: The versions in lines.
    ///   - left: The name and role of the left version.
    ///   - right: The name and role of the right version.
    ///   - resultRole: What the result is; `nil` for `<left> after the merge`.
    init(_ file: MergeFileInput, left: Side, right: Side, resultRole: String? = nil) {
        self.init(
            path: file.path,
            tag: file.isSynced ? "synced file" : nil,
            base: file.base.joined(separator: "\n"),
            left: file.left.joined(separator: "\n"),
            right: file.right.joined(separator: "\n"),
            leftSide: left,
            rightSide: right,
            resultRole: resultRole
        )
    }

    /// Creates the input for a file of a merge or rebase stopped in a copy, its sides named after the branch
    /// and what comes in.
    init(_ merge: ConflictMerge) {
        self.init(
            merge.input,
            left: Side(name: merge.left.name, role: merge.left.role),
            right: Side(name: merge.right.name, role: merge.right.role),
            resultRole: merge.result
        )
    }

    /// Creates the input for a file changed on disk under unsaved edits: your text on the left, the disk's on the
    /// right, the changes only one side made taken.
    ///
    /// - Parameters:
    ///   - merge: The versions Merge… opens with.
    ///   - path: The file's path in its copy.
    ///   - now: The time the age of the change on disk is counted to.
    init(_ merge: DiskMerge, path: String, now: Date = .now) {
        let ago = ConflictBanner.age(of: merge.date, now: now)
        let right =
            merge.agent.map { Side(name: $0.displayName, role: "on disk, \(ago)", agent: $0) }
            ?? Side(name: "Disk", role: "changed \(ago)")
        let change = merge.agent.map { "\($0.displayName) changed them" } ?? "the file changed on disk"
        self.init(
            path: path,
            tag: "changed on disk",
            base: merge.base,
            left: merge.mine,
            right: merge.theirs,
            leftSide: Side(name: "You", role: "not saved"),
            rightSide: right,
            resultRole: "your tab after Apply",
            applyNote: "Where nothing was picked, the Result keeps the lines from before \(change).",
            takesNonConflicting: true
        )
    }
}

/// The Merge… editor: the left and right versions of a conflicted file read-only, the result between them to
/// take changes into and edit by hand; Apply hands the result back.
///
/// It knows neither git nor where the versions came from: the caller reads them, writes the result and
/// marks the file resolved.
@MainActor
package enum MergeEditor {
    /// Shows the editor over `window`; it closes itself before calling back.
    ///
    /// - Parameters:
    ///   - input: The versions and their names.
    ///   - window: The window to show it over.
    ///   - onApply: Gets the result's text on Apply, after the question when changes were left unaccepted.
    ///   - onCancel: Runs on Cancel, and on Esc outside the result; nothing is asked.
    /// - Returns: The dialog, to close it from outside.
    @discardableResult
    package static func show(
        _ input: MergeEditorInput,
        in window: NSWindow,
        onApply: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) -> DialogView {
        let body = MergeEditorBody(input)
        let acceptLeft = ChromeButton("Accept left", style: .secondary)
        let acceptRight = ChromeButton("Accept right", style: .secondary)
        let cancel = ChromeButton("Cancel", style: .plain)
        let apply = ChromeButton("Apply", style: .primary)
        let name = (input.path as NSString).lastPathComponent
        let dialog = DialogView(
            title: "Merge \(name)",
            accessory: MergeEditorAccessory(path: input.path, tag: input.tag),
            width: MergeEditorMetrics.width,
            body: body,
            hint: [.confirm("apply"), .cancel],
            buttons: [cancel, apply],
            leadingButtons: [acceptLeft, acceptRight],
            sizeKey: .mergeEditor
        )
        // Return breaks a line of the result; ⌘Return applies.
        dialog.requiresCommandForDefault = true
        dialog.hintBesideLeadingButtons = true
        var finished = false
        let finish: (String?) -> Void = { [weak dialog] text in
            guard !finished else { return }
            finished = true
            dialog?.close()
            if let text { onApply(text) } else { onCancel() }
        }
        let applyResult: () -> Void = { [weak body, weak dialog] in
            guard let body, let window = dialog?.window else { return }
            guard let question = body.model.applyQuestion else { return finish(body.model.resultText) }
            MergeApplyQuestion.ask(question, note: input.applyNote, in: window) { finish(body.model.resultText) }
        }
        acceptLeft.onPress = { [weak body] in body?.acceptWhole(.left) }
        acceptRight.onPress = { [weak body] in body?.acceptWhole(.right) }
        cancel.onPress = { finish(nil) }
        dialog.onCancel = { finish(nil) }
        apply.onPress = applyResult
        dialog.onDefault = applyResult
        dialog.show(in: window, focus: body.textView)
        return dialog
    }
}

/// The question Apply asks while a change is left unaccepted: what the result keeps there.
@MainActor
private enum MergeApplyQuestion {
    static func ask(_ title: String, note: String, in window: NSWindow, onApply: @escaping () -> Void) {
        let text = TextLabel(note, style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
        let cancel = ChromeButton("Cancel", style: .plain)
        let apply = ChromeButton("Apply anyway", style: .primary)
        let dialog = DialogView(
            title: title,
            width: MergeEditorMetrics.questionWidth,
            body: TextDialogBody([text]),
            hint: [.confirm("apply"), .cancel],
            buttons: [cancel, apply]
        )
        dialog.requiresCommandForDefault = true
        let close: () -> Void = { [weak dialog] in dialog?.close() }
        let confirm: () -> Void = { [weak dialog] in
            dialog?.close()
            onApply()
        }
        cancel.onPress = close
        dialog.onCancel = close
        apply.onPress = confirm
        dialog.onDefault = confirm
        dialog.show(in: window)
    }
}

extension MergeEditorMetrics {
    /// The question Apply asks: 440 wide.
    static let questionWidth = Scale.length(440)
}
