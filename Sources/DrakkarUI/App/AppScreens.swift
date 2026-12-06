import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarTerminal

/// What the quit confirmation decided.
package enum QuitDecision: Sendable {
    case quit
    case stay
    /// A dialog is open; its answer comes later.
    case asking
}

/// The app-level screens and behaviour: Settings, Welcome, the quit confirmation, About, and settings that
/// apply to the whole app (terminal, shortcuts).
package final class AppScreens {
    private let store: AppStore
    private let terminalApp: TerminalApp
    /// State of the Settings window, kept while it is closed.
    package let settingsModel: SettingsModel
    private let updates: AppUpdates
    private let updateWindow: UpdateWindow
    private let version: String
    private var settingsWindow: SettingsWindowController?
    private var appliedTerminal: TerminalConfiguration?
    private var appliedKeymap: [String: String]?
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
    ///   - version: The app version.
    package init(
        store: AppStore,
        updates: AppUpdates,
        terminalApp: TerminalApp,
        languages: LanguageServersStore,
        settingsPath: String,
        version: String
    ) {
        self.store = store
        self.terminalApp = terminalApp
        self.updates = updates
        updateWindow = UpdateWindow(updates: updates, store: store)
        self.version = version
        settingsModel = SettingsModel(
            app: store,
            updates: updates,
            languages: languages,
            settingsPath: settingsPath
        )
        updateWindow.openGeneralSettings = { [weak self] in self?.openSettings(page: SettingsPage.general.rawValue) }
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
        guard store.connections.isPageToShow else { return }
        // Not during the pass that reads it: opening the window reads and changes more.
        Task { [weak self] in
            guard let self, store.connections.isPageToShow else { return }
            let connection = store.connections.connectionToShow
            store.connections.pageShown()
            if let connection, store.connections.entry(named: connection) != nil {
                settingsModel.connectionsPage.select(connection)
            }
            openSettings(page: SettingsPage.connections.rawValue)
        }
    }

    /// Opens Settings › Automations on what another part of the app asks to show.
    private func showAutomationIfAsked() {
        guard let request = store.automations.automationToShow else { return }
        // Not during the pass that reads it: opening the window reads and changes more.
        Task { [weak self] in
            guard let self, store.automations.automationToShow == request else { return }
            store.automations.showHandled()
            settingsModel.automationsPage.show(request, in: store.automations)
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
        let settings = store.settings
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

    /// Asks the questions of a quit in turn: `first`, such as "Discard changes?" of Workspace settings cards with
    /// edits, then ``confirmQuit(_:)``; the first answer to stay ends it.
    ///
    /// - Parameters:
    ///   - first: The questions before the quit confirmation, each true to go on.
    ///   - answer: Gets true to quit, false to stay, when a question is a dialog in a window.
    /// - Returns: The decision when it is known at once; `.asking` when `answer` will get it later.
    package func confirmQuit(
        asking first: [() async -> Bool],
        _ answer: @escaping (Bool) -> Void
    ) -> QuitDecision {
        Self.confirmQuit(asking: first, then: { [weak self] in self?.confirmQuit($0) ?? .quit }, answer)
    }

    /// ``confirmQuit(asking:_:)`` with the quit confirmation `then`.
    static func confirmQuit(
        asking first: [() async -> Bool],
        then confirm: @escaping (@escaping (Bool) -> Void) -> QuitDecision,
        _ answer: @escaping (Bool) -> Void
    ) -> QuitDecision {
        guard !first.isEmpty else { return confirm(answer) }
        Task { @MainActor in
            for question in first where !(await question()) {
                answer(false)
                return
            }
            switch confirm(answer) {
            case .quit: answer(true)
            case .stay: answer(false)
            case .asking: break
            }
        }
        return .asking
    }

    /// Asks before quitting while agents work or background activities run, when Settings says so.
    ///
    /// - Parameter answer: Gets true to quit, false to stay, when the question is a dialog in a window.
    /// - Returns: The decision when it is known at once; `.asking` when `answer` will get it later.
    package func confirmQuit(_ answer: @escaping (Bool) -> Void) -> QuitDecision {
        // Restart to update asked about the busy agents already.
        guard store.settings.askBeforeQuitWhileWorking, !updates.isRestarting else { return .quit }
        guard store.hasAgentCopies else { return ask(answer) }
        // Whose work runs in the agents' copies takes a look at the processes: first that, but not for long.
        Task { @MainActor [weak self] in
            guard let self else {
                answer(true)
                return
            }
            await store.refreshWorkingCopies(timeout: .seconds(1))
            switch ask(answer) {
            case .quit: answer(true)
            case .stay: answer(false)
            case .asking: break
            }
        }
        return .asking
    }

    private func ask(_ answer: @escaping (Bool) -> Void) -> QuitDecision {
        guard store.shouldConfirmQuit else { return .quit }
        let places = store.busyPlaces
        let note = store.workingCopiesNote
        let tasks = store.activities.running
        let consequence = Self.consequence(agents: !places.isEmpty || note != nil, tasks: tasks.count)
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
            answer(false)
        }
        let leave: () -> Void = { [weak self, weak dialog] in
            dialog?.close()
            guard let self, dontAsk.isOn else {
                answer(true)
                return
            }
            Task {
                await self.store.stopAskingBeforeQuit()
                answer(true)
            }
        }
        confirmation.cancel.onPress = stay
        dialog.onCancel = stay
        confirmation.confirm.onPress = leave
        dialog.onDefault = leave
        window.makeKeyAndOrderFront(nil)
        dialog.show(in: window)
        return .asking
    }

    /// What quitting does: to the agents, whose sessions can be resumed, or to the background activities alone, listed
    /// after it.
    private static func consequence(agents: Bool, tasks: Int) -> String {
        if agents { return "Quitting stops them; their sessions can be resumed later." }
        return tasks == 1 ? "Quitting stops it:" : "Quitting stops them:"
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
        let color = NSColor.secondaryLabelColor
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
