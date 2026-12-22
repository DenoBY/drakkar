import AppKit
import DrakkarCore
import DrakkarState
import DrakkarTerminal

/// Sizes of the window of a host's log: block R2 of the remote-mode draft (860 wide); a shell's tab, header and status
/// bar are the project window's.
enum HostLogWindowMetrics {
    static let defaultSize = NSSize(width: 860, height: 480)
    static let minimumSize = NSSize(width: 460, height: 240)
}

/// The window of Logs of Settings › Machines for a server no open project has a place on, `Drakkar log · dev-4`: only
/// the terminal that follows the host's log, no tab, header or status bar.
///
/// Closing the window ends the log's session there. One window per server: Logs again brings it forward. The same
/// window holds the shell of Open terminal on <server> of a move, `shell · dev-4` in the server's home, as a project
/// window's tab: its strip with the one tab, the pane's header and the status bar.
package final class HostLogWindowController: NSWindowController, NSWindowDelegate {
    private let pane: PaneModel
    /// The server's name when the window opened, for once its pane is closed.
    private let openedOn: String
    private let store: AppStore
    /// The log's panes, or the shells'.
    private let panes: HostLogPanes
    private let pool: TerminalPool
    private let content: HostLogContent
    private var loop: ObservationLoop?
    /// Told once the window closed, for whoever keeps it.
    package var onClose: (() -> Void)?

    /// Makes the window of the log of a server over its pane in the store's logs.
    package init(server: String, pane: PaneModel, store: AppStore, pool: TerminalPool, panes: HostLogPanes? = nil) {
        let panes = panes ?? store.serverPlaces.hostLogs
        self.pane = pane
        openedOn = server
        self.store = store
        self.pool = pool
        self.panes = panes
        let title = panes.title(on: server)
        content = HostLogContent(title: title, folder: panes.shownFolder, chrome: panes.program == .shell)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: HostLogWindowMetrics.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: true
        )
        window.title = title
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Theme.Color.surfaceTitlebar.nsColor
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.minSize = HostLogWindowMetrics.minimumSize
        super.init(window: window)
        window.delegate = self
        window.contentView = content
        content.onCloseTab = { [weak window] in window?.performClose(nil) }
        content.onRetry = { [weak self] in self?.retry() }
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    /// The server the window's pane is on, by its name now: a rename of the server keeps the window.
    package var server: String {
        panes.server(of: pane) ?? openedOn
    }

    private func retry() {
        panes.retry(server)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the window in front, in the middle of the screen the user works on the first time.
    package func comeForward() {
        guard let window else { return }
        if !window.isVisible {
            let screen = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame
            if let screen {
                window.setFrame(
                    NSRect(
                        x: (screen.midX - HostLogWindowMetrics.defaultSize.width / 2).rounded(),
                        y: (screen.midY - HostLogWindowMetrics.defaultSize.height / 2).rounded(),
                        width: min(HostLogWindowMetrics.defaultSize.width, screen.width),
                        height: min(HostLogWindowMetrics.defaultSize.height, screen.height)
                    ),
                    display: false
                )
            }
        }
        window.makeKeyAndOrderFront(nil)
        if let terminal = content.body.shownTerminal { window.makeFirstResponder(terminal) }
    }

    private func render() {
        // A server removed takes its log with it.
        let server = server
        guard store.machines.servers.contains(where: { $0.name == server }) else {
            closeSoon()
            return
        }
        guard let pane = panes.pane(of: server) else { return }
        let title = panes.title(on: server)
        if window?.title != title {
            window?.title = title
            content.title = title
        }
        _ = pane.generation
        if let failure = pane.launch.failure {
            content.body.show(.caret)
            content.showFailure(at: failure, because: pane.launch.serverFailure.flatMap { reason(of: $0) })
            if window?.isKeyWindow == true { window?.makeFirstResponder(content) }
            return
        }
        content.showFailure(at: nil, because: nil)
        let had = content.body.shownTerminal
        if let view = pool.hostLogTerminal(for: pane) {
            content.body.show(.terminal(view))
            if had !== view, window?.isKeyWindow == true { window?.makeFirstResponder(view) }
        } else {
            content.body.show(.caret)
        }
    }

    /// `dev-4: <the server's words>`, as a pane of a server says why its terminal did not start; `nil` for a failure
    /// a log does not have.
    private func reason(of failure: ServerStartFailure) -> String? {
        guard case .refused(let words) = failure else { return nil }
        return "\(server): \(words)"
    }

    /// Closes the window once the render that found its server gone is over: it closes from outside the loop.
    private func closeSoon() {
        Task { @MainActor [weak self] in self?.window?.close() }
    }

    package func windowWillClose(_ notification: Notification) {
        loop = nil
        panes.close(server)
        onClose?()
    }
}

/// The window inside: the terminal, under a shell's strip with its one tab and its pane's header and over its status
/// bar; a session that did not start says why under the terminal, with Retry, as a pane's terminal does.
private final class HostLogContent: FlippedView {
    let body = ScratchWindowBody()
    var onCloseTab: (() -> Void)?
    var onRetry: (() -> Void)?
    private let startStrip = ExitStrip(.serverStartFailed)
    private static let returnKey: UInt16 = 0x24
    private static let keypadEnter: UInt16 = 0x4C
    private let strip = Surface(background: Theme.Color.surfaceSidebar)
    private let tab = Surface(background: Theme.Color.surfaceTerminal)
    private let accentLine = Surface(background: Theme.Color.accent)
    private let tabIcon = IconView(.terminal, size: StripMetrics.icon, color: Theme.Color.textMuted)
    private let tabTitle: TextLabel
    private let close = ChromeButton(icon: .close, style: .tabClose)
    private let header = Surface(background: Theme.Color.surfaceSidebar)
    private let headerIcon = IconView(.terminal, size: PaneMetrics.shellIconSize, color: Theme.Color.textMuted)
    private let program = TextLabel("tail", font: DesignTokens.Text.small.nsFont, color: Theme.Color.textMuted)
    private let path: TextLabel
    private let statusBar = Surface(background: Theme.Color.surfaceTitlebar)
    private let location: TextLabel
    /// Whether the strip, the header and the status bar are there: a shell's window has them, the log's does not.
    private let chrome: Bool

    /// The tab's title, `shell · dev-4`.
    var title: String {
        get { tabTitle.stringValue }
        set {
            tabTitle.stringValue = newValue
            needsLayout = true
        }
    }

    init(title: String, folder: String, chrome: Bool) {
        tabTitle = TextLabel(title, font: DesignTokens.Text.body.nsFont, color: Theme.Color.textPrimary)
        path = TextLabel(folder, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        location = TextLabel(folder, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        self.chrome = chrome
        super.init(frame: .zero)
        strip.dividers = [.bottom]
        tab.dividers = [.right]
        statusBar.dividers = [.top]
        close.iconSize = StripMetrics.closeIcon
        close.toolTip = "Close tab"
        close.onPress = { [weak self] in self?.onCloseTab?() }
        [tabIcon, tabTitle, close, accentLine].forEach(tab.addSubview)
        strip.addSubview(tab)
        [headerIcon, program, path].forEach(header.addSubview)
        statusBar.addSubview(location)
        startStrip.isHidden = true
        startStrip.onPrimary = { [weak self] in self?.onRetry?() }
        (chrome ? [strip, header, body, startStrip, statusBar] : [body, startStrip]).forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the strip of a session that did not start at `date`, with the server's reason when it gave one; `nil`
    /// hides it.
    func showFailure(at date: Date?, because reason: String?) {
        let wasHidden = startStrip.isHidden
        startStrip.isHidden = date == nil
        if let date {
            startStrip.show(reason.map { .startFailed(at: date, because: $0) } ?? .startFailed(at: date))
            startStrip.toolTip = reason
        }
        if wasHidden != startStrip.isHidden { needsLayout = true }
    }

    override var acceptsFirstResponder: Bool { !startStrip.isHidden }

    // ↵ retries while the strip says so; the terminal takes the keys otherwise.
    override func keyDown(with event: NSEvent) {
        let isReturn = [Self.returnKey, Self.keypadEnter].contains(event.keyCode)
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard !startStrip.isHidden, isReturn, modifiers.isEmpty, !event.isARepeat else {
            super.keyDown(with: event)
            return
        }
        onRetry?()
    }

    override func layout() {
        super.layout()
        guard chrome else {
            let failedHeight = startStrip.isHidden ? 0 : PaneMetrics.exitStripHeight
            let bodyHeight = max(0, bounds.height - failedHeight)
            body.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bodyHeight)
            startStrip.frame = NSRect(x: 0, y: bodyHeight, width: bounds.width, height: failedHeight)
            return
        }
        typealias Dims = StripMetrics
        let width = bounds.width
        let stripHeight = Metrics.tabStripHeight
        strip.frame = NSRect(x: 0, y: 0, width: width, height: stripHeight)
        let titleWidth = tabTitle.fittingWidth
        let tabWidth = ceil(
            Dims.tabPadding + Dims.glyphColumn + DesignTokens.Space.s8 + titleWidth + Dims.closeGap + Dims.closeButton
                + Dims.closeRightPadding
        )
        tab.frame = NSRect(x: 0, y: 0, width: min(tabWidth, width), height: stripHeight)
        accentLine.frame = NSRect(x: 0, y: 0, width: tab.frame.width, height: Metrics.activeTabLine)
        tabIcon.frame = NSRect(
            x: Dims.tabPadding,
            y: (stripHeight - Dims.icon) / 2,
            width: Dims.icon,
            height: Dims.icon
        )
        let titleX = Dims.tabPadding + Dims.glyphColumn + DesignTokens.Space.s8
        tab.place(tabTitle, x: titleX, height: stripHeight, width: titleWidth)
        close.frame = NSRect(
            x: tab.frame.width - Dims.closeRightPadding - Dims.closeButton,
            y: (stripHeight - Dims.closeButton) / 2,
            width: Dims.closeButton,
            height: Dims.closeButton
        )

        let headerHeight = Metrics.paneHeaderHeight
        header.frame = NSRect(x: 0, y: stripHeight, width: width, height: headerHeight)
        var x = DesignTokens.Space.s12
        let side = PaneMetrics.shellIconSize
        headerIcon.frame = NSRect(x: x, y: (headerHeight - side) / 2, width: side, height: side)
        x += side + DesignTokens.Space.s8
        header.place(program, x: x, height: headerHeight, width: program.fittingWidth)
        x += program.fittingWidth + DesignTokens.Space.s8
        header.place(path, x: x, height: headerHeight, width: max(0, width - x - DesignTokens.Space.s12))

        let barHeight = Metrics.statusBarHeight
        statusBar.frame = NSRect(x: 0, y: bounds.height - barHeight, width: width, height: barHeight)
        let padding = Metrics.statusBarPadding
        statusBar.place(location, x: padding, height: barHeight, width: max(0, width - padding * 2))
        let top = stripHeight + headerHeight
        let failedHeight = startStrip.isHidden ? 0 : PaneMetrics.exitStripHeight
        let bodyHeight = max(0, bounds.height - top - barHeight - failedHeight)
        body.frame = NSRect(x: 0, y: top, width: width, height: bodyHeight)
        startStrip.frame = NSRect(x: 0, y: top + bodyHeight, width: width, height: failedHeight)
    }
}
