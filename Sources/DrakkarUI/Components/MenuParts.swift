import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of menus: row menu, tab menu, "+" menu, branch menu.
enum MenuMetrics {
    /// Room the branch menu's search field leaves at the right of the row.
    static let searchFieldRight = Scale.length(38)
    /// Gap between the anchor and the menu.
    static let anchorGap: CGFloat = DesignTokens.Space.s4
    /// Gap between a split button and the menu of its `⌄` above it.
    static let splitGap: CGFloat = DesignTokens.Space.s6
    static let leastListHeight = Scale.length(200)
    /// The left column of a row: icon or glyph.
    static let iconColumn: CGFloat = 16
    static let icon: CGFloat = 14
    /// Between a folder's chevron and its icon: with the glyphs' own margins, as wide as from the icon to the name.
    static let disclosureGap: CGFloat = DesignTokens.Space.s4
    /// The `›` column of rows that lead further.
    static let moreColumn: CGFloat = 12
    /// Room always kept for the title when a note is long.
    static let titleReserve: CGFloat = DesignTokens.Size.s40
    /// Icon in a header row.
    static let headerIcon: CGFloat = 12
    /// The tag on the right of a row: `height: 18px; padding: 0 6px`.
    static let tagHeight: CGFloat = DesignTokens.Size.s18
    static let tagPadding: CGFloat = DesignTokens.Space.s6
    /// The key hint line at the bottom: 24 tall, 5 below the rows, reaching the menu's edges;
    /// `padding: 0 14px`.
    static let hintsHeight: CGFloat = DesignTokens.Size.s24
    static let hintsGap: CGFloat = DesignTokens.Space.s5
    static let hintsPadding: CGFloat = DesignTokens.Space.s14
    /// The footnote of the compare base list: `margin: 6px 0 2px; padding: 6px 8px 0` under a divider.
    static let footnoteGap: CGFloat = DesignTokens.Space.s6
    static let footnoteInset: CGFloat = DesignTokens.Space.s8
    static let footnoteBottom: CGFloat = DesignTokens.Space.s2
    /// How long the pointer rests on a row before its submenu opens, or an open one gives way to it.
    static let submenuHoverDelay: Duration = .milliseconds(200)
    /// A row with a second line: `padding: 6px 8px`, the title's line, 1, the caption's line.
    static let twoLineTop: CGFloat = DesignTokens.Space.s6
    static let twoLineTitle: CGFloat = DesignTokens.Size.s18
    static let twoLineGap: CGFloat = 1
    static let twoLineSubtitle: CGFloat = DesignTokens.Space.s16
    static let twoLineRowHeight = twoLineTop * 2 + twoLineTitle + twoLineGap + twoLineSubtitle
}

/// The ✓ of the current choice in a menu or list: caption `text-body` centred in a column as wide as an icon's, 8 in
/// from the row's left; the other rows keep the column empty, so their titles stay in one column.
enum MenuTick {
    static let left = DesignTokens.Space.s8
    static let column: CGFloat = 16

    /// The ✓ when `isOn`, an empty column otherwise.
    static func label(_ isOn: Bool, color: RGBA = Theme.Color.textBody) -> TextLabel {
        let tick = TextLabel(isOn ? "✓" : "", style: DesignTokens.Text.caption, color: color)
        tick.alignment = .center
        return tick
    }
}

/// The line between groups of a menu: `border-divider`, `height: 1px; margin: 5px 4px`.
enum MenuDivider {
    static let inset: CGFloat = DesignTokens.Space.s4
    static let margin: CGFloat = DesignTokens.Space.s5
    /// The room it takes in the list, its margins included.
    static var height: CGFloat { margin * 2 + 1 }

    static func view() -> Surface {
        Surface(background: Theme.Color.borderDivider)
    }

    /// The line's frame in a list `width` wide, its room starting at `top`.
    static func frame(top: CGFloat, width: CGFloat) -> NSRect {
        NSRect(x: inset, y: top + margin, width: width - inset * 2, height: 1)
    }
}

/// The caps header of a menu.
final class MenuHeaderView: FlippedView {
    private let title: TextLabel
    private let glyph: TextLabel?
    private let icon: IconView?
    private let trailing: TextLabel?

    init(title: String, glyph: String?, glyphColor: RGBA, icon: Icon?, trailing: String?) {
        self.title = TextLabel(title, style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
        self.glyph = glyph.map { TextLabel(marked: $0, style: DesignTokens.Text.body, color: glyphColor) }
        self.icon = icon.map { IconView($0, size: MenuMetrics.headerIcon, color: Theme.Color.statusRemote) }
        self.trailing = trailing.map { TextLabel($0, style: DesignTokens.Text.monoSmall, color: Theme.Color.textBody) }
        super.init(frame: .zero)
        [self.title, self.glyph, self.icon, self.trailing].compactMap(\.self).forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        var right = bounds.width - DesignTokens.Space.s8
        if let trailing {
            // A long name, such as a tab's first prompt, ends in "…" before it reaches the caps.
            var others = DesignTokens.Space.s8 + title.fittingWidth + DesignTokens.Space.s8
            if icon != nil { others += MenuMetrics.headerIcon + DesignTokens.Space.s6 }
            if let glyph { others += glyph.fittingWidth + DesignTokens.Space.s6 }
            let width = min(trailing.fittingWidth, max(0, right - others))
            place(trailing, x: right - width, height: height, width: width)
            right -= width + DesignTokens.Space.s6
        }
        if let icon {
            let side = MenuMetrics.headerIcon
            icon.frame = NSRect(x: right - side, y: (height - side) / 2, width: side, height: side)
            right -= side + DesignTokens.Space.s6
        }
        if let glyph {
            let width = glyph.fittingWidth
            place(glyph, x: right - width, height: height, width: width)
            right -= width + DesignTokens.Space.s6
        }
        place(title, x: DesignTokens.Space.s8, height: height, width: max(0, right - DesignTokens.Space.s8))
    }
}

/// The key hint line at the bottom of a menu, under a divider that reaches the menu's edges.
final class MenuHintLine: Surface {
    private let line: KeyHintLine

    init(_ hints: [KeyHint]) {
        line = KeyHintLine(hints)
        super.init(background: nil)
        dividers = [.top]
        addSubview(line)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The width the line needs between its paddings.
    var fittingWidth: CGFloat { ceil(line.fittingWidth + MenuMetrics.hintsPadding * 2) }

    override func layout() {
        super.layout()
        let padding = MenuMetrics.hintsPadding
        place(line, x: padding, height: bounds.height, width: max(0, bounds.width - padding * 2))
    }
}
