import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the confirmations before busy agents stop, in the style of the close dialog of
/// `Main.dc.html`.
private enum BusyAgentsMetrics {
    static let width: CGFloat = 460
    /// Agents listed by name; more are counted.
    static let listed = 6
}

/// A confirmation before busy agents stop, as on quit or when a project tab closes: a summary, the
/// agents by name, Cancel and a destructive action.
@MainActor
struct BusyAgentsDialog {
    let dialog: DialogView
    let cancel: ChromeButton
    let confirm: ChromeButton

    /// Builds the dialog; the caller wires the buttons and shows it.
    ///
    /// - Parameters:
    ///   - title: Such as "Quit Drakkar?".
    ///   - consequence: What the action does to the agents, after the count of them.
    ///   - agents: The busy agents to list.
    ///   - action: Title of the destructive button.
    ///   - extra: Views under the list, such as "Don't ask again".
    init(title: String, consequence: String, agents: [BusyAgent], action: String, extra: [NSView] = []) {
        var parts: [NSView] = [
            TextLabel(
                Self.summary(agents, consequence: consequence),
                style: DesignTokens.Text.body,
                color: Theme.Color.textBody
            )
            .wraps()
        ]
        parts += agents.prefix(BusyAgentsMetrics.listed).map(AgentLine.init)
        if agents.count > BusyAgentsMetrics.listed {
            parts.append(
                TextLabel(
                    "and \(agents.count - BusyAgentsMetrics.listed) more",
                    style: DesignTokens.Text.small,
                    color: Theme.Color.textMuted
                )
            )
        }
        parts += extra
        cancel = ChromeButton("Cancel", style: .plain)
        confirm = ChromeButton(action, style: .destructive)
        dialog = DialogView(
            title: title,
            width: BusyAgentsMetrics.width,
            body: TextDialogBody(parts, spacing: DesignTokens.Space.s8),
            hint: "↵ \(action.lowercased()) · Esc cancel",
            buttons: [cancel, confirm]
        )
    }

    /// "2 agents are still working or waiting for you." followed by `consequence`.
    static func summary(_ agents: [BusyAgent], consequence: String) -> String {
        let count = agents.count == 1 ? "An agent is" : "\(agents.count) agents are"
        return "\(count) still working or waiting for you. \(consequence)"
    }
}

/// `✻ drakkar · fix-reattach   ● working` in a busy-agents confirmation.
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
