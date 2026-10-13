import AppKit

/// A menu command whose shortcut can be changed in Settings › Keymap.
package struct KeyCommand: Sendable, Hashable, Identifiable {
    /// Key in `Settings.keymap`.
    package var id: String
    package var name: String
    /// Caps heading the command is listed under.
    package var group: String
    /// The shortcut of the app menu, as `⇧⌘K`.
    package var defaultKeys: String
    /// Action of the menu item, as `commitChanges:`.
    package var selector: String
}

/// A shortcut as Drakkar writes it: modifier glyphs in the order ⌃⌥⇧⌘, then the key.
package struct Shortcut: Sendable, Hashable {
    package static func == (lhs: Shortcut, rhs: Shortcut) -> Bool {
        lhs.modifiers.rawValue == rhs.modifiers.rawValue && lhs.key == rhs.key
    }

    package func hash(into hasher: inout Hasher) {
        hasher.combine(modifiers.rawValue)
        hasher.combine(key)
    }

    package var modifiers: NSEvent.ModifierFlags
    /// The key: a character such as `k` or `]`, or a named key such as `↵`.
    package var key: String

    private static let order: [(Character, NSEvent.ModifierFlags)] = [
        ("⌃", .control), ("⌥", .option), ("⇧", .shift), ("⌘", .command),
    ]
    private static let namedKeys: [Int: String] = [
        NSUpArrowFunctionKey: "↑", NSDownArrowFunctionKey: "↓", NSLeftArrowFunctionKey: "←",
        NSRightArrowFunctionKey: "→", 0x0D: "↵", 0x09: "⇥", 0x20: "Space", 0x7F: "⌫", NSDeleteFunctionKey: "⌦",
        NSHomeFunctionKey: "↖", NSEndFunctionKey: "↘", NSPageUpFunctionKey: "⇞", NSPageDownFunctionKey: "⇟",
    ]

    package init(modifiers: NSEvent.ModifierFlags, key: String) {
        self.modifiers = modifiers.intersection([.control, .option, .shift, .command])
        self.key = key
    }

    /// Parses `⇧⌘K`; `nil` without a key.
    package init?(_ text: String) {
        var modifiers: NSEvent.ModifierFlags = []
        var rest = Substring(text)
        while let first = rest.first, let flag = Self.order.first(where: { $0.0 == first })?.1 {
            modifiers.insert(flag)
            rest = rest.dropFirst()
        }
        guard !rest.isEmpty else { return nil }
        self.init(modifiers: modifiers, key: String(rest).lowercased())
    }

    /// The shortcut of a key press, `nil` for a press without ⌘, ⌃ or ⌥ (that is typing).
    package init?(event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.control, .option, .shift, .command])
        guard !modifiers.isDisjoint(with: [.command, .control, .option]),
            let characters = event.shortcutCharacters, let scalar = characters.unicodeScalars.first
        else { return nil }
        let key = Self.namedKeys[Int(scalar.value)] ?? characters.lowercased()
        self.init(modifiers: modifiers, key: key)
    }

    /// `⇧⌘K`.
    package var text: String {
        let glyphs = Self.order.filter { modifiers.contains($0.1) }.map { String($0.0) }.joined()
        return glyphs + (key.count == 1 ? key.uppercased() : key)
    }

    /// The menu item's key equivalent for this shortcut.
    var keyEquivalent: String {
        if let code = Self.namedKeys.first(where: { $0.value == key })?.key, let scalar = UnicodeScalar(code) {
            return String(Character(scalar))
        }
        return key
    }
}

/// The commands of the app menu that Settings › Keymap lists.
package enum Keymap {
    package static let commands: [KeyCommand] = [
        KeyCommand(id: "settings", name: "Settings", group: "WINDOW", defaultKeys: "⌘,", selector: "openSettings:"),
        KeyCommand(id: "open", name: "Open folder", group: "WINDOW", defaultKeys: "⌘O", selector: "openFolder:"),
        KeyCommand(
            id: "openProject",
            name: "Open a project",
            group: "WINDOW",
            defaultKeys: "⇧⌘O",
            selector: "openProjectPicker:"
        ),
        KeyCommand(
            id: "sidebar",
            name: "Show or hide sidebar",
            group: "WINDOW",
            defaultKeys: "⌘B",
            selector: "toggleProjectSidebar:"
        ),
        KeyCommand(
            id: "gitlog",
            name: "Show or hide Git log",
            group: "WINDOW",
            defaultKeys: "⌘9",
            selector: "toggleGitLog:"
        ),
        KeyCommand(
            id: "workspaces",
            name: "Workspaces",
            group: "WINDOW",
            defaultKeys: "⌘1",
            selector: "showWorkspaces:"
        ),
        KeyCommand(id: "sessions", name: "Sessions", group: "WINDOW", defaultKeys: "⌘2", selector: "showSessions:"),
        KeyCommand(id: "files", name: "Files", group: "WINDOW", defaultKeys: "⌘3", selector: "showFiles:"),
        KeyCommand(id: "reviewMode", name: "Review", group: "WINDOW", defaultKeys: "⌘4", selector: "showReview:"),
        KeyCommand(id: "openFile", name: "Open file", group: "WINDOW", defaultKeys: "⌘P", selector: "openFileQuickly:"),
        KeyCommand(
            id: "findInFiles",
            name: "Find in files",
            group: "WINDOW",
            defaultKeys: "⇧⌘F",
            selector: "findInFiles:"
        ),
        KeyCommand(id: "newTab", name: "New tab", group: "TABS & PANES", defaultKeys: "⌘T", selector: "newTab:"),
        KeyCommand(
            id: "reopen",
            name: "Reopen closed tab",
            group: "TABS & PANES",
            defaultKeys: "⇧⌘T",
            selector: "reopenClosedTab:"
        ),
        KeyCommand(
            id: "newWorkspace",
            name: "New workspace",
            group: "TABS & PANES",
            defaultKeys: "⌘N",
            selector: "newWorkspace:"
        ),
        KeyCommand(
            id: "newWorkspaceOptions",
            name: "New workspace with options",
            group: "TABS & PANES",
            defaultKeys: "⇧⌘N",
            selector: "newWorkspaceWithOptions:"
        ),
        KeyCommand(
            id: "splitr",
            name: "Split right",
            group: "TABS & PANES",
            defaultKeys: "⌘D",
            selector: "splitRight:"
        ),
        KeyCommand(id: "splitd", name: "Split down", group: "TABS & PANES", defaultKeys: "⇧⌘D", selector: "splitDown:"),
        KeyCommand(id: "closep", name: "Close pane", group: "TABS & PANES", defaultKeys: "⌘W", selector: "closePane:"),
        KeyCommand(id: "nextPane", name: "Next pane", group: "TABS & PANES", defaultKeys: "⌘]", selector: "nextPane:"),
        KeyCommand(
            id: "previousPane",
            name: "Previous pane",
            group: "TABS & PANES",
            defaultKeys: "⌘[",
            selector: "previousPane:"
        ),
        KeyCommand(id: "nextTab", name: "Next tab", group: "TABS & PANES", defaultKeys: "⌘}", selector: "nextTab:"),
        KeyCommand(
            id: "previousTab",
            name: "Previous tab",
            group: "TABS & PANES",
            defaultKeys: "⌘{",
            selector: "previousTab:"
        ),
        KeyCommand(id: "review", name: "Review changes", group: "GIT", defaultKeys: "⌘R", selector: "reviewChanges:"),
        KeyCommand(id: "commit", name: "Commit…", group: "GIT", defaultKeys: "⌘K", selector: "commitChanges:"),
        KeyCommand(id: "push", name: "Push…", group: "GIT", defaultKeys: "⇧⌘K", selector: "pushBranch:"),
        KeyCommand(id: "update", name: "Update project", group: "GIT", defaultKeys: "⌥⌘T", selector: "updateProject:"),
        KeyCommand(id: "newBranch", name: "New branch…", group: "GIT", defaultKeys: "⌥⌘N", selector: "newBranch:"),
    ]

    /// The shortcut of `command`: the user's from `keymap`, or the default.
    package static func keys(of command: KeyCommand, in keymap: [String: String]) -> String {
        keymap[command.id] ?? command.defaultKeys
    }

    /// Sets the shortcuts of the app menu's items from `keymap`; commands it does not name get their default.
    package static func apply(_ keymap: [String: String], to menu: NSMenu?) {
        guard let menu else { return }
        let bySelector = Dictionary(uniqueKeysWithValues: commands.map { ($0.selector, $0) })
        for item in menu.items {
            apply(keymap, to: item.submenu)
            guard let action = item.action, let command = bySelector[NSStringFromSelector(action)],
                let shortcut = Shortcut(keys(of: command, in: keymap))
            else { continue }
            item.keyEquivalent = shortcut.keyEquivalent
            item.keyEquivalentModifierMask = shortcut.modifiers
        }
    }
}
