import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the Flows dialogs: cards 480 wide, Allow 560; what a plugin runs in a mono block,
/// `padding: 8px 10px`.
private enum FlowsDialogMetrics {
    static let width = Scale.length(480)
    static let allowWidth = Scale.length(560)
    static let runsInsets = NSEdgeInsets(
        top: DesignTokens.Space.s8,
        left: DesignTokens.Space.s10,
        bottom: DesignTokens.Space.s8,
        right: DesignTokens.Space.s10
    )
}

/// Shows the dialogs of Settings › Flows over the Settings window, one at a time, as
/// ``FlowsPageState/pendingDialog`` names them.
///
/// A dialog belongs to the window, not to the page: it stays up while the window is closed or
/// minimised and is there when it opens again; a dialog asked for meanwhile, such as the Allow
/// question after a clone, comes once the one shown is answered.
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
        let dialect = flows.dialect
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
        case .deleteSet(let ref):
            let flow = flows.flow(ref.flow)
            let lines = flow.map { flow in flow.lines.filter { flow.setOf($0) == ref.set }.count } ?? 0
            present(
                dialog,
                title: "Delete the set “\(flow?.set(ref.set)?.name ?? ref.set)” and its lines?",
                parts: [
                    Self.text(Self.linesGoing(lines)),
                    Self.note("Their texts stay in the history. Delete set keeps the lines instead."),
                ],
                hint: [.confirm("delete"), .cancel],
                requiresCommand: true,
                action: Action(button: ChromeButton("Delete", style: .destructive)) { [model] _ in
                    model.flowDialogs.deleteSet(ref)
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
        case .gitImport(let slug):
            let field = DialogTextField(text: state.gitSource, placeholder: "URL or owner/repo")
            present(
                dialog,
                title: "Import a \(dialect.pluginKind) from git",
                parts: [
                    field,
                    Self.note(
                        "A repository with \(dialect.pluginManifest) at the top. Update pulls it again later."
                    ),
                ],
                field: field,
                hint: [.confirm("import"), .cancel],
                action: Action(button: ChromeButton("Import", style: .primary)) { [model] text in
                    model.flowsPage.gitSource = text
                    model.flowDialogs.importFromGit(into: slug)
                }
            )
        case .allow(let question):
            // Allow only by its button: Return must not let a plugin run on this Mac.
            present(
                dialog,
                title: question.title,
                width: FlowsDialogMetrics.allowWidth,
                parts: [RunsBlock(question.runs), Self.note(question.note(dialect: dialect))],
                hint: [.cancel],
                action: Action(button: ChromeButton("Allow", style: .primary), onReturn: false) { [model] _ in
                    model.flowDialogs.answer(question, allowing: true)
                },
                onCancel: { [model] in model.flowDialogs.answer(question, allowing: false) }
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

    /// The body of Delete set: how many lines go with the set.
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

/// What a plugin runs, a line each, in a mono block.
private final class RunsBlock: Surface, DialogBody {
    private let label: TextLabel

    init(_ text: String) {
        label = TextLabel(
            text,
            font: DesignTokens.Text.monoSmall.resized(to: DesignTokens.Text.small.size),
            color: Theme.Color.textPrimary
        )
        .wraps()
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.borderDivider,
            cornerRadius: DesignTokens.Radius.sm
        )
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var insets: NSEdgeInsets { FlowsDialogMetrics.runsInsets }

    func height(forWidth width: CGFloat) -> CGFloat {
        label.fittingHeight(width: width - insets.left - insets.right) + insets.top + insets.bottom
    }

    override func layout() {
        super.layout()
        label.frame = NSRect(
            x: insets.left,
            y: insets.top,
            width: bounds.width - insets.left - insets.right,
            height: bounds.height - insets.top - insets.bottom
        )
    }
}
