import AppKit
import DrakkarCore
import DrakkarState
import SwiftUI

/// The Workspace settings of a project, as a card over its window (`Settings.dc.html`, picture 2).
///
/// Drakkar's own settings are saved when the card closes, by Done or Ask claude to set up; Cancel and Esc discard the edits.
/// Edits `.drakkar/workspace.json` took over from keep the card open with Reload.
@MainActor
final class WorkspaceSettingsSheet {
    private let form: WorkspaceSettingsForm
    private let card: WorkspaceSettingsCard
    private var hosting: NSHostingView<AnyView>?
    private weak var host: OverlayHost?
    private var loop: ObservationLoop?
    private var reloadLoop: ObservationLoop?
    /// The caller does not hold the sheet, yet its buttons run through it until it closes.
    private var openSelf: WorkspaceSettingsSheet?
    private let askClaude: (ProjectStore) -> Void

    /// Creates the card for `project`.
    ///
    /// - Parameters:
    ///   - project: The project whose settings it edits.
    ///   - askClaude: Types the setup request into the project's claude; the card has closed by then.
    init(project: ProjectStore, askClaude: @escaping (ProjectStore) -> Void) {
        form = WorkspaceSettingsForm(project: project)
        card = WorkspaceSettingsCard()
        self.askClaude = askClaude
        card.onCancel = { [weak self] in self?.close(saving: false) }
    }

    /// Shows the card over `window`.
    func show(in window: NSWindow) {
        guard let host = OverlayHost.of(window) else { return }
        self.host = host
        openSelf = self
        host.present(card, scrim: true, dismissOnOutsideClick: nil, focus: card)
        // The card grows with the copy list and shrinks to fit a short window.
        loop = ObservationLoop { [weak self] in self?.render() }
        reloadLoop = ObservationLoop { [weak self] in
            guard let self, let project = form.project else { return }
            _ = project.workspaceConfigRevision
            form.diskChanged()
        }
    }

    /// Sizes the card to its content, at most the window less a margin; the body scrolls beyond that.
    private func render() {
        guard let host else { return }
        // A copy of the content that does not scroll tells the height it wants; reading the form here
        // makes the loop run again when a line or a pattern is added.
        _ = (form.setup, form.teardown, form.copy, form.snapshot, form.matches, form.languageServersAllowed)
        let ideal = NSHostingView(rootView: view(scrolls: false)).fittingSize.height
        let height = min(ideal, host.bounds.height - WorkspaceSettingsMetrics.windowMargin)
        let width = min(WorkspaceSettingsMetrics.width, host.bounds.width - WorkspaceSettingsMetrics.windowMargin)
        if hosting == nil {
            let hosting = NSHostingView(rootView: view(scrolls: true))
            hosting.sizingOptions = []
            card.addSubview(hosting)
            self.hosting = hosting
        }
        card.frame = NSRect(
            x: ((host.bounds.width - width) / 2).rounded(),
            y: ((host.bounds.height - height) / 2).rounded(),
            width: width,
            height: height
        )
        hosting?.frame = card.bounds
    }

    private func view(scrolls: Bool) -> AnyView {
        AnyView(
            WorkspaceSettingsView(
                form: form,
                scrolls: scrolls,
                done: { [weak self] in self?.close(saving: true) },
                cancel: { [weak self] in self?.close(saving: false) },
                askClaude: { [weak self] in self?.ask() },
                addFiles: { [weak self] in self?.addFiles() },
                reload: { [weak self] in self?.form.reloadFromFile() }
            )
        )
    }

    private func close(saving: Bool) {
        // The repository's file took over: the card stays open and says so.
        if saving, !form.save() { return }
        loop = nil
        reloadLoop = nil
        host?.dismiss(card)
        host = nil
        openSelf = nil
    }

    private func ask() {
        let project = form.project
        guard form.save() else { return }
        close(saving: false)
        if let project { askClaude(project) }
    }

    private func addFiles() {
        guard let window = card.window, let root = form.project?.project.root else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.showsHiddenFiles = true
        panel.directoryURL = root
        panel.message = "Choose untracked files or folders to copy into new workspaces"
        panel.prompt = "Add"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in self?.form.addCopy(urls) }
        }
    }
}

/// The card's frame: chrome surface, control border, large corners; Esc closes it.
private final class WorkspaceSettingsCard: Surface {
    var onCancel: (() -> Void)?

    init() {
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var acceptsFirstResponder: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    // Closing the window discards the edits as Cancel does; the sheet holds itself until it closes.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard let window else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowWillClose),
            name: NSWindow.willCloseNotification,
            object: window
        )
    }

    @objc private func windowWillClose() {
        onCancel?()
    }
}
