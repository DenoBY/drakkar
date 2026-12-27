import AppKit
import DrakkarModel
import DrakkarState

/// A menu command whose shortcut can be changed in Settings › Keymap.
package struct KeyCommand: Sendable, Hashable, Identifiable {
    /// Key in `Settings.keymap`.
    package var id: String
    package var name: String
    /// Caps heading the command is listed under.
    package var group: String
    /// The shortcut of the app menu, as `⇧⌘K`; empty for a command without one.
    package var defaultKeys: String
    /// Action of the menu item, as `commitChanges:`; a command outside the app menu names its own.
    package var selector: String

    /// Where the command's shortcut acts; two commands clash only within one scope.
    package var scope: KeyScope {
        switch group {
        case TreeCommand.group: .tree
        case ViewerZoomCommand.group: .viewer
        case FindOptionCommand.group: .find
        case DiffCommand.group: .diff
        default: .window
        }
    }
}

/// Where a shortcut acts: the window's menu, a tree while it has the keyboard, the picture viewer of
/// Files while it has the keyboard, the query field of a search while it has the keyboard, or a diff's
/// rows while they have the keyboard.
///
/// ⌘C Copy path of a tree does not clash with Edit › Copy: the tree takes the press first.
package enum KeyScope: Sendable {
    case window
    case tree
    case viewer
    case find
    case diff
}

/// A key of the app menu that Settings › Keymap does not change, as Edit › Copy's ⌘C.
package struct FixedKey: Sendable, Hashable {
    /// The menu item's title.
    package var name: String
    package var shortcut: Shortcut
}

/// What already uses a shortcut where a command acts.
package enum KeyOwner: Sendable, Hashable {
    /// A command of Settings › Keymap; Replace takes the shortcut from it.
    case command(KeyCommand)
    /// A menu item with a fixed key; its shortcut cannot be taken.
    case fixed(String)

    /// The name the recording row shows, as `Commit…`.
    package var name: String {
        switch self {
        case .command(let command): command.name
        case .fixed(let name): name
        }
    }
}

/// An item of a tree's row menu (Files, Review's CHANGED FILES).
///
/// It acts on the selected row while the tree has the keyboard; both trees share the shortcuts.
package enum TreeCommand: String, CaseIterable, Sendable {
    case copyPath = "treeCopyPath"
    case copyReference = "treeCopyReference"
    case reveal = "treeReveal"
    case rename = "treeRename"
    case delete = "treeDelete"

    /// The Settings › Keymap row of the command.
    package var command: KeyCommand {
        switch self {
        case .copyPath: command("Copy path", "⌘C", "copyTreePath:")
        case .copyReference: command("Copy @path for agent", "⇧⌘C", "copyTreeReference:")
        case .reveal: command("Reveal in Finder", "⌥⌘R", "revealTreeRow:")
        case .rename: command("Rename…", "⇧F6", "renameTreeRow:")
        case .delete: command("Delete…", "⌘⌫", "deleteTreeRow:")
        }
    }

    /// The Settings › Keymap heading of the tree commands.
    package static let group = "TREES"

    private func command(_ name: String, _ keys: String, _ selector: String) -> KeyCommand {
        KeyCommand(id: rawValue, name: name, group: Self.group, defaultKeys: keys, selector: selector)
    }
}

/// Expand all or Collapse all of a tree (Files, CHANGED FILES, a commit's FILES), by key while the tree
/// has the keyboard.
///
/// They act on the whole tree, not on a row, so they are not in ``TreeCommand``. ⌘+ and ⌘− of the
/// terminal's font size only reach a terminal with the keyboard, so the keys do not clash.
package enum TreeFoldCommand: String, CaseIterable, Sendable {
    case expandAll = "treeExpandAll"
    case collapseAll = "treeCollapseAll"

    /// The Settings › Keymap row of the command.
    package var command: KeyCommand {
        switch self {
        case .expandAll:
            KeyCommand(
                id: rawValue,
                name: "Expand all",
                group: TreeCommand.group,
                defaultKeys: "⌘+",
                selector: "expandAllFolders:"
            )
        case .collapseAll:
            KeyCommand(
                id: rawValue,
                name: "Collapse all",
                group: TreeCommand.group,
                defaultKeys: "⌘-",
                selector: "collapseAllFolders:"
            )
        }
    }
}

/// Zoom of the picture viewer of Files (an image, an SVG's preview, a PDF), by key while the viewer has
/// the keyboard.
///
/// ⌘+ and ⌘− are a tree's Expand all and Collapse all too; each acts only where the keyboard is.
package enum ViewerZoomCommand: String, CaseIterable, Sendable {
    case zoomIn = "viewerZoomIn"
    case zoomOut = "viewerZoomOut"
    case fit = "viewerFit"

    /// The Settings › Keymap heading of the viewer's commands.
    package static let group = "VIEWER"

    /// The Settings › Keymap row of the command.
    package var command: KeyCommand {
        switch self {
        case .zoomIn: command("Zoom in", "⌘+", "zoomInViewer:")
        case .zoomOut: command("Zoom out", "⌘-", "zoomOutViewer:")
        case .fit: command("Fit", "⌘0", "fitViewer:")
        }
    }

    private func command(_ name: String, _ keys: String, _ selector: String) -> KeyCommand {
        KeyCommand(id: rawValue, name: name, group: Self.group, defaultKeys: keys, selector: selector)
    }
}

/// How a search matches (⌘F of the editor, Find in files), by key while its query field has the keyboard.
package enum FindOptionCommand: String, CaseIterable, Sendable {
    case matchCase = "findMatchCase"
    case wholeWords = "findWholeWords"
    case regex = "findRegex"

    /// The Settings › Keymap heading of the search options.
    package static let group = "SEARCH"

    /// The Settings › Keymap row of the command.
    package var command: KeyCommand {
        switch self {
        case .matchCase: command("Match case", "⌥C", "toggleFindMatchCase:")
        case .wholeWords: command("Whole words", "⌥W", "toggleFindWholeWords:")
        case .regex: command("Regex", "⌥X", "toggleFindRegex:")
        }
    }

    private func command(_ name: String, _ keys: String, _ selector: String) -> KeyCommand {
        KeyCommand(id: rawValue, name: name, group: Self.group, defaultKeys: keys, selector: selector)
    }
}

/// A copy of the picked rows of a diff (Review, a commit), by key while the diff has the keyboard.
package enum DiffCommand: String, CaseIterable, Sendable {
    case copyReference = "diffCopyReference"
    case copyReferenceWithCode = "diffCopyReferenceWithCode"

    /// The Settings › Keymap heading of the diff's commands.
    package static let group = "DIFF"

    /// The Settings › Keymap row of the command.
    package var command: KeyCommand {
        switch self {
        case .copyReference: command("Copy reference", "⇧⌘C", "copyDiffReference:")
        case .copyReferenceWithCode: command("Copy reference with code", "⌥⇧⌘C", "copyDiffReferenceWithCode:")
        }
    }

    private func command(_ name: String, _ keys: String, _ selector: String) -> KeyCommand {
        KeyCommand(id: rawValue, name: name, group: Self.group, defaultKeys: keys, selector: selector)
    }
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
    ].merging((1...12).map { (NSF1FunctionKey + $0 - 1, "F\($0)") }) { named, _ in named }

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
        // A letter is stored lowercase; a named key such as `F6` keeps its case.
        self.init(modifiers: modifiers, key: rest.count == 1 ? rest.lowercased() : String(rest))
    }

    /// The shortcut of a key press, `nil` for a press without ⌘, ⌃ or ⌥ (that is typing).
    ///
    /// F1–F12 are no typing: ⇧F6 is a shortcut on its own.
    package init?(event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.control, .option, .shift, .command])
        guard let characters = event.shortcutCharacters, let scalar = characters.unicodeScalars.first else {
            return nil
        }
        let isFunctionKey = (NSF1FunctionKey...NSF12FunctionKey).contains(Int(scalar.value))
        guard isFunctionKey || !modifiers.isDisjoint(with: [.command, .control, .option]) else { return nil }
        self.init(modifiers: modifiers, key: Self.namedKeys[Int(scalar.value)] ?? characters.lowercased())
    }

    /// `⇧⌘K`.
    package var text: String {
        let glyphs = Self.order.filter { modifiers.contains($0.1) }.map { String($0.0) }.joined()
        return glyphs + (key.count == 1 ? key.uppercased() : key)
    }

    /// Whether this press triggers `shortcut` as a menu item would.
    ///
    /// `⌘}` is pressed as ⇧⌘], whose Shift only types the `}`. A letter keeps its Shift apart:
    /// ⇧⌘F is not ⌘F, and so does a named key, whose Shift types nothing: ⇧⌘← is not ⌘←.
    package func presses(_ shortcut: Shortcut) -> Bool {
        if self == shortcut { return true }
        guard modifiers.contains(.shift), key.count == 1, key.uppercased() == key.lowercased(),
            !Self.namedKeySet.contains(key)
        else { return false }
        return Shortcut(modifiers: modifiers.subtracting(.shift), key: key) == shortcut
    }

    private static let namedKeySet = Set(namedKeys.values)

    /// This press as other layouts or keys report it: `+` shares the `=` key and needs Shift on many
    /// layouts, so ⌘= and ⇧⌘= also press ⌘+, as they do for a menu's ⌘+.
    var equivalents: [Shortcut] {
        guard key == "=" || key == "+" else { return [self] }
        return [self, Shortcut(modifiers: modifiers.subtracting(.shift), key: "+")]
    }

    /// The shortcut a menu item shows: an uppercase letter stands for Shift with it, as `T` for ⇧⌘T.
    init?(menuItem item: NSMenuItem) {
        let scalars = item.keyEquivalent.unicodeScalars
        guard scalars.count == 1, let scalar = scalars.first else { return nil }
        var modifiers = item.keyEquivalentModifierMask
        var key = Self.namedKeys[Int(scalar.value)] ?? item.keyEquivalent
        if key.count == 1, key != key.lowercased() {
            modifiers.insert(.shift)
            key = key.lowercased()
        }
        self.init(modifiers: modifiers, key: key)
    }

    /// Whether one press would trigger both shortcuts, as ⌘} and ⇧⌘} or ⌘+ and ⌘= do.
    package func clashes(with other: Shortcut) -> Bool {
        equivalents.contains { mine in other.equivalents.contains { mine.presses($0) || $0.presses(mine) } }
    }

    /// The menu item's key equivalent for this shortcut.
    var keyEquivalent: String {
        if let code = Self.namedKeys.first(where: { $0.value == key })?.key, let scalar = UnicodeScalar(code) {
            return String(Character(scalar))
        }
        return key
    }
}

/// The commands that Settings › Keymap lists: the app menu's, then the trees', the viewer's and the search's.
package enum Keymap {
    package static let commands: [KeyCommand] =
        menuCommands + TreeCommand.allCases.map(\.command) + TreeFoldCommand.allCases.map(\.command)
        + ViewerZoomCommand.allCases.map(\.command) + FindOptionCommand.allCases.map(\.command)
        + DiffCommand.allCases.map(\.command)

    private static let menuCommands: [KeyCommand] = [
        KeyCommand(id: "settings", name: "Settings…", group: "WINDOW", defaultKeys: "⌘,", selector: "openSettings:"),
        KeyCommand(id: "open", name: "Open folder…", group: "WINDOW", defaultKeys: "", selector: "openFolder:"),
        KeyCommand(
            id: "openProject",
            name: "Open project…",
            group: "WINDOW",
            defaultKeys: "",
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
            id: "scratch",
            name: "Show or hide Scratch",
            group: "WINDOW",
            defaultKeys: "⌘J",
            selector: "toggleScratch:"
        ),
        KeyCommand(
            id: "inbox",
            name: "Show or hide Inbox",
            group: "WINDOW",
            defaultKeys: "⌘8",
            selector: "toggleInbox:"
        ),
        KeyCommand(
            id: "gitlog",
            name: "Show or hide Git log",
            group: "WINDOW",
            defaultKeys: "⌘9",
            selector: "toggleGitLog:"
        ),
        KeyCommand(
            id: "showNotifications",
            name: "Notifications",
            group: "WINDOW",
            defaultKeys: "",
            selector: "showNotifications:"
        ),
        KeyCommand(
            id: "workspaces",
            name: "Workspaces",
            group: "WINDOW",
            defaultKeys: "⌘1",
            selector: "showWorkspaces:"
        ),
        KeyCommand(id: "sessions", name: "Sessions", group: "WINDOW", defaultKeys: "⌘2", selector: "showSessions:"),
        KeyCommand(id: "backlog", name: "Backlog", group: "WINDOW", defaultKeys: "⌘3", selector: "showBacklog:"),
        KeyCommand(id: "reviewMode", name: "Review", group: "WINDOW", defaultKeys: "⇧⌘R", selector: "showReview:"),
        KeyCommand(id: "files", name: "Files", group: "WINDOW", defaultKeys: "⇧⌘E", selector: "showFiles:"),
        KeyCommand(id: "ask", name: "Ask", group: "WINDOW", defaultKeys: "⇧⌘A", selector: "showAsk:"),
        KeyCommand(
            id: "addToBacklog",
            name: "Add to backlog…",
            group: "WINDOW",
            defaultKeys: "⇧⌘B",
            selector: "addToBacklog:"
        ),
        KeyCommand(
            id: "openFile",
            name: "Open file…",
            group: "WINDOW",
            defaultKeys: "⇧⌘O",
            selector: "openFileQuickly:"
        ),
        KeyCommand(
            id: "findInFiles",
            name: "Find in files…",
            group: "WINDOW",
            defaultKeys: "⇧⌘F",
            selector: "findInFiles:"
        ),
        KeyCommand(
            id: "replaceInFile",
            name: "Replace…",
            group: "WINDOW",
            defaultKeys: "⌘R",
            selector: "replaceInFile:"
        ),
        KeyCommand(
            id: "markdownPreview",
            name: "Preview",
            group: "WINDOW",
            defaultKeys: "⌥⌘P",
            selector: "cycleMarkdownView:"
        ),
        KeyCommand(id: "newTab", name: "New tab…", group: "TABS & PANES", defaultKeys: "⌘T", selector: "newTab:"),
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
            name: "New workspace with options…",
            group: "TABS & PANES",
            defaultKeys: "⇧⌘N",
            selector: "newWorkspaceWithOptions:"
        ),
        KeyCommand(
            id: "splitr",
            name: "Split right…",
            group: "TABS & PANES",
            defaultKeys: "⌘D",
            selector: "splitRight:"
        ),
        KeyCommand(
            id: "splitd",
            name: "Split down…",
            group: "TABS & PANES",
            defaultKeys: "⇧⌘D",
            selector: "splitDown:"
        ),
        KeyCommand(
            id: "movePaneToNewTab",
            name: "Move pane to new tab",
            group: "TABS & PANES",
            defaultKeys: "⌃⌘T",
            selector: "movePaneToNewTab:"
        ),
        KeyCommand(
            id: "movePaneToTab",
            name: "Move pane to tab…",
            group: "TABS & PANES",
            defaultKeys: "⇧⌃⌘T",
            selector: "movePaneToTab:"
        ),
        KeyCommand(id: "closep", name: "Close pane", group: "TABS & PANES", defaultKeys: "⌘W", selector: "closePane:"),
        KeyCommand(id: "nextPane", name: "Next pane", group: "TABS & PANES", defaultKeys: "⌘]", selector: "nextPane:"),
        KeyCommand(
            id: "previousPane",
            name: "Previous pane",
            group: "TABS & PANES",
            defaultKeys: "⌘[",
            selector: "previousPane:"
        ),
        KeyCommand(
            id: "focusPaneLeft",
            name: "Focus pane left",
            group: "TABS & PANES",
            defaultKeys: "⇧⌘←",
            selector: "focusPaneLeft:"
        ),
        KeyCommand(
            id: "focusPaneRight",
            name: "Focus pane right",
            group: "TABS & PANES",
            defaultKeys: "⇧⌘→",
            selector: "focusPaneRight:"
        ),
        KeyCommand(
            id: "focusPaneUp",
            name: "Focus pane up",
            group: "TABS & PANES",
            defaultKeys: "⇧⌘↑",
            selector: "focusPaneUp:"
        ),
        KeyCommand(
            id: "focusPaneDown",
            name: "Focus pane down",
            group: "TABS & PANES",
            defaultKeys: "⇧⌘↓",
            selector: "focusPaneDown:"
        ),
        KeyCommand(
            id: "swapPaneLeft",
            name: "Swap pane left",
            group: "TABS & PANES",
            defaultKeys: "⌃⇧⌘←",
            selector: "swapPaneLeft:"
        ),
        KeyCommand(
            id: "swapPaneRight",
            name: "Swap pane right",
            group: "TABS & PANES",
            defaultKeys: "⌃⇧⌘→",
            selector: "swapPaneRight:"
        ),
        KeyCommand(
            id: "swapPaneUp",
            name: "Swap pane up",
            group: "TABS & PANES",
            defaultKeys: "⌃⇧⌘↑",
            selector: "swapPaneUp:"
        ),
        KeyCommand(
            id: "swapPaneDown",
            name: "Swap pane down",
            group: "TABS & PANES",
            defaultKeys: "⌃⇧⌘↓",
            selector: "swapPaneDown:"
        ),
        KeyCommand(id: "nextTab", name: "Next tab", group: "TABS & PANES", defaultKeys: "⌘}", selector: "nextTab:"),
        KeyCommand(
            id: "previousTab",
            name: "Previous tab",
            group: "TABS & PANES",
            defaultKeys: "⌘{",
            selector: "previousTab:"
        ),
        KeyCommand(id: "commit", name: "Commit…", group: "GIT", defaultKeys: "⌘K", selector: "commitChanges:"),
        KeyCommand(id: "push", name: "Push…", group: "GIT", defaultKeys: "⇧⌘K", selector: "pushBranch:"),
        KeyCommand(id: "update", name: "Update project", group: "GIT", defaultKeys: "⌥⌘T", selector: "updateProject:"),
        KeyCommand(id: "newBranch", name: "New branch…", group: "GIT", defaultKeys: "⌥⌘N", selector: "newBranch:"),
    ]

    /// The shortcut of each command by id, once clashes are settled; a command without one is left out.
    ///
    /// An empty shortcut in `keymap` means none. One press never reaches two commands of a scope:
    /// the user's own shortcuts are placed first, in list order, then the defaults, and one that
    /// clashes with a shortcut placed before it, or with a fixed key of the window's menu, is dropped.
    /// Replace in Settings › Keymap clears the other command, so this settles only keymaps saved
    /// before it or edited by hand.
    package static func shortcuts(in keymap: [String: String], fixed: [FixedKey]) -> [String: Shortcut] {
        var placed: [(command: KeyCommand, shortcut: Shortcut)] = []
        let ordered = commands.filter { keymap[$0.id] != nil } + commands.filter { keymap[$0.id] == nil }
        for command in ordered {
            guard let shortcut = Shortcut(keymap[command.id] ?? command.defaultKeys) else { continue }
            let isFixed = command.scope == .window && fixed.contains { $0.shortcut.clashes(with: shortcut) }
            let isPlaced = placed.contains { $0.command.scope == command.scope && $0.shortcut.clashes(with: shortcut) }
            if !isFixed && !isPlaced { placed.append((command, shortcut)) }
        }
        return Dictionary(uniqueKeysWithValues: placed.map { ($0.command.id, $0.shortcut) })
    }

    /// The fixed keys of the app's main menu, which ``apply(_:to:)`` settles the keymap against.
    package static var menuFixedKeys: [FixedKey] {
        fixedKeys(in: NSApp?.mainMenu)
    }

    /// The shortcut of `command` once clashes are settled, as the menu has it; `nil` when it has none.
    ///
    /// `fixed` is the app menu's fixed keys unless given, as ``apply(_:to:)`` settles with, so a
    /// window command whose saved key is one of them is not pressed by it here either.
    package static func shortcut(
        of command: KeyCommand,
        in keymap: [String: String],
        fixed: [FixedKey] = menuFixedKeys
    ) -> Shortcut? {
        shortcuts(in: keymap, fixed: fixed)[command.id]
    }

    /// The shortcut of `command` as a row shows it, as `⇧⌘K`; `nil` when it has none.
    package static func keys(
        of command: KeyCommand,
        in keymap: [String: String],
        fixed: [FixedKey] = menuFixedKeys
    ) -> String? {
        shortcut(of: command, in: keymap, fixed: fixed)?.text
    }

    /// The shortcut of the app menu command `id` as a menu row shows it, as `⌃⌘T`.
    package static func keys(
        ofCommand id: String,
        in keymap: [String: String],
        fixed: [FixedKey] = menuFixedKeys
    ) -> String? {
        shortcut(ofCommand: id, in: keymap, fixed: fixed)?.text
    }

    /// The shortcut of the app menu command `id` once clashes are settled; `nil` when it has none.
    package static func shortcut(
        ofCommand id: String,
        in keymap: [String: String],
        fixed: [FixedKey] = menuFixedKeys
    ) -> Shortcut? {
        guard let command = commands.first(where: { $0.id == id }) else { return nil }
        return shortcut(of: command, in: keymap, fixed: fixed)
    }

    /// The shortcuts of `keymap` for the commands a text of the State names.
    package static func commandKeys(in keymap: [String: String]) -> CommandKeys {
        { keys(ofNamed: $0, in: keymap) }
    }

    /// The shortcut `keymap` gives the command a text of the State names.
    package static func keys(ofNamed command: NamedCommand, in keymap: [String: String]) -> String? {
        keys(ofCommand: command.rawValue, in: keymap)
    }

    /// A tooltip of `name` with the shortcut of the app menu command `id`, as `New tab (⌘T)`; `name`
    /// alone when the command has none.
    package static func tip(
        _ name: String,
        command id: String,
        in keymap: [String: String],
        fixed: [FixedKey] = menuFixedKeys
    ) -> String {
        shortcutTip(name, keys: keys(ofCommand: id, in: keymap, fixed: fixed))
    }

    /// The shortcut of a tree command as its menu item shows it, as `⌘C`; `nil` when it has none.
    package static func keys(of command: TreeCommand, in keymap: [String: String]) -> String? {
        keys(of: command.command, in: keymap, fixed: [])
    }

    /// Whether `event` presses the shortcut of the app menu command `id`, once clashes are settled.
    package static func command(
        _ id: String,
        isPressedBy event: NSEvent,
        in keymap: [String: String],
        fixed: [FixedKey] = menuFixedKeys
    ) -> Bool {
        guard let command = commands.first(where: { $0.id == id }), let pressed = Shortcut(event: event),
            let shortcut = shortcut(of: command, in: keymap, fixed: fixed)
        else { return false }
        return pressed.presses(shortcut)
    }

    /// The tree command whose shortcut `event` presses.
    ///
    /// The window menu's fixed keys do not settle a tree's shortcuts, so neither lookup reads them.
    package static func treeCommand(pressedBy event: NSEvent, in keymap: [String: String]) -> TreeCommand? {
        guard let pressed = Shortcut(event: event) else { return nil }
        let shortcuts = shortcuts(in: keymap, fixed: [])
        return TreeCommand.allCases.first { shortcuts[$0.rawValue] == pressed }
    }

    static func pressesClosePane(_ event: NSEvent, in menu: NSMenu?) -> Bool {
        guard let pressed = Shortcut(event: event),
            let item = items(of: menu).first(where: { $0.action == #selector(ProjectWindowController.closePane(_:)) })
        else { return false }
        return Shortcut(menuItem: item).map(pressed.presses) == true
    }

    /// The fold command whose shortcut `event` presses.
    package static func foldCommand(pressedBy event: NSEvent, in keymap: [String: String]) -> TreeFoldCommand? {
        guard let pressed = Shortcut(event: event)?.equivalents else { return nil }
        let shortcuts = shortcuts(in: keymap, fixed: [])
        return TreeFoldCommand.allCases.first { command in
            shortcuts[command.rawValue].map(pressed.contains) ?? false
        }
    }

    /// The viewer zoom command whose shortcut `event` presses.
    package static func zoomCommand(pressedBy event: NSEvent, in keymap: [String: String]) -> ViewerZoomCommand? {
        guard let pressed = Shortcut(event: event)?.equivalents else { return nil }
        let shortcuts = shortcuts(in: keymap, fixed: [])
        return ViewerZoomCommand.allCases.first { command in
            shortcuts[command.rawValue].map(pressed.contains) ?? false
        }
    }

    /// The shortcut of a viewer zoom command as its tooltip shows it, as `⌘+`; `nil` when it has none.
    package static func keys(of command: ViewerZoomCommand, in keymap: [String: String]) -> String? {
        keys(of: command.command, in: keymap, fixed: [])
    }

    /// The search option whose shortcut `event` presses.
    package static func findOption(pressedBy event: NSEvent, in keymap: [String: String]) -> FindOptionCommand? {
        guard let pressed = Shortcut(event: event) else { return nil }
        let shortcuts = shortcuts(in: keymap, fixed: [])
        return FindOptionCommand.allCases.first { shortcuts[$0.rawValue] == pressed }
    }

    /// The shortcut of a search option as its tooltip shows it, as `⌥C`; `nil` when it has none.
    package static func keys(of command: FindOptionCommand, in keymap: [String: String]) -> String? {
        keys(of: command.command, in: keymap, fixed: [])
    }

    /// The diff command whose shortcut `event` presses.
    package static func diffCommand(pressedBy event: NSEvent, in keymap: [String: String]) -> DiffCommand? {
        guard let pressed = Shortcut(event: event) else { return nil }
        let shortcuts = shortcuts(in: keymap, fixed: [])
        return DiffCommand.allCases.first { shortcuts[$0.rawValue] == pressed }
    }

    /// The shortcut of a diff command as its menu row shows it, as `⇧⌘C`; `nil` when it has none.
    package static func keys(ofDiff command: DiffCommand, in keymap: [String: String]) -> String? {
        keys(of: command.command, in: keymap, fixed: [])
    }

    /// Returns what already uses `shortcut` where `command` acts, `nil` when it is free.
    ///
    /// - Parameters:
    ///   - shortcut: The keys pressed for `command`.
    ///   - command: The command being given a shortcut; its own shortcut does not count.
    ///   - keymap: The user's keymap.
    ///   - fixed: The fixed keys of the window's menu, from ``fixedKeys(in:)``.
    /// - Returns: The other command, or the menu item, that `shortcut` would clash with.
    package static func owner(
        of shortcut: Shortcut,
        for command: KeyCommand,
        in keymap: [String: String],
        fixed: [FixedKey]
    ) -> KeyOwner? {
        if command.scope == .window, let key = fixed.first(where: { $0.shortcut.clashes(with: shortcut) }) {
            return .fixed(key.name)
        }
        let shortcuts = shortcuts(in: keymap, fixed: fixed)
        let other = commands.first { other in
            other.id != command.id && other.scope == command.scope
                && shortcuts[other.id].map { $0.clashes(with: shortcut) } == true
        }
        return other.map(KeyOwner.command)
    }

    /// Returns `keymap` with `shortcut` given to `command`, `nil` for no shortcut.
    ///
    /// - Parameters:
    ///   - shortcut: The new shortcut; the command's default is stored as no change.
    ///   - command: The command that gets it.
    ///   - keymap: The user's keymap.
    ///   - owner: The command that used `shortcut` and is left with none (Replace).
    /// - Returns: The keymap to save.
    package static func assigning(
        _ shortcut: Shortcut?,
        to command: KeyCommand,
        in keymap: [String: String],
        takingFrom owner: KeyCommand? = nil
    ) -> [String: String] {
        var keymap = keymap
        let keys = shortcut?.text ?? ""
        keymap[command.id] = keys == Shortcut(command.defaultKeys)?.text ? nil : keys
        if let owner, owner.id != command.id { keymap[owner.id] = "" }
        return keymap
    }

    /// The keys of the menu's items that are not Keymap commands, as Edit › Copy's ⌘C.
    ///
    /// An item that needs fn, as the Window menu's Fill fn⌃F, is left out: ⌃F does not press it.
    package static func fixedKeys(in menu: NSMenu?) -> [FixedKey] {
        let selectors = Set(commands.map(\.selector))
        return items(of: menu).compactMap { item in
            guard let action = item.action, !selectors.contains(NSStringFromSelector(action)),
                !item.keyEquivalentModifierMask.contains(.function), let shortcut = Shortcut(menuItem: item)
            else { return nil }
            return FixedKey(name: item.title, shortcut: shortcut)
        }
    }

    /// Sets the shortcuts of the app menu's items from `keymap`; commands it does not name get their default.
    ///
    /// No two items get one key: a command whose shortcut ``shortcuts(in:fixed:)`` drops gets none.
    package static func apply(_ keymap: [String: String], to menu: NSMenu?) {
        let bySelector = Dictionary(uniqueKeysWithValues: commands.map { ($0.selector, $0) })
        let shortcuts = shortcuts(in: keymap, fixed: fixedKeys(in: menu))
        for item in items(of: menu) {
            guard let action = item.action, let command = bySelector[NSStringFromSelector(action)] else { continue }
            let shortcut = shortcuts[command.id]
            item.keyEquivalent = shortcut?.keyEquivalent ?? ""
            item.keyEquivalentModifierMask = shortcut?.modifiers ?? []
        }
    }

    static func name(_ mainAgent: AgentKind, in menu: NSMenu?) {
        for item in items(of: menu) where item.action == #selector(ProjectWindowController.newAgentTab(_:)) {
            item.title = mainAgent.newTabTitle
        }
    }

    /// Every item of `menu` and of its submenus.
    private static func items(of menu: NSMenu?) -> [NSMenuItem] {
        (menu?.items ?? []).flatMap { [$0] + items(of: $0.submenu) }
    }
}
