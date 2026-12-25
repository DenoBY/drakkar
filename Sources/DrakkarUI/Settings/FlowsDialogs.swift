import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the Flows dialogs: cards 480 wide.
private enum FlowsDialogMetrics {
    static let width = Scale.length(480)
}

/// Shows the dialogs of Settings › Flows over the Settings window, one at a time, as
/// ``FlowsPageState/pendingDialog`` names them.
///
/// A dialog belongs to the window, not to the page: it stays up while the window is closed or
/// minimised and is there when it opens again; a dialog asked for meanwhile comes once the one shown is answered.
final class FlowsDialogs {
    private struct Shown {
        var dialog: FlowsDialog
        var view: DialogView
        var focus: NSView
    }

    /// The buttons and keys of a dialog besides Cancel and Esc.
    private struct Action {
        var button: ChromeButton
        /// Return runs it too.
        var onReturn = true
        /// Gets the text of the dialog's field, empty for a dialog without one.
        var run: (String) -> Void
    }

    private let model: SettingsModel
    private weak var window: NSWindow?
    private var shown: Shown?
    private var loop: ObservationLoop?

    /// Starts showing the dialogs of `model` in `window`, whose content view is already set.
    init(model: SettingsModel, window: NSWindow) {
        self.model = model
        self.window = window
        loop = ObservationLoop { [weak self] in self?.update() }
    }

    /// Gives the focus back to the dialog shown, as the window comes to the front again.
    func focus() {
        guard let shown, let window else { return }
        window.makeFirstResponder(shown.focus)
    }

    private func update() {
        guard let pending = model.flowsPage.pendingDialog, shown == nil else { return }
        show(pending)
    }

    // MARK: - Dialogs

    private func show(_ dialog: FlowsDialog) {
        let state = model.flowsPage
        let flows = model.app.flows
        switch dialog {
        case .deleteFlow(let slug):
            present(
                dialog,
                title: "Delete the flow “\(flows.flow(slug)?.name ?? slug)”?",
                parts: [
                    Self.text("Its projects go back to the default flow."),
                    Self.note("Its files are kept in the history."),
                ],
                hint: [.confirm("delete"), .cancel],
                requiresCommand: true,
                action: Action(button: ChromeButton("Delete", style: .destructive)) { [model] _ in
                    model.flowDialogs.deleteFlow(slug)
                }
            )
        case .deleteGroup(let ref):
            let flow = flows.flow(ref.flow)
            let lines = flow.map { flow in flow.lines.filter { $0.group == ref.group }.count } ?? 0
            present(
                dialog,
                title: "Delete the group “\(flow?.group(ref.group)?.name ?? ref.group)” and its lines?",
                parts: [
                    Self.text(Self.linesGoing(lines)),
                    Self.note("Their texts stay in the history. Ungroup keeps the lines instead."),
                ],
                hint: [.confirm("delete"), .cancel],
                requiresCommand: true,
                action: Action(button: ChromeButton("Delete", style: .destructive)) { [model] _ in
                    model.flowDialogs.deleteGroup(ref)
                }
            )
        case .rename(let slug):
            let field = DialogTextField(text: state.newName, placeholder: "Name")
            present(
                dialog,
                title: "Rename flow",
                parts: [field],
                field: field,
                hint: [.confirm("rename"), .cancel],
                action: Action(button: ChromeButton("Rename", style: .primary)) { [model] text in
                    model.flowsPage.newName = text
                    model.flowDialogs.renameFlow(slug)
                }
            )
        }
    }

    /// Shows `dialog`; every button and key takes it down first, then does what it does.
    ///
    /// With `requiresCommand` only ⌘Return runs the action, as for a deletion.
    private func present(
        _ dialog: FlowsDialog,
        title: String,
        width: CGFloat = FlowsDialogMetrics.width,
        parts: [NSView],
        field: DialogTextField? = nil,
        hint: [DialogHint],
        requiresCommand: Bool = false,
        action: Action,
        onCancel: @escaping () -> Void = {}
    ) {
        guard let window else { return }
        let cancel = ChromeButton("Cancel", style: .plain)
        let view = DialogView(
            title: title,
            width: width,
            body: TextDialogBody(parts),
            hint: hint,
            buttons: [cancel, action.button]
        )
        view.requiresCommandForDefault = requiresCommand
        // Only the closure is kept, not `action`: its button holds `confirm`, which must not hold the button.
        let run = action.run
        let confirm: () -> Void = { [weak self, weak field] in
            // The field goes with the dialog, so its text is read first.
            let text = field?.text ?? ""
            self?.answer(dialog) { run(text) }
        }
        let dismiss: () -> Void = { [weak self] in self?.answer(dialog, then: onCancel) }
        cancel.onPress = dismiss
        view.onCancel = dismiss
        action.button.onPress = confirm
        if action.onReturn { view.onDefault = confirm }
        field?.onDefault = action.onReturn ? confirm : nil
        field?.onCancel = dismiss
        let focus = field?.focusView ?? view
        shown = Shown(dialog: dialog, view: view, focus: focus)
        view.show(in: window, focus: focus)
    }

    /// Takes the dialog down and its flag with it, so it does not come again, runs `action`, then
    /// shows the dialog waiting next.
    ///
    /// The waiting one is shown from here, not by the observation: while a dialog was up, only the
    /// flags up to the first one asked for were read, so the flag cleared here may not be watched.
    private func answer(_ dialog: FlowsDialog, then action: () -> Void) {
        guard let shown, shown.dialog == dialog else { return }
        self.shown = nil
        shown.view.close()
        model.flowsPage.close(dialog)
        action()
        update()
    }

    // MARK: - Parts

    /// The body of Delete group: how many lines go with it.
    private static func linesGoing(_ count: Int) -> String {
        switch count {
        case 0: "It has no lines."
        case 1: "1 line goes with it."
        default: "\(count) lines go with it."
        }
    }

    private static func text(_ text: String) -> TextLabel {
        TextLabel(text, style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
    }

    private static func note(_ text: String) -> TextLabel {
        TextLabel(text, style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    }
}
