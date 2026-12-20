import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the update window: 520 wide, the progress bar 4 tall over its line 6 below, the box's note 22 in.
private enum UpdateWindowMetrics {
    static let width = Scale.length(520)
    static let barHeight: CGFloat = 4
    static let barGap = DesignTokens.Space.s6
    static let progressLine = CGFloat(DesignTokens.Text.monoSmall.lineHeight)
    static let boxNoteIndent = Metrics.checkboxSize + DesignTokens.Space.s8
    static let boxNoteGap: CGFloat = DesignTokens.Space.s2
    static let spinner: CGFloat = 12
}

/// Drakkar's update window, one dialog for every state of an update: checking, the update found with its notes,
/// the download, ready to restart, up to date, and a check or download that failed.
///
/// It stands over the window in front while ``AppUpdates/isWindowShown``, and is built anew when the state changes;
/// a download's progress moves in place.
@MainActor
final class UpdateWindow {
    private let updates: AppUpdates
    private let store: AppStore
    /// Opens Settings › General, where the window's box is the update switch.
    var openGeneralSettings: () -> Void = {}
    private var loop: ObservationLoop?
    private var dialog: DialogView?
    private var shown: Look?
    private var requestsSeen = 0
    private weak var progress: ProgressBody?
    private weak var watchedWindow: NSWindow?
    private var windowClose: (any NSObjectProtocol)?

    /// What a dialog shows, so a change to anything else keeps it.
    private struct Look: Equatable {
        var phase: UpdatePhase
        var busy: [BusyPlace]
        var note: String?
        var tasks: Int
    }

    init(updates: AppUpdates, store: AppStore) {
        self.updates = updates
        self.store = store
    }

    func start() {
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    private func render() {
        guard updates.isWindowShown else {
            close()
            return
        }
        let requests = updates.windowRequests
        var look = Look(
            phase: updates.phase,
            busy: [],
            note: nil,
            tasks: 0
        )
        if case .ready = look.phase, store.shouldConfirmQuit {
            look.busy = store.busyPlaces
            look.note = store.workingCopiesNote
            look.tasks = store.activities.running.count
        }
        let asked = requests != requestsSeen
        requestsSeen = requests
        if let dialog, dialog.window != nil, let shown, Self.sameDialog(shown, look) {
            if case .downloading(_, let progress) = look.phase { self.progress?.show(progress) }
            self.shown = look
            if asked { dialog.window?.makeKeyAndOrderFront(nil) }
            return
        }
        let window = dialog?.window ?? AppScreens.frontWindow
        var wasReady = false
        if case .ready = shown?.phase { wasReady = true }
        close()
        guard let window else { return }
        // Whose work runs in the agents' copies takes a look at the processes, once as Ready opens: the look changes
        // what the window lists, and a look on each change would never end.
        if case .ready = look.phase, !wasReady, store.hasAgentCopies {
            Task { await store.refreshWorkingCopies(timeout: .seconds(1)) }
        }
        let made = makeDialog(look)
        dialog = made
        shown = look
        if asked { window.makeKeyAndOrderFront(nil) }
        made.show(in: window)
        followClose(of: window)
    }

    /// Hides the update window with the window it stands over: a notice would otherwise wait for a window that is gone.
    private func followClose(of window: NSWindow) {
        guard window !== watchedWindow else { return }
        if let windowClose { NotificationCenter.default.removeObserver(windowClose) }
        watchedWindow = window
        windowClose = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.watchedWindow = nil
                self?.updates.hideWindow()
            }
        }
    }

    /// True when `old` and `new` draw the same dialog: only a download's progress moved.
    private static func sameDialog(_ old: Look, _ new: Look) -> Bool {
        if case .downloading(let was, let before) = old.phase, case .downloading(let now, let after) = new.phase {
            return was == now && (before == nil) == (after == nil)
        }
        return old == new
    }

    private func close() {
        dialog?.close()
        dialog = nil
        shown = nil
    }

    // MARK: - States

    private func makeDialog(_ look: Look) -> DialogView {
        let installed = "you have \(updates.currentVersion)"
        switch look.phase {
        case .idle, .checking:
            return checking(installed)
        case .upToDate:
            return dialog(
                "You’re up to date",
                accessory: "Drakkar \(updates.currentVersion)",
                parts: [DotLine("Drakkar \(updates.currentVersion) is the newest version.")],
                hint: [.confirm("close")],
                buttons: [button("OK", .primary) { [updates] in updates.hideWindow() }],
                cancel: { [updates] in updates.hideWindow() },
                confirm: { [updates] in updates.hideWindow() }
            )
        case .available(let offer):
            return available(offer, installed: installed, automatic: store.settings.checkForUpdates)
        case .downloading(let offer, let progress):
            return downloading(offer, progress: progress, installed: installed)
        case .ready(let offer):
            return ready(offer, look: look, installed: installed)
        case .checkFailed(let reason):
            let problem = ConnectionProblemBox()
            problem.show(
                message: reason,
                fix: "Check the connection, then retry. With automatic updates on, Drakkar also checks once a day."
            )
            return dialog(
                "Could not check for updates",
                accessory: installed,
                parts: [problem],
                hint: [.confirm("retry"), .close],
                buttons: [
                    button("Close", .plain) { [updates] in updates.hideWindow() },
                    button("Retry", .primary) { [updates] in updates.retry() },
                ],
                cancel: { [updates] in updates.hideWindow() },
                confirm: { [updates] in updates.retry() }
            )
        case .downloadFailed(let offer, let reason, _):
            let problem = ConnectionProblemBox()
            problem.show(
                message: reason,
                fix: "Retry downloads it again. Drakkar \(updates.currentVersion) keeps working meanwhile."
            )
            return dialog(
                "Could not download Drakkar \(offer.version)",
                accessory: installed,
                parts: [problem],
                hint: [.confirm("retry"), .key(KeyHint("Esc", "later"))],
                buttons: [
                    button("Later", .plain) { [updates] in updates.later() },
                    button("Retry", .primary) { [updates] in updates.retry() },
                ],
                cancel: { [updates] in updates.later() },
                confirm: { [updates] in updates.retry() }
            )
        case .installFailed(let offer, let problem):
            let box = ConnectionProblemBox()
            box.show(
                message: problem.sentence,
                fix: "\(problem.retry) Drakkar \(updates.currentVersion) keeps working meanwhile."
            )
            return dialog(
                "Could not install Drakkar \(offer.version)",
                accessory: installed,
                parts: [box],
                hint: [.confirm("retry"), .close],
                buttons: [
                    button("Close", .plain) { [updates] in updates.hideWindow() },
                    button("Retry", .primary) { [updates] in updates.retry() },
                ],
                cancel: { [updates] in updates.hideWindow() },
                confirm: { [updates] in updates.retry() }
            )
        }
    }

    private func checking(_ installed: String) -> DialogView {
        dialog(
            "Checking for updates…",
            accessory: installed,
            parts: [SpinnerLine("Asking drakkar.run for a newer version")],
            hint: [.cancel],
            buttons: [button("Cancel", .plain) { [updates] in updates.cancel() }],
            cancel: { [updates] in updates.cancel() },
            confirm: nil
        )
    }

    private func available(_ offer: UpdateOffer, installed: String, automatic: Bool) -> DialogView {
        let box = Checkbox("Download and install updates automatically", isOn: automatic)
        box.onChange = { [updates] isOn in updates.setAutomatic(isOn) }
        let switchNote = LinkedLine([
            .text("The same switch as "),
            .link("Settings › General › Check for updates automatically") { [weak self] in
                self?.openGeneralSettings()
            },
            .text("."),
        ])
        var parts: [NSView] = []
        if !offer.notes.isEmpty { parts.append(ReleaseNotesView(offer.notes)) }
        parts.append(releaseMetaLine(offer, size: true))
        parts.append(BoxWithNote(box: box, note: switchNote))
        return dialog(
            "Drakkar \(offer.version) is available",
            accessory: installed,
            parts: parts,
            hint: [.confirm("install"), .key(KeyHint("Esc", "later"))],
            buttons: [
                button("Skip this version", .plain) { [updates] in updates.skip() },
                button("Later", .secondary) { [updates] in updates.later() },
                button("Install update", .primary) { [updates] in updates.install() },
            ],
            cancel: { [updates] in updates.later() },
            confirm: { [updates] in updates.install() }
        )
    }

    private func downloading(_ offer: UpdateOffer, progress: UpdateProgress?, installed: String) -> DialogView {
        let body = ProgressBody()
        body.show(progress)
        self.progress = body
        var buttons = [button("Hide", .plain) { [updates] in updates.hideWindow() }]
        // A background download tells no progress and has nothing to cancel it by.
        if progress != nil {
            buttons.append(button("Cancel download", .secondary) { [updates] in updates.cancel() })
        }
        return dialog(
            "Downloading Drakkar \(offer.version)",
            accessory: installed,
            parts: [body],
            hint: [.key(KeyHint("Esc", "hide"))],
            buttons: buttons,
            cancel: { [updates] in updates.hideWindow() },
            confirm: nil
        )
    }

    private func ready(_ offer: UpdateOffer, look: Look, installed: String) -> DialogView {
        var parts: [NSView] = [DotLine("Downloaded and checked. Drakkar restarts and reopens your projects and tabs.")]
        let busy = !look.busy.isEmpty || look.note != nil || look.tasks > 0
        if busy {
            parts += BusyAgentsDialog.parts(
                look.busy,
                consequence: UpdateRestart.consequence(places: look.busy, note: look.note, tasks: look.tasks),
                note: look.note,
                tasks: store.activities.running
            )
        }
        return dialog(
            "Drakkar \(offer.version) is ready",
            accessory: installed,
            parts: parts,
            hint: [.confirm("restart"), .key(KeyHint("Esc", "later"))],
            buttons: [
                button("Later", .plain) { [updates] in updates.later() },
                button("Restart to update", busy ? .destructive : .primary) { [updates] in updates.restart() },
            ],
            cancel: { [updates] in updates.later() },
            confirm: { [updates] in updates.restart() }
        )
    }

    // MARK: - Building

    // swiftlint:disable:next function_parameter_count
    private func dialog(
        _ title: String,
        accessory: String,
        parts: [NSView],
        hint: [DialogHint],
        buttons: [ChromeButton],
        cancel: @escaping () -> Void,
        confirm: (() -> Void)?
    ) -> DialogView {
        let version = TextLabel(accessory, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        let dialog = DialogView(
            title: title,
            accessory: version,
            width: UpdateWindowMetrics.width,
            body: TextDialogBody(parts),
            hint: hint,
            buttons: buttons
        )
        dialog.accessoryAtEnd = true
        dialog.onCancel = cancel
        dialog.onDefault = confirm
        return dialog
    }

    private func button(_ title: String, _ style: ChromeButton.Style, _ run: @escaping () -> Void) -> ChromeButton {
        let button = ChromeButton(title, style: style)
        button.onPress = run
        return button
    }
}

/// `● Drakkar 0.1.3 is the newest version.`: a green dot before a line of the body.
private final class DotLine: FlippedView, DialogBody {
    private let dot = StatusDotView(.done, diameter: Metrics.dotLarge)
    private let label: TextLabel

    init(_ text: String) {
        label = TextLabel(text, style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
        super.init(frame: .zero)
        addSubview(dot)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var textX: CGFloat { Metrics.dotLarge + DesignTokens.Space.s8 }

    func height(forWidth width: CGFloat) -> CGFloat {
        label.fittingHeight(width: max(0, width - textX))
    }

    override func layout() {
        super.layout()
        let line = CGFloat(DesignTokens.Text.body.lineHeight)
        let side = Metrics.dotLarge
        dot.frame = NSRect(x: 0, y: (line - side) / 2, width: side, height: side)
        label.frame = NSRect(x: textX, y: 0, width: max(0, bounds.width - textX), height: bounds.height)
    }
}

/// The system's small spinner before a line, while the check runs.
private final class SpinnerLine: FlippedView {
    private let spinner = NSProgressIndicator()
    private let label: TextLabel

    init(_ text: String) {
        label = TextLabel(text, style: DesignTokens.Text.body, color: Theme.Color.textBody)
        super.init(frame: .zero)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.isDisplayedWhenStopped = false
        spinner.startAnimation(nil)
        addSubview(spinner)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        NSSize(width: 0, height: CGFloat(DesignTokens.Text.body.lineHeight))
    }

    override func layout() {
        super.layout()
        let side = UpdateWindowMetrics.spinner
        spinner.frame = NSRect(x: 0, y: (bounds.height - side) / 2, width: side, height: side)
        let x = side + DesignTokens.Space.s8
        place(label, x: x, height: bounds.height, width: max(0, bounds.width - x))
    }
}

/// The download's bar over `76.2 MB of 141.4 MB`.
private final class ProgressBody: FlippedView {
    private let bar = ActivityBar(track: Theme.Color.surfacePressed, fill: Theme.Color.accent)
    private let size = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    init() {
        super.init(frame: .zero)
        [bar, size].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows how far the download got; `nil` runs the bar while a background download tells nothing.
    func show(_ progress: UpdateProgress?) {
        bar.fraction = progress.map { $0.fraction ?? 0 }
        size.stringValue = progress?.text ?? ""
        needsLayout = true
    }

    override var fittingSize: NSSize {
        NSSize(
            width: 0,
            height: UpdateWindowMetrics.barHeight + UpdateWindowMetrics.barGap + UpdateWindowMetrics.progressLine
        )
    }

    override func layout() {
        super.layout()
        bar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: UpdateWindowMetrics.barHeight)
        let top = UpdateWindowMetrics.barHeight + UpdateWindowMetrics.barGap
        let line = UpdateWindowMetrics.progressLine
        place(size, x: 0, top: top, height: line, width: size.fittingWidth)
    }
}

/// The automatic updates box, and under it, in line with its words, what the box is.
private final class BoxWithNote: FlippedView {
    private let box: Checkbox
    private let note: LinkedLine

    init(box: Checkbox, note: LinkedLine) {
        self.box = box
        self.note = note
        super.init(frame: .zero)
        addSubview(box)
        addSubview(note)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        NSSize(
            width: 0,
            height: box.fittingSize.height + UpdateWindowMetrics.boxNoteGap + note.fittingSize.height
        )
    }

    override func layout() {
        super.layout()
        let boxHeight = box.fittingSize.height
        box.frame = NSRect(x: 0, y: 0, width: min(box.fittingSize.width, bounds.width), height: boxHeight)
        let indent = UpdateWindowMetrics.boxNoteIndent
        note.frame = NSRect(
            x: indent,
            y: boxHeight + UpdateWindowMetrics.boxNoteGap,
            width: max(0, bounds.width - indent),
            height: note.fittingSize.height
        )
    }
}
