import AppKit
import DrakkarCore
import DrakkarState
import SwiftUI

/// The Settings window (⌘,): its own window, every change applied at once, no OK or Cancel.
package final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let model: SettingsModel
    private let titleBar = AppTitleBar(title: "Settings")
    private let statusBar = AppStatusBar()
    private let content: NSHostingView<SettingsRootView>
    private var footer: ObservationLoop?
    private var flowsDialogs: FlowsDialogs?
    private var connectionsDialogs: ConnectionsDialogs?
    private var devicesDialog: DevicesDialog?
    private var removeMachine: MachineCard?
    private var useServer: MachineCard?
    private var removeLoop: ObservationLoop?
    private var automationMove: MachineCard?
    private var notices: NoticeStack?
    private let runningLinks = AutomationRunningLinks()

    /// Creates the window for `model`.
    package init(model: SettingsModel) {
        self.model = model
        content = NSHostingView(rootView: SettingsRootView(model: model))
        content.sizingOptions = []
        let window = AppWindow.make(
            size: SettingsMetrics.windowSize,
            minSize: SettingsMetrics.minimumSize,
            title: "Settings"
        )
        super.init(window: window)
        window.delegate = self
        model.window = window
        statusBar.showActivities(of: model.app.activities)
        let root = SettingsRootLayout(titleBar: titleBar, content: content, statusBar: statusBar)
        window.contentView = root
        let host = OverlayHost.of(window)
        host?.noticeBase = AppChromeMetrics.statusBarHeight + Metrics.noticeInset
        footer = ObservationLoop { [weak self] in
            guard let self else { return }
            self.statusBar.show(
                [
                    AppStatusBar.item(
                        self.model.page == .flows ? "Changes apply to new sessions" : "Changes apply right away"
                    )
                ],
                trailing: self.model.footerPath,
                leadingViews: self.runningLinks.views(model: self.model)
            )
            // The notices sit above the footer of a page that shows one: Delete and History stay in reach.
            let hasFooter =
                switch self.model.page {
                case .flows: true
                // An open file fills its pane: nothing stands under it.
                case .automations:
                    self.model.automationsPage.selection != nil && self.model.automationsPage.openFile == nil
                case .connections: !self.model.app.connections.snapshot.entries.isEmpty
                default: false
                }
            host?.noticeLift = hasFooter ? FlowsSettingsMetrics.footerHeight : 0
        }
        let presenter = NoticePresenter(store: model.app, hooks: nil, window: window)
        notices = NoticeStack(store: model.app, window: window, place: .settings, presenter: presenter)
        flowsDialogs = FlowsDialogs(model: model, window: window)
        connectionsDialogs = ConnectionsDialogs(model: model, window: window)
        devicesDialog = DevicesDialog(model: model, window: window)
        removeLoop = ObservationLoop { [weak self] in
            self?.showRemoveMachine()
            self?.showUseServer()
            self?.showAutomationMove()
        }
    }

    /// Shows Use this server while the page asks about a server where Drakkar was installed again.
    private func showUseServer() {
        guard let machines = model.machines, let window else { return }
        guard let name = machines.usingServer else {
            useServer?.close()
            useServer = nil
            return
        }
        guard useServer == nil else { return }
        let card = MachineCard(width: MachineMetrics.removeWidth) {
            AnyView(UseServerView(machines: machines, name: name))
        }
        card.onCancel = { machines.cancelUseServer() }
        useServer = card
        card.show(in: window)
    }

    /// Shows the move of an automation to another machine while Where to run asks for it.
    private func showAutomationMove() {
        guard let window else { return }
        guard let move = model.automationMachines?.sheet else {
            automationMove?.close()
            automationMove = nil
            return
        }
        guard automationMove == nil else { return }
        let card = MachineCard.move(move)
        automationMove = card
        card.show(in: window)
    }

    /// Shows Remove machine while the page asks about a server, and takes it down once answered.
    private func showRemoveMachine() {
        guard let machines = model.machines, let window else { return }
        guard let name = machines.removing else {
            removeMachine?.close()
            removeMachine = nil
            return
        }
        guard removeMachine == nil else { return }
        let unsentNotes = model.app.serverPlaces.unsentNoteCount(onServer: name)
        let card = MachineCard(width: MachineMetrics.removeWidth) {
            AnyView(RemoveMachineView(machines: machines, name: name, unsentNotes: unsentNotes))
        }
        card.onCancel = { machines.cancelRemove() }
        removeMachine = card
        card.show(in: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the window on `page`, or on the page it had.
    package func present(page: SettingsPage?) {
        if let page { model.show(page) }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        flowsDialogs?.focus()
        connectionsDialogs?.focus()
        if model.page == .devices { model.devices.open() }
    }

    package func windowDidResize(_ notification: Notification) {
        titleBar.positionTrafficLights()
    }

    package func windowDidExitFullScreen(_ notification: Notification) {
        titleBar.positionTrafficLights()
    }

    // A server installed in a terminal meanwhile turns its row green when Settings comes back.
    package func windowDidBecomeKey(_ notification: Notification) {
        if model.page == .languages { model.languages.check() }
        if model.page == .notifications { model.app.appNotices.refreshNotificationPermission() }
        model.app.appWindows.isSettingsInFront = true
    }

    package func windowDidResignKey(_ notification: Notification) {
        model.stopKeyRecording()
        model.app.appWindows.isSettingsInFront = false
    }

    package func windowWillClose(_ notification: Notification) {
        // A field or editor of Settings › Flows being typed in saves before the window goes.
        window?.makeFirstResponder(nil)
        model.openMenu = nil
        model.stopKeyRecording()
        model.devices.leave()
        model.app.appWindows.isSettingsInFront = false
        // Its notices go to the history, their Undo with them.
        model.app.noticeCenter.windowClosed(.settings)
    }
}

// The Settings editor never takes the focus by itself: the window takes the command for the editor it shows.
extension SettingsWindowController: MarkdownMenuCommands, NSMenuItemValidation {
    package func cycleMarkdownView(_ sender: Any?) {
        FlowCodeView.withPreview(under: window?.contentView)?.markdown?.cycle()
    }

    package func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(cycleMarkdownView(_:)) else { return true }
        return FlowCodeView.withPreview(under: window?.contentView) != nil
    }
}

/// Title bar on top, the SwiftUI page in the middle, the status bar at the bottom.
private final class SettingsRootLayout: FlippedView {
    private let titleBar: NSView
    private let content: NSView
    private let statusBar: NSView

    init(titleBar: NSView, content: NSView, statusBar: NSView) {
        self.titleBar = titleBar
        self.content = content
        self.statusBar = statusBar
        super.init(frame: .zero)
        [content, statusBar, titleBar].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let top = DesignTokens.Size.titlebar
        let bottom = AppChromeMetrics.statusBarHeight
        titleBar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: top)
        statusBar.frame = NSRect(x: 0, y: bounds.height - bottom, width: bounds.width, height: bottom)
        content.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top - bottom))
    }
}
