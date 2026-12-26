import AppKit
import DrakkarModel

extension FooterSplitButton {
    /// `New Claude tab` of `main`, with `others` under its `⌄` when there are any.
    static func newAgentTab(
        _ main: AgentKind,
        others: [AgentKind],
        open: @escaping (AgentKind) -> Void
    ) -> FooterSplitButton {
        let button = FooterSplitButton()
        button.isPrimary = true
        button.hasMenu = !others.isEmpty
        button.main.title = "New \(main.displayName) tab"
        button.main.onPress = { open(main) }
        button.more.toolTip = "Another agent"
        button.more.setAccessibilityLabel("Another agent")
        button.more.onPress = { [weak button] in
            guard let button, let window = button.window else { return }
            let rows = others.map { kind in
                var item = MenuItem("New \(kind.displayName) tab", glyph: kind.mark) { open(kind) }
                item.iconColor = kind.markColor
                return MenuEntry.item(item)
            }
            button.more.isOn = true
            let anchor = button.convert(button.bounds, to: nil)
            PopupMenu(rows, width: Metrics.rowMenuWidth)
                .show(in: window, anchor: anchor, placement: .belowTrailing) { [weak button] in
                    button?.more.isOn = false
                }
        }
        return button
    }
}
