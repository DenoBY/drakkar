import AppKit

/// What a key pressed while a menu is open does: stays with the menu, or closes it and runs as a
/// shortcut.
///
/// A native menu closes on a ⌘ or ⌃ key and lets the shortcut run. Menus here are views that take
/// the focus; a shortcut that ran past them moved the focus while they stayed open, and closing
/// them later gave the focus back to a pane that was gone or hidden.
enum OverlayKeyRoute: Equatable {
    /// The menu handles the key: arrows, Return, Esc, digits, typing in its search field.
    case keep
    /// The menu closes, gives the focus back, and the key goes on as a shortcut.
    case closeAndPass
    /// The menu closes and the key ends there: Close pane closes what is in front, not the tab under it too.
    case close

    /// Keys a search field edits with: select all, copy, paste, cut, undo and redo.
    private static let editingCommandKeys: Set<String> = ["a", "c", "v", "x", "z"]
    /// Emacs keys of a text field (start, end, back, forward, delete, kill, up, down).
    private static let editingControlKeys: Set<String> = ["a", "e", "b", "f", "d", "h", "k", "n", "p"]

    /// Routes a key down.
    ///
    /// - Parameters:
    ///   - modifiers: The event's modifier flags.
    ///   - key: The event's characters ignoring modifiers.
    ///   - editingText: The menu's search field has the focus.
    ///   - closesPane: The key is that of Close pane.
    /// - Returns: Whether the menu keeps the key or closes and passes it on.
    static func of(modifiers: NSEvent.ModifierFlags, key: String?, editingText: Bool, closesPane: Bool = false)
        -> OverlayKeyRoute
    {
        if closesPane { return .close }
        let flags = modifiers.intersection([.command, .control, .option, .shift])
        let command = flags.contains(.command)
        let control = flags.contains(.control)
        guard command || control else { return .keep }
        guard editingText, let key = key?.lowercased() else { return .closeAndPass }
        if command, !control, !flags.contains(.option), editingCommandKeys.contains(key) {
            // ⇧ only with Z: ⇧⌘Z is redo, ⇧⌘V or ⇧⌘C are the app's own shortcuts.
            return !flags.contains(.shift) || key == "z" ? .keep : .closeAndPass
        }
        if control, flags.isDisjoint(with: [.command, .option, .shift]), editingControlKeys.contains(key) {
            return .keep
        }
        return .closeAndPass
    }
}
