/// A command of the app menu that a text of the State sends people to, by its Settings › Keymap id.
package enum NamedCommand: String, CaseIterable, Sendable {
    case commit
    case push
    case update
    case gitLog = "gitlog"
}

/// The shortcut Settings › Keymap gives a command, as a menu row shows it (`⇧⌘K`); `nil` when it has none.
///
/// The UI makes it: the keymap's defaults live there.
package typealias CommandKeys = (NamedCommand) -> String?

/// The shortcut a keymap of Settings › Keymap gives a command, as ``CommandKeys`` tells it.
///
/// The UI makes it: the keymap's defaults live there.
package typealias CommandShortcut = (NamedCommand, _ keymap: [String: String]) -> String?

extension NamedCommand {
    /// `name` with the command's shortcut, as `Push… (⇧⌘K)`; `name` alone when it has none.
    func tip(_ name: String, keys: CommandKeys) -> String {
        shortcutTip(name, keys: keys(self))
    }
}

/// `name` with `keys`, as `Push… (⇧⌘K)`; `name` alone when `keys` is `nil`.
package func shortcutTip(_ name: String, keys: String?) -> String {
    keys.map { "\(name) (\($0))" } ?? name
}
