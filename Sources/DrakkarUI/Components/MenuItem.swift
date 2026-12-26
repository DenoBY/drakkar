import AppKit
import DrakkarCore
import DrakkarModel

/// One choice in a ``PopupMenu``.
package struct MenuItem {
    /// Where the row sits among the rows of a group or folder, and whether it is one.
    package struct Nesting {
        /// Extra left padding for nested rows.
        package var indent: CGFloat = 0
        /// A click folds or unfolds the rows nested under it, and the menu stays open.
        ///
        /// Nested rows are the next rows with a larger indent, up to a divider or header.
        package var isCollapsible = false
        package var isCollapsed = false
        /// A chevron before the icon that shows whether the row is folded, for groups and folders.
        package var showsDisclosure = false
    }

    package struct Search {
        /// Text the search matches instead of the title, such as `feature/bots` for a row titled `bots`.
        package var text: String?
        /// Shown only while a search matches it, such as the branch of an agent's copy.
        package var isOnlyFound = false
    }

    package struct TitleLook {
        package var isMono = false
        package var isGroup = false
        /// Colour of an enabled title in place of the primary text colour, such as the body colour of
        /// All N sessions….
        package var color: RGBA?
        /// The part of the title a filter found, on `search-match`.
        package var match: Range<String.Index>?
    }

    package var title: String
    /// Icon in the 16-point column on the left.
    package var icon: Icon?
    /// A text glyph instead of an icon, such as an agent's mark (drawn, as ``TextLabel/showMarked(_:)``) or `↻`.
    package var glyph: String?
    package var iconColor: RGBA = Theme.Color.textBody
    /// A star that takes the icon's place while on or under the pointer; a click on it toggles it
    /// without picking the row, as favourite branches have.
    package var star: MenuStar?
    /// A count after the title, in mono and its own colour: `↓3` of Update project.
    package var titleCount: (text: String, color: RGBA)?
    /// Shortcut on the right, in mono: `⌘K`.
    package var key: String?
    /// Note on the right in mono, coloured: `origin/main`, `in workspace ring-buffer`.
    package var note: String?
    package var noteColor: RGBA = Theme.Color.textMuted
    /// ``note`` in runs of their own colours, such as `+38 −6` in the diff's; ``note`` still sizes the menu.
    package var noteRuns: NSAttributedString?
    /// A grey tag on the right, before the note: the agent, such as `Claude`, of a synced file it reads.
    package var tag: String?
    /// A ✓ column before the icon and title: `true` shows the check, `false` keeps its room so titles line
    /// up.
    package var tick: Bool?
    /// `›` at the far right: the row leads to more choices.
    package var showsMore = false
    /// Tooltip.
    package var hint: String?
    /// Red text and icon: Delete.
    package var isDestructive = false
    package var isEnabled = true
    /// Colour of a disabled row in place of the disabled text colour: a line that tells something rather than a
    /// choice that is off, such as No earlier sessions.
    package var disabledColor: RGBA?
    /// Picked by ↵ while no row is highlighted, in place of the first enabled row; the first ↓ or ↑
    /// highlights it, so the keyboard starts where ↵ would go.
    package var isReturnDefault = false
    package var nesting = Nesting()
    package var search = Search()
    package var titleLook = TitleLook()
    /// Makes the view of the left column in place of an icon or glyph, such as a project's status
    /// dot or a file's type icon.
    package var makeLeading: (() -> NSView)?
    /// Makes what the row shows over its whole width in place of the icon, title and right columns, such as a
    /// workspace's row of the sidebar; the ✓ column stays, and VoiceOver reads ``title``.
    package var makeContent: (() -> any MenuRowContent)?
    /// A status dot right after the title, as on a tab.
    package var titleDot: DotStyle?
    /// A status at the far right, its word, when it says one, before its dot: an agent's in Send to.
    package var status: (word: String?, dot: DotStyle)?
    /// Small muted text after the title and its dot: `3 panes`, a file's copy.
    package var detail: String?
    /// ``detail`` in mono, as copy names are.
    package var monoDetail = false
    /// A second line under the title, in caption `text-muted` (`text-body` while lit).
    ///
    /// It says what the row means, such as `Own copy and branch — merge when it's done`; the row grows to hold it.
    package var subtitle: String?
    /// The current one of a list, such as the active tab: drawn as the others, as every menu marks only the
    /// row under the pointer; ↑↓ start from it, ↵ picks it while nothing is lit, VoiceOver reads it selected.
    package var isCurrent = false
    /// A key that picks the item while the menu is open, such as `1`.
    package var accessKey: Character?
    /// A shortcut that picks the item while the menu is open, such as ⌘2; without it the shortcut
    /// closes the menu and runs as usual.
    package var commandKey: Shortcut?
    /// Runs after the menu closed.
    package var action: (() -> Void)?
    /// Makes a menu that opens beside this one, level with the item, where
    /// ``PopupMenu/submenuPlacement`` says, instead of running ``action``; this menu stays open with the item
    /// highlighted, and a pick in the submenu closes both.
    ///
    /// The submenu has a window of its own (``SubmenuPanel``), so it may reach past the window's edge.
    /// A click, ↩, → or, unless ``PopupMenu/opensSubmenusOnHover`` is off, the pointer resting on the item
    /// opens it; a second click keeps it. After a click or a key the keys go to the submenu; after the
    /// pointer they stay with this menu, where ↩ on the item closes the submenu again. Esc and ← close only the submenu; a click outside both menus, or
    /// the window resizing or changing screen, closes both.
    package var submenu: (() -> PopupMenu)?
    /// Picked in a submenu, closes only the submenu and leaves the menu it opened from open, its stars
    /// read again: Add to favourites in a branch's actions.
    package var keepsParentMenuOpen = false
    /// Runs instead of ``action`` when the item is picked with ⇧ held (⇧↩ or ⇧-click); without it
    /// ⇧ picks as usual.
    package var shiftAction: (() -> Void)?

    package mutating func showMark(of agent: AgentKind) {
        note = agent.mark
        noteColor = agent.markColor
        noteRuns = NSAttributedString(
            string: agent.mark,
            attributes: [
                .font: DesignTokens.Text.monoSmall.nsFont, .foregroundColor: agent.markColor.nsColor,
            ]
        ).drawingAgentMarks()
    }

    /// Creates an item that runs `action`.
    package init(
        _ title: String,
        icon: Icon? = nil,
        glyph: String? = nil,
        key: String? = nil,
        hint: String? = nil,
        action: (() -> Void)? = nil
    ) {
        self.title = title
        self.icon = icon
        self.glyph = glyph
        self.key = key
        self.hint = hint
        self.action = action
    }
}

/// The star of a menu row (``MenuItem/star``).
package struct MenuStar {
    /// What the icon column of a row with a star shows.
    enum Mark: Equatable {
        /// The item's own icon.
        case icon
        /// An outline star under the pointer, offering to star the row.
        case offer
        /// A filled star: the row is on.
        case starred
        /// An outline tag: the current branch.
        case current
        /// A filled tag: the current branch, starred.
        case currentStarred
    }

    /// Whether the star is on; asked again whenever a star of the menu was clicked, as one branch
    /// can show in Recent and in Local.
    package var isOn: () -> Bool
    /// Whether the row is the current branch, marked with a tag in place of the item's icon.
    package var isCurrent: Bool
    /// Puts the star on or takes it off.
    package var toggle: () -> Void

    package init(isOn: @escaping () -> Bool, isCurrent: Bool, toggle: @escaping () -> Void) {
        self.isOn = isOn
        self.isCurrent = isCurrent
        self.toggle = toggle
    }

    /// The mark of a row whose star is `isOn`, while `offers` says the pointer or the keyboard is on it.
    static func mark(isOn: Bool, isCurrent: Bool, offers: Bool) -> Mark {
        switch (isOn, isCurrent) {
        case (true, true): .currentStarred
        case (true, false): .starred
        case (false, _) where offers: .offer
        case (false, true): .current
        case (false, false): .icon
        }
    }
}

/// A row of a ``PopupMenu``.
package enum MenuEntry {
    case item(MenuItem)
    case divider
    /// Caps label with an optional glyph and mono name on the right: `TAB ✻ fix-reattach`.
    case header(
        String,
        trailingGlyph: String? = nil,
        glyphColor: RGBA = Theme.Color.textMuted,
        trailingIcon: Icon? = nil,
        trailing: String? = nil
    )
}
