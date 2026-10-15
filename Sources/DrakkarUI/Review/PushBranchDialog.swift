import AppKit
import DrakkarCore
import DrakkarState

/// Push branch of a `ws-N` workspace: its branch gets a name here and on origin, then goes there.
///
/// From `Git.dc.html`, worktrees block, part 3. A branch with a name is pushed without asking.
@MainActor
final class PushBranchDialog {
    private let dialog: DialogView
    private let nameField: BranchNameField
    private let push = FilledButton("Push", fill: Theme.Color.accent)
    private let workspace: WorkspaceModel
    private weak var store: ReviewStore?
    /// Runs once the dialog is gone, so its owner can let it go.
    var onClose: (() -> Void)?

    init(_ workspace: WorkspaceModel, proposal: BranchProposal, store: ReviewStore) {
        self.workspace = workspace
        self.store = store
        nameField = BranchNameField(
            type: proposal.type,
            name: proposal.name,
            current: proposal.current,
            types: store.project?.app?.settings.branchTypes ?? BranchName.defaultTypes,
            note: .push,
            noteGap: DesignTokens.Space.s12,
            workspace: workspace,
            store: store
        )
        let body = StackBody([
            .init(view: TextLabel("Name", style: DesignTokens.Text.small, color: Theme.Color.textMuted), gapBefore: 0),
            .init(view: nameField, gapBefore: DesignTokens.Space.s12),
        ])
        let cancel = DialogParts.cancel {}
        dialog = DialogView(
            title: "Push branch",
            accessory: TextLabel(proposal.current, style: DesignTokens.Text.monoSmall, color: Theme.Color.textBody),
            width: ReviewMetrics.pushDialogWidth,
            body: body,
            hint: "⌘↵ push · Esc cancel",
            buttons: [cancel, push]
        )
        cancel.onPress = { [weak self] in self?.close() }
        push.onPress = { [weak self] in self?.run() }
        push.toolTip = "Rename the branch, then git push -u origin (⌘↵)"
        dialog.onCancel = { [weak self] in self?.close() }
        dialog.onDefault = { [weak self] in self?.run() }
        dialog.requiresCommandForDefault = true
        nameField.onChange = { [weak self] in self?.update() }
        update()
    }

    func show(in window: NSWindow) {
        dialog.show(in: window, focus: nameField.field)
    }

    private func update() {
        push.isEnabled = nameField.problem == nil && store?.isRunning != true
        dialog.bodyDidResize()
    }

    private func close() {
        dialog.close()
        onClose?()
        onClose = nil
    }

    private func run() {
        guard let store, !store.isRunning, nameField.problem == nil else { return }
        let workspace = workspace
        let type = nameField.type
        let name = nameField.typedName
        push.isEnabled = false
        Task { [weak self] in
            let pushed = await store.renameAndPush(workspace, type: type, name: name)
            // A failure leaves the dialog open with its notice, to fix the name and push again.
            if pushed { self?.close() } else { self?.update() }
        }
    }
}
