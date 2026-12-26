import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarTerminal

/// The app-level screens and behaviour: Settings, Welcome, the quit confirmation, About, and settings that
/// apply to the whole app (terminal, shortcuts).
package final class AppScreens: QuitDialogs {
    private let app: any AppScreensApp
    private let terminalApp: TerminalApp
    /// State of the Settings window, kept while it is closed.
    package let settingsModel: SettingsModel
    package let quit: QuitConfirmation
    private let updateWindow: UpdateWindow
    private let version: String
    private var settingsWindow: SettingsWindowController?
    private var appliedTerminal: TerminalConfiguration?
    private var appliedKeymap: [String: String]?
    private var appliedMainAgent: AgentKind?
    private var loops: [ObservationLoop] = []
    private static let log = DrakkarLog(.app)
    private static let repository = URL(string: "https://github.com/DenoBY/drakkar")

    /// Creates the screens; ``start()`` begins following settings.
    ///
    /// - Parameters:
    ///   - store: The app state.
    ///   - updates: The app's updates.
    ///   - terminalApp: Gets the terminal settings whenever they change.
    ///   - languages: The language servers, for Settings › Languages.
    ///   - settingsPath: The settings file as shown in the Settings window.
    ///   - settingsActions: What the Settings window asks of the rest of the app.
    ///   - version: The app version.
    package init(
        store: AppStore,
        updates: AppUpdates,
        terminalApp: TerminalApp,
        languages: LanguageServersStore,
        settingsPath: String,
        settingsActions: SettingsAppActions,
        version: String
    ) {
        app = store
        self.terminalApp = terminalApp
        quit = QuitConfirmation(app: store, updates: updates)
        updateWindow = UpdateWindow(updates: updates, store: store)
        self.version = version
        settingsModel = SettingsModel(
            app: store,
            updates: updates,
            languages: languages,
            settingsPath: settingsPath,
            actions: settingsActions
        )
        updateWindow.openGeneralSettings = { [weak self] in self?.openSettings(page: SettingsPage.general.rawValue) }
        quit.dialogs = self
    }

    /// Applies terminal settings and shortcuts as they change.
    package func start() {
        updateWindow.start()
        loops = [
            ObservationLoop { [weak self] in self?.applySettings() },
            ObservationLoop { [weak self] in self?.showAutomationIfAsked() },
            ObservationLoop { [weak self] in self?.showConnectionsIfAsked() },
        ]
    }

    /// Opens Settings › Connections when another part of the app asks to.
    private func showConnectionsIfAsked() {
        let requests = app.connectionsPageRequests
        guard requests.isPageToShow else { return }
        // Not during the pass that reads it: opening the window reads and changes more.
        Task { [weak self] in
            guard let self, requests.isPageToShow else { return }
            let connection = requests.connectionToShow
            requests.pageShown()
            if let connection, requests.entry(named: connection) != nil {
                settingsModel.connectionsPage.select(connection)
            }
            openSettings(page: SettingsPage.connections.rawValue)
        }
    }

    /// Opens Settings › Automations on what another part of the app asks to show.
    private func showAutomationIfAsked() {
        let requests = app.automationsPageRequests
        guard let request = requests.automationToShow else { return }
        // Not during the pass that reads it: opening the window reads and changes more.
        Task { [weak self] in
            guard let self, requests.automationToShow == request else { return }
            requests.showHandled()
            settingsModel.showAutomation(request)
            openSettings(page: SettingsPage.automations.rawValue)
        }
    }

    // MARK: - Settings

    /// Opens Settings on `page` (`agents`, `general`…), or on the page it had for `nil`.
    ///
    /// - Parameters:
    ///   - page: The page's raw value.
    ///   - flow: On Settings › Flows, the flow to show (slug) and the line to open in it.
    package func openSettings(page: String?, flow: (slug: String, line: String?)? = nil) {
        let controller = settingsWindow ?? SettingsWindowController(model: settingsModel)
        settingsWindow = controller
        if let flow {
            settingsModel.flowsPage.show(flow: flow.slug, line: flow.line)
        }
        controller.present(page: page.flatMap(SettingsPage.init(rawValue:)))
    }

    private func applySettings() {
        let settings = app.settings
        let configuration = TerminalConfiguration(settings: settings)
        if configuration != appliedTerminal {
            appliedTerminal = configuration
            do {
                try terminalApp.update(configuration: configuration)
            } catch {
                Self.log.error("Terminal settings not applied", error: error)
            }
        }
        if settings.keymap != appliedKeymap {
            appliedKeymap = settings.keymap
            Keymap.apply(settings.keymap, to: NSApp.mainMenu)
        }
        if settings.mainAgent != appliedMainAgent {
            appliedMainAgent = settings.mainAgent
            Keymap.name(settings.mainAgent, in: NSApp.mainMenu)
        }
    }

    /// The window a question about the whole app stands over.
    static var frontWindow: NSWindow? {
        let shown = NSApp.orderedWindows.filter { $0.isVisible && $0.contentView != nil }
        return frontWindow(among: [NSApp.keyWindow, NSApp.mainWindow].compactMap(\.self) + shown)
    }

    /// The window that takes a question about the whole app, of `windows` from the front: the first but the Scratch
    /// window, which stands beside the others, and that one only when nothing else is open.
    static func frontWindow(among windows: [NSWindow]) -> NSWindow? {
        windows.first { !($0 is ScratchWindow) } ?? windows.first
    }

    // MARK: - Quit

    package func ask(_ question: QuitQuestion, _ answer: @escaping (QuitAnswer) -> Void) -> QuitDecision {
        let places = question.places
        let note = question.note
        let tasks = question.tasks
        let consequence = BusyAgentsDialog.consequence(
            "Quitting",
            resumed: "later",
            places: places,
            note: note,
            tasks: tasks.count
        )
        guard let window = Self.frontWindow else {
            return Self.askWithAlert(places, note: note, tasks: tasks, consequence: consequence) ? .quit : .stay
        }
        let dontAsk = Checkbox("Don't ask again", isOn: false)
        let confirmation = BusyAgentsDialog(
            title: "Quit Drakkar?",
            consequence: consequence,
            places: places,
            action: "Quit",
            note: note,
            tasks: tasks,
            extra: [dontAsk]
        )
        let dialog = confirmation.dialog
        let stay: () -> Void = { [weak dialog] in
            dialog?.close()
            answer(.stay)
        }
        let leave: () -> Void = { [weak dialog] in
            dialog?.close()
            answer(.quit(asksAgain: !dontAsk.isOn))
        }
        confirmation.cancel.onPress = stay
        dialog.onCancel = stay
        confirmation.confirm.onPress = leave
        dialog.onDefault = leave
        window.makeKeyAndOrderFront(nil)
        dialog.show(in: window)
        return .asking
    }

    private static func askWithAlert(
        _ places: [BusyPlace],
        note: String?,
        tasks: [Activity],
        consequence: String
    ) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Quit Drakkar?"
        let lines = tasks.map { "\($0.summary) — \($0.afterQuit.words)" }
        alert.informativeText =
            ([BusyAgentsDialog.summary(places, consequence: consequence, note: note, tasks: tasks.count)]
            + lines).joined(separator: "\n")
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: - About

    /// The standard About panel with the version, the project link and the credits.
    package func showAbout() {
        let small = DesignTokens.Text.small.nsFont
        let color = Theme.Color.textMuted.nsColor
        let credits = NSMutableAttributedString(
            string: "Run coding agents side by side. Review what they did.\n",
            attributes: [.font: small, .foregroundColor: color]
        )
        if let repository = Self.repository {
            credits.append(
                NSAttributedString(
                    string: "github.com/DenoBY/drakkar\n\n",
                    attributes: [.font: small, .link: repository]
                )
            )
        }
        credits.append(
            NSAttributedString(
                string: "Terminals by libghostty. Font: JetBrains Mono, SIL Open Font License 1.1.",
                attributes: [.font: small, .foregroundColor: color]
            )
        )
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Drakkar", .applicationVersion: version, .version: "", .credits: credits,
        ])
        NSApp.activate()
    }
}
