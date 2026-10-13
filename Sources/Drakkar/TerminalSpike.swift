import AppKit
import DrakkarCore
import DrakkarTerminal
import DrakkarUI
import os

/// A window with split terminals, used to check libghostty end to end by hand.
///
/// Menu: Edit (Copy, Paste, Select All), View (font size), Pane (Split Right ⌘D,
/// Split Down ⇧⌘D, Close Pane ⌘W, Next Pane ⌘], Previous Pane ⌘[).
final class TerminalSpike: NSObject {
    /// The app started by the transitional ``TerminalApp/start(configFile:resourcesDirectory:)``.
    fileprivate static var app: TerminalApp?

    private let log = Logger(subsystem: "dev.drakkar", category: "terminal")
    private var window: NSWindow?
    private var splitView: SplitView?

    func show() {
        guard let app = Self.app else { return }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 640),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Drakkar"
        let first = makeTerminal(app)
        let splitView = SplitView(pane: first)
        window.contentView = splitView
        window.center()
        window.makeKeyAndOrderFront(nil)
        splitView.split(first, direction: .right, adding: makeTerminal(app))
        self.window = window
        self.splitView = splitView
        NSApp.mainMenu = makeMenu()
    }

    private func makeTerminal(_ app: TerminalApp) -> TerminalView {
        let terminal = TerminalView(
            app: app,
            launch: TerminalLaunch(workingDirectory: FileManager.default.homeDirectoryForCurrentUser)
        )
        terminal.onEvent = { [weak self, weak terminal] event in
            guard let self, let terminal else { return }
            self.handle(event, from: terminal)
        }
        return terminal
    }

    private func handle(_ event: TerminalEvent, from terminal: TerminalView) {
        switch event {
        case .titleChanged(let title):
            if splitView?.focusedPane === terminal { window?.title = title }
        case .focusChanged(true):
            window?.title = terminal.title.isEmpty ? "Drakkar" : terminal.title
        case .closeRequested:
            closePane(terminal)
        case .openURL(let link):
            if let url = URL(string: link), ["http", "https"].contains(url.scheme) { NSWorkspace.shared.open(url) }
        case .bell:
            NSSound.beep()
        default:
            // Payloads (paths, notification text) are user data; only the kind is public.
            let kind = String(describing: event).prefix { $0 != "(" }
            log.debug("Terminal event: \(kind, privacy: .public)")
        }
    }

    private func closePane(_ pane: NSView) {
        guard let splitView else { return }
        splitView.remove(pane)
        if splitView.panes.isEmpty { window?.close() }
    }

    // MARK: - Menu

    @objc private func splitRight(_ sender: Any?) {
        split(.right)
    }

    @objc private func splitDown(_ sender: Any?) {
        split(.down)
    }

    @objc private func closeFocusedPane(_ sender: Any?) {
        guard let pane = splitView?.focusedPane else { return }
        closePane(pane)
    }

    @objc private func nextPane(_ sender: Any?) {
        splitView?.focusNext()
    }

    @objc private func previousPane(_ sender: Any?) {
        splitView?.focusPrevious()
    }

    private func split(_ direction: SplitDirection) {
        guard let app = Self.app, let splitView, let pane = splitView.focusedPane ?? splitView.panes.last else {
            return
        }
        splitView.split(pane, direction: direction, adding: makeTerminal(app))
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(
            submenu("Drakkar", [item("Quit Drakkar", #selector(NSApplication.terminate(_:)), "q", target: NSApp)])
        )
        menu.addItem(
            submenu(
                "Edit",
                [
                    item("Copy", #selector(TerminalView.copy(_:)), "c"),
                    item("Paste", #selector(TerminalView.paste(_:)), "v"),
                    item("Select All", #selector(NSResponder.selectAll(_:)), "a"),
                ]
            )
        )
        menu.addItem(
            submenu(
                "View",
                [
                    item("Bigger", #selector(TerminalView.increaseFontSize(_:)), "+"),
                    item("Smaller", #selector(TerminalView.decreaseFontSize(_:)), "-"),
                    item("Actual Size", #selector(TerminalView.resetFontSize(_:)), "0"),
                ]
            )
        )
        menu.addItem(
            submenu(
                "Pane",
                [
                    item("Split Right", #selector(splitRight(_:)), "d", target: self),
                    item("Split Down", #selector(splitDown(_:)), "D", target: self),
                    item("Close Pane", #selector(closeFocusedPane(_:)), "w", target: self),
                    item("Next Pane", #selector(nextPane(_:)), "]", target: self),
                    item("Previous Pane", #selector(previousPane(_:)), "[", target: self),
                ]
            )
        )
        return menu
    }

    private func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        item.submenu = menu
        return item
    }

    private func item(_ title: String, _ action: Selector, _ key: String, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target
        return item
    }
}

// Transitional shims: AppDelegate (not owned by the terminal task) still calls the
// spike's old API. Remove both once the composition root creates `TerminalApp`
// with `TerminalApp(configuration:resourcesDirectory:)`.

extension TerminalApp {
    /// Starts the terminal app for the spike; the config file argument is ignored.
    @discardableResult
    static func start(configFile: URL, resourcesDirectory: URL) -> TerminalApp? {
        if let app = TerminalSpike.app { return app }
        do {
            let app = try TerminalApp(
                configuration: TerminalConfiguration(settings: Settings()),
                resourcesDirectory: resourcesDirectory
            )
            TerminalSpike.app = app
            return app
        } catch {
            Logger(subsystem: "dev.drakkar", category: "terminal").fault(
                "Terminal failed to start: \(String(describing: error), privacy: .public)"
            )
            return nil
        }
    }
}

/// The spike's former config builder, kept so AppDelegate compiles.
enum TerminalConfig {
    static func contents(fontFamily: String, fontSize: Double) -> String {
        var settings = Settings()
        settings.terminalFont = fontFamily
        settings.terminalFontSize = fontSize
        return TerminalConfiguration(settings: settings).ghosttyConfig
    }
}
