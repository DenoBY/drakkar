import DrakkarState
import Foundation

extension MachinesModel {
    /// The items of a project's menu that put it on a server or take it off one, as ``placeChoices(forProjectAt:removable:)``
    /// decides them.
    ///
    /// - Parameters:
    ///   - root: The project's root on this Mac.
    ///   - removable: The servers whose place of it the menu may remove.
    /// - Returns: The items, without dividers around them.
    package func placeEntries(forProjectAt root: URL, removable: [String]) -> [MenuEntry] {
        placeChoices(forProjectAt: root, removable: removable).map { choice in
            switch choice {
            case .addTo(let machine, let isEnabled):
                item("Add to \(machine)…", icon: .plus, isEnabled, .addTo(project: root, machine: machine))
            case .removeFrom(let machine, let isEnabled):
                item("Remove from \(machine)…", icon: .trash, isEnabled, .removeFrom(project: root, machine: machine))
            case .reason(let words):
                .item(Self.reason(words))
            }
        }
    }

    private func item(_ title: String, icon: Icon, _ isEnabled: Bool, _ action: MachineAction) -> MenuEntry {
        var item = MenuItem(title, icon: icon) { [weak self] in self?.perform(action) }
        item.isEnabled = isEnabled
        return .item(item)
    }

    private static func reason(_ words: String) -> MenuItem {
        var reason = MenuItem(words)
        reason.isEnabled = false
        reason.disabledColor = Theme.Color.textMuted
        return reason
    }
}
