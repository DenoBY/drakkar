import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// What the message in place of an agent that can't start does.
struct AgentUnreadyActions {
    /// Asks where the program is.
    var choose: () -> Void
    var openSettings: () -> Void
    var tryAgain: () -> Void
    /// Runs a command that makes the agent ready in a new tab.
    var run: (AgentRemedy) -> Void
    /// The agent to start in its place; `nil` when there is no other.
    var other: (kind: AgentKind, open: () -> Void)?
}

extension AgentUnreadyActions {
    /// The actions outside a project, where no other agent takes the place.
    static func withoutOther(
        for kind: AgentKind,
        app: any ProjectScreensApp,
        hooks: WindowHooks,
        window: @escaping () -> NSWindow?
    ) -> AgentUnreadyActions {
        AgentUnreadyActions(
            choose: { [weak app] in
                guard let window = window(), let app else { return }
                AgentProgramPanel.ask(for: kind, over: window, app: app)
            },
            openSettings: { [weak hooks] in hooks?.perform(.openSettings(page: "agents")) },
            tryAgain: { [weak app] in Task { await app?.retryUnready(kind) } },
            run: { [weak hooks] in hooks?.perform(.remedy($0, kind)) }
        )
    }
}

extension EmptyStateView {
    /// Makes the message that stands in for an agent that can't start on this Mac.
    static func agentUnready(_ kind: AgentKind, _ unready: AgentUnready, actions: AgentUnreadyActions)
        -> EmptyStateView
    {
        let name = kind.displayName
        let title: String
        let message: String
        var detail: String?
        var buttons: [ChromeButton]
        let main: ChromeButton
        switch unready {
        case .notFound(let configuredPath, let lookup):
            title = "\(name) not found"
            message = "Drakkar looks in your login shell PATH. Install it, or choose where it is."
            detail = configuredPath.map { "\($0) → not an executable" } ?? "\(lookup) → nothing"
            buttons = [
                ChromeButton("How to install", style: .link) {
                    if let url = kind.installGuide { NSWorkspace.shared.open(url) }
                }
            ]
            main = ChromeButton("Choose \(name)…", style: .primary, onPress: actions.choose)
        case .signedOut:
            title = "\(name) isn't signed in"
            message = "Sign in once: every \(name) tab on this Mac uses it."
            buttons = []
            main = ChromeButton("Sign in…", style: .primary) { actions.run(.signIn) }
            main.toolTip = AgentRemedy.signIn.explanation(of: kind)
        case .tooOld(let found, let minimum):
            title = "\(name) \(found.version ?? "") is too old"
            message = "Drakkar works with \(minimum) or later. Update it, then try again."
            detail = "\(found.path) → \(found.version ?? "")"
            let update = ChromeButton("Update", style: .link) { actions.run(.update) }
            update.toolTip = AgentRemedy.update.explanation(of: kind)
            buttons = [update]
            main = ChromeButton("Try again", style: .primary, onPress: actions.tryAgain)
        }
        buttons.append(ChromeButton("Open Settings › Agents", style: .link, onPress: actions.openSettings))
        if let other = actions.other {
            buttons.append(ChromeButton("Open \(other.kind.displayName) here", style: .secondary, onPress: other.open))
        }
        return EmptyStateView(
            glyph: (kind.mark, kind.markColor),
            dot: .error,
            title: title,
            message: message,
            detail: detail,
            actions: buttons + [main]
        )
    }
}

/// The system's panel that asks where the program of an agent is.
enum AgentProgramPanel {
    /// Asks over `window`, and starts using the program the user picks.
    static func ask(for kind: AgentKind, over window: NSWindow, app: any ProjectScreensApp) {
        ask(for: kind, over: window, configured: app.settings.agentPaths[kind]) { await app.useAgent(kind, at: $0) }
    }

    /// Asks over `window`, beside the `configured` path from Settings, and hands `use` the path the user picks.
    static func ask(
        for kind: AgentKind,
        over window: NSWindow,
        configured: String?,
        use: @escaping @MainActor (String) async -> Void
    ) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = true
        panel.directoryURL = FinderPaths.panelStart(besideFile: configured)
        panel.message = "Choose the \(kind.displayName) program"
        panel.prompt = "Choose"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in await use(url.path(percentEncoded: false)) }
        }
    }
}
