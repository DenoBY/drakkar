import AppKit
import DrakkarCore
import DrakkarState
import DrakkarTerminal
import os

/// Sizes of the quit confirmation, in the style of the close dialog of `Main.dc.html`.
private enum QuitMetrics {
    static let width: CGFloat = 460
    /// Agents listed by name; more are counted.
    static let listed = 6
}

/// What the quit confirmation decided.
package enum QuitDecision: Sendable {
    case quit
    case stay
    /// A dialog is open; its answer comes later.
    case asking
}

/// The app-level screens and behaviour: Settings, Welcome, the quit confirmation, the update
/// notice, About, and settings that apply to the whole app (terminal, shortcuts).
package final class AppScreens {
    private let store: AppStore
    private let updates: UpdateChecker
    private let terminalApp: TerminalApp
    /// State of the Settings window, kept while it is closed.
    package let settingsModel: SettingsModel
    private let version: String
    private var settingsWindow: SettingsWindowController?
    private var appliedTerminal: TerminalConfiguration?
    private var appliedKeymap: [String: String]?
    private var loops: [ObservationLoop] = []
    private static let log = Logger(subsystem: "dev.drakkar", category: "app")
    private static let repository = URL(string: "https://github.com/DenoBY/drakkar")

    /// Creates the screens; ``start()`` begins following settings and updates.
    ///
    /// - Parameters:
    ///   - store: The app state.
    ///   - updates: The update check.
    ///   - terminalApp: Gets the terminal settings whenever they change.
    ///   - settingsPath: The settings file as shown in the Settings window.
    ///   - version: The app version.
    package init(
        store: AppStore,
        updates: UpdateChecker,
        terminalApp: TerminalApp,
        settingsPath: String,
        version: String
    ) {
        self.store = store
        self.updates = updates
        self.terminalApp = terminalApp
        self.version = version
        settingsModel = SettingsModel(app: store, updates: updates, settingsPath: settingsPath)
    }

    /// Applies terminal settings and shortcuts as they change, and shows newer releases.
    package func start() {
        loops = [
            ObservationLoop { [weak self] in self?.applySettings() },
            ObservationLoop { [weak self] in self?.announceUpdate() },
        ]
    }

    // MARK: - Settings

    /// Opens Settings on `page` (`agents`, `general`…), or on the page it had for `nil`.
    package func openSettings(page: String?) {
        let controller = settingsWindow ?? SettingsWindowController(model: settingsModel)
        settingsWindow = controller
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
                Self.log.error("Terminal settings not applied: \(String(describing: error), privacy: .public)")
            }
        }
        if settings.keymap != appliedKeymap {
            appliedKeymap = settings.keymap
            Keymap.apply(settings.keymap, to: NSApp.mainMenu)
        }
    }

    // MARK: - Updates

    private func announceUpdate() {
        guard let release = updates.announcement else { return }
        guard let window = Self.frontWindow else { return }
        updates.announcementShown()
        NoticeView(
            dot: .done,
            title: "Drakkar \(release.version) is available",
            detail: "You have \(version)",
            actionTitle: "Download"
        ) {
            NSWorkspace.shared.open(release.page)
        }
        .show(in: window)
    }

    private static var frontWindow: NSWindow? {
        NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.orderedWindows.first { $0.isVisible && $0.contentView != nil }
    }

    // MARK: - Quit

    /// Asks before quitting while agents work, when Settings says so.
    ///
    /// - Parameter answer: Gets true to quit, false to stay, when the question is a dialog in a window.
    /// - Returns: The decision when it is known at once; `.asking` when `answer` will get it later.
    package func confirmQuit(_ answer: @escaping (Bool) -> Void) -> QuitDecision {
        guard store.shouldConfirmQuit else { return .quit }
        let agents = store.busyAgents
        guard let window = Self.frontWindow else {
            return Self.askWithAlert(agents) ? .quit : .stay
        }
        let dontAsk = Checkbox("Don't ask again", isOn: false)
        var parts: [NSView] = [
            TextLabel(Self.summary(agents), style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
        ]
        parts += agents.prefix(QuitMetrics.listed).map(AgentLine.init)
        if agents.count > QuitMetrics.listed {
            parts.append(
                TextLabel(
                    "and \(agents.count - QuitMetrics.listed) more",
                    style: DesignTokens.Text.small,
                    color: Theme.Color.textMuted
                )
            )
        }
        parts.append(dontAsk)
        let cancel = ChromeButton("Cancel", style: .plain)
        let quit = ChromeButton("Quit", style: .destructive)
        let dialog = DialogView(
            title: "Quit Drakkar?",
            width: QuitMetrics.width,
            body: TextDialogBody(parts, spacing: DesignTokens.Space.s8),
            hint: "↵ quit · Esc cancel",
            buttons: [cancel, quit]
        )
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
        cancel.onPress = stay
        dialog.onCancel = stay
        quit.onPress = leave
        dialog.onDefault = leave
        window.makeKeyAndOrderFront(nil)
        dialog.show(in: window)
        return .asking
    }

    private static func summary(_ agents: [BusyAgent]) -> String {
        let count = agents.count == 1 ? "An agent is" : "\(agents.count) agents are"
        return "\(count) still working or waiting for you. Quitting stops them; their sessions can be resumed later."
    }

    private static func askWithAlert(_ agents: [BusyAgent]) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Quit Drakkar?"
        alert.informativeText = summary(agents)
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
            string: "Coding agents in native macOS terminals.\n",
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
                string: "Terminals by libghostty. Fonts: Geist and JetBrains Mono, SIL Open Font License 1.1.",
                attributes: [.font: small, .foregroundColor: color]
            )
        )
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Drakkar", .applicationVersion: version, .version: "", .credits: credits,
        ])
        NSApp.activate()
    }
}

/// `✻ drakkar · fix-reattach   ● working` in the quit confirmation.
private final class AgentLine: FlippedView {
    private let glyph = TextLabel("✻", style: DesignTokens.Text.body, color: Theme.Color.accent)
    private let location: TextLabel
    private let status = StatusWordView()

    init(_ agent: BusyAgent) {
        location = TextLabel(
            "\(agent.project) · \(agent.tab)",
            style: DesignTokens.Text.body,
            color: Theme.Color.textPrimary
        )
        super.init(frame: NSRect(x: 0, y: 0, width: 0, height: DesignTokens.Size.controlSm))
        status.show(agent.status)
        [glyph, location, status].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        NSSize(width: 0, height: DesignTokens.Size.controlSm)
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let glyphWidth = glyph.fittingWidth
        place(glyph, x: 0, height: height, width: glyphWidth)
        let statusWidth = status.fittingSize.width
        status.frame = NSRect(x: bounds.width - statusWidth, y: 0, width: statusWidth, height: height)
        let x = glyphWidth + DesignTokens.Space.s8
        place(location, x: x, height: height, width: max(0, bounds.width - x - statusWidth - DesignTokens.Space.s8))
    }
}
