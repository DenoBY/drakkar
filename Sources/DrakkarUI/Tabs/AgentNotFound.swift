import AppKit
import DrakkarModel
import DrakkarState

extension EmptyStateView {
    /// Makes the message that stands in for an agent whose program was not found.
    ///
    /// - Parameters:
    ///   - kind: The agent.
    ///   - missing: Where its program was looked for.
    ///   - choose: Runs on Choose.
    ///   - openSettings: Runs on Open Settings › Agents.
    /// - Returns: The message, to place.
    static func agentNotFound(
        _ kind: AgentKind,
        missing: AgentMissing,
        choose: @escaping () -> Void,
        openSettings: @escaping () -> Void
    ) -> EmptyStateView {
        let install = ChromeButton("How to install", style: .link) {
            if let url = kind.installGuide { NSWorkspace.shared.open(url) }
        }
        return EmptyStateView(
            glyph: (kind.mark, kind.markColor),
            dot: .error,
            title: "\(kind.displayName) not found",
            message: "Drakkar looks in your login shell PATH. Install it, or choose where it is.",
            detail: missing.configuredPath.map { "\($0) → not an executable" } ?? "\(missing.lookup) → nothing",
            actions: [
                ChromeButton("Choose \(kind.displayName)…", style: .primary, onPress: choose),
                install,
                ChromeButton("Open Settings › Agents", style: .link, onPress: openSettings),
            ]
        )
    }
}

/// The system's panel that asks where the program of an agent is.
enum AgentProgramPanel {
    /// Asks over `window`, and starts using the program the user picks.
    static func ask(for kind: AgentKind, over window: NSWindow, app: any ProjectScreensApp) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = FinderPaths.panelStart(besideFile: app.settings.agentPaths[kind])
        panel.message = "Choose the \(kind.displayName) program"
        panel.prompt = "Choose"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in await app.useAgent(kind, at: url.path(percentEncoded: false)) }
        }
    }
}
