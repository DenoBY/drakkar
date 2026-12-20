import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The window of a Drakkar older than its data, the app's only one: the kit's dialog in a window of its own, with
/// nothing behind it, that updates Drakkar or quits it.
///
/// Quit stands in every state where the update window has Later or Hide: the update cannot wait. Esc does nothing.
@MainActor
package final class UpdateRequiredWindow {
    private let model: UpdateRequired
    private let dataPath: String
    private let panel = DialogWindow()
    private var loop: ObservationLoop?
    private var shown: UpdatePhase?
    private var dialog: DialogView?
    private weak var progress: ProgressBody?

    /// Creates the window of `model` over the data at `dataPath`, such as `~/Library/Application Support/Drakkar`.
    package init(model: UpdateRequired, dataPath: String) {
        self.model = model
        self.dataPath = dataPath
    }

    /// The window on screen.
    package var window: NSWindow { panel }

    /// Shows the window in the middle of the screen, the app made active when `activating`.
    package func show(activating: Bool) {
        loop = ObservationLoop { [weak self] in self?.render() }
        panel.center()
        if activating { NSApp.activate() }
        panel.makeKeyAndOrderFront(nil)
    }

    private func render() {
        let phase = model.phase
        if let shown, Self.sameDialog(shown, phase) {
            if case .downloading(_, let progress) = phase { self.progress?.show(progress) }
            self.shown = phase
            return
        }
        shown = phase
        let made = makeDialog(phase)
        dialog?.removeFromSuperview()
        dialog = made
        panel.show(made)
    }

    /// True when `old` and `new` draw the same dialog: only a download's progress moved.
    private static func sameDialog(_ old: UpdatePhase, _ new: UpdatePhase) -> Bool {
        if case .downloading(let was, let before) = old, case .downloading(let now, let after) = new {
            return was == now && (before == nil) == (after == nil)
        }
        return old == new
    }

    // MARK: - States

    private func makeDialog(_ phase: UpdatePhase) -> DialogView {
        switch phase {
        case .idle:
            let why = TextLabel(
                "Drakkar’s data on this Mac was written by a newer version. This version stops here so it doesn’t "
                    + "damage it.",
                style: DesignTokens.Text.body,
                color: Theme.Color.textBody
            ).wraps()
            let path = TextLabel(dataPath, style: DesignTokens.Text.monoRow, color: Theme.Color.textPrimary).wraps()
            return dialog(
                "Update Drakkar to continue",
                parts: [why, path],
                confirm: Confirm("update", "Update") { [model] in model.update() }
            )
        case .checking:
            return dialog("Checking for updates…", parts: [SpinnerLine("Asking drakkar.run for a newer version")])
        case .available(let offer), .downloading(let offer, _):
            let body = ProgressBody()
            var progress: UpdateProgress?
            if case .downloading(_, let shown) = phase { progress = shown }
            body.show(progress ?? UpdateProgress(received: 0, expected: offer.size))
            self.progress = body
            return dialog("Downloading Drakkar \(offer.version)", parts: [body])
        case .ready(let offer):
            return dialog(
                "Drakkar \(offer.version) is ready",
                parts: [DotLine("Downloaded and checked. Drakkar restarts and opens your projects.")],
                confirm: Confirm("restart", "Restart to update") { [model] in model.restart() }
            )
        case .upToDate:
            let none = TextLabel(
                "drakkar.run has nothing newer than \(model.currentVersion) yet. The data needs the version that wrote "
                    + "it: check again once it is out.",
                style: DesignTokens.Text.body,
                color: Theme.Color.textBody
            ).wraps()
            return dialog(
                "No newer version yet",
                parts: [none],
                confirm: Confirm("check again", "Check again") { [model] in model.update() }
            )
        case .checkFailed(let reason):
            return failure("Could not check for updates", reason, fix: "Check the connection, then retry.")
        case .downloadFailed(let offer, let reason, _):
            return failure("Could not download Drakkar \(offer.version)", reason, fix: "Retry downloads it again.")
        case .installFailed(let offer, let problem):
            return failure("Could not install Drakkar \(offer.version)", problem.sentence, fix: problem.retry)
        }
    }

    private func failure(_ title: String, _ reason: String, fix: String) -> DialogView {
        let box = ConnectionProblemBox()
        box.show(message: reason, fix: fix)
        return dialog(title, parts: [box], confirm: Confirm("retry", "Retry") { [model] in model.update() })
    }

    /// A dialog with Quit, and the primary button `confirm` names, which Return presses too.
    private func dialog(
        _ title: String,
        parts: [NSView],
        confirm: Confirm? = nil
    ) -> DialogView {
        let quit = ChromeButton("Quit", style: .plain)
        quit.onPress = { NSApp.terminate(nil) }
        var buttons = [quit]
        var hint: [DialogHint] = [.key(KeyHint("⌘Q", "quit"))]
        if let confirm {
            let primary = ChromeButton(confirm.title, style: .primary)
            primary.onPress = confirm.run
            buttons.append(primary)
            hint.insert(.confirm(confirm.hint), at: 0)
        }
        let installed = TextLabel(
            "you have \(model.currentVersion)",
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted
        )
        let dialog = DialogView(
            title: title,
            accessory: installed,
            width: UpdateWindowMetrics.width,
            body: TextDialogBody(parts),
            hint: hint,
            buttons: buttons
        )
        dialog.accessoryAtEnd = true
        dialog.onDefault = confirm?.run
        return dialog
    }
}

/// The primary button of a state, and the word of the key hint for Return, which presses it too.
private struct Confirm {
    var hint: String
    var title: String
    var run: () -> Void

    init(_ hint: String, _ title: String, run: @escaping () -> Void) {
        self.hint = hint
        self.title = title
        self.run = run
    }
}

/// A borderless window that is the dialog it holds, with the kit's `shadow-menu` drawn around it.
private final class DialogWindow: NSWindow {
    private let shadowCaster = Surface(cornerRadius: DesignTokens.Radius.lg)

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        appearance = NSAppearance(named: .darkAqua)
        shadowCaster.dropShadow = DesignTokens.Shadow.menu
        let content = FlippedView()
        content.addSubview(shadowCaster)
        contentView = content
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// Puts `dialog` in the window, sized to it, its top edge where it was.
    func show(_ dialog: DialogView) {
        let room = MenuShadowPanel.room
        let size = dialog.naturalSize
        let content = NSRect(
            x: 0,
            y: 0,
            width: size.width + room.left + room.right,
            height: size.height + room.top + room.bottom
        )
        var frame = frameRect(forContentRect: content)
        if isVisible {
            frame.origin = NSPoint(x: self.frame.minX, y: self.frame.maxY - frame.height)
        }
        setFrame(frame, display: false)
        let card = NSRect(x: room.left, y: room.top, width: size.width, height: size.height)
        shadowCaster.frame = card
        dialog.frame = card
        contentView?.addSubview(dialog)
        makeFirstResponder(dialog)
    }
}
