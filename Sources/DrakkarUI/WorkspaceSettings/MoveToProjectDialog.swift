import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of "Move settings to the project?": script rows 26 tall in a box with 6-point corners, the
/// Committed select 120×26 beside its note.
enum MoveToProjectMetrics {
    static let rowHeight: CGFloat = DesignTokens.Size.s26
    static let rowInset: CGFloat = DesignTokens.Space.s10
    static let iconGap: CGFloat = DesignTokens.Space.s6
    static let selectWidth = Scale.length(120)
    static let selectHeight: CGFloat = DesignTokens.Size.s26
    static let selectGap: CGFloat = DesignTokens.Space.s10
    /// The note starts this much lower than the select, level with its text.
    static let noteTop: CGFloat = DesignTokens.Space.s4
    /// The select row sits this much further from the list than the other parts.
    static let selectTop: CGFloat = DesignTokens.Space.s2
    static let menuWidth = Scale.length(200)
}

/// The body of "Move settings to the project?": the scripts beside `.drakkar/workspace/workspace.json`, and
/// Committed / Kept local with what the choice means.
package final class MoveToProjectBody: FlippedView, DialogBody {
    /// The choice; it starts where the project stands (``WorkspaceSettingsState/movingFolderSharing()``).
    package private(set) var sharing: WorkspaceFileSharing
    private let intro = TextLabel().wraps()
    private let list: ScriptList
    private let select = FormSelect(font: Typography.row)
    private let note = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let scripts: Int

    /// Creates the body for the scripts, by path inside `.drakkar/workspace/`, starting on `sharing`.
    package init(scripts: [String], sharing: WorkspaceFileSharing = .committed) {
        self.scripts = scripts.count
        self.sharing = sharing
        list = ScriptList(paths: scripts.map { ".drakkar/workspace/\($0)" })
        super.init(frame: .zero)
        intro.attributedStringValue = Self.introText
        select.onPress = { [weak self] in self?.showMenu() }
        select.setAccessibilityLabel("Scripts sharing")
        [intro, list, select, note].forEach(addSubview)
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func update() {
        select.show(name: sharing == .keptLocal ? "Kept local" : "Committed")
        note.stringValue = WorkspaceSettingsForm.moveToProjectNote(sharing, scripts: scripts)
        needsLayout = true
        enclosingDialog?.bodyDidResize()
    }

    private func showMenu() {
        guard let window else { return }
        func choice(_ title: String, _ value: WorkspaceFileSharing) -> MenuItem {
            var item = MenuItem(title) { [weak self] in
                self?.sharing = value
                self?.update()
            }
            item.tick = value == sharing
            return item
        }
        let menu = PopupMenu(
            [.item(choice("Committed", .committed)), .item(choice("Kept local", .keptLocal))],
            width: MoveToProjectMetrics.menuWidth
        )
        select.isOpen = true
        let anchor = select.convert(select.bounds, to: nil)
        menu.show(in: window, anchor: anchor, placement: .belowLeading) { [weak self] in self?.select.isOpen = false }
    }

    package func height(forWidth width: CGFloat) -> CGFloat {
        arrange(width: width, apply: false)
    }

    override package func layout() {
        super.layout()
        arrange(width: bounds.width, apply: true)
    }

    /// Places the parts at `width` when `apply`; returns the height they take.
    @discardableResult
    private func arrange(width: CGFloat, apply: Bool) -> CGFloat {
        typealias Dims = MoveToProjectMetrics
        let insets = DialogMetrics.bodyInsets
        let inner = width - insets.left - insets.right
        let gap = DesignTokens.Space.s8
        var y = insets.top
        let introHeight = intro.fittingHeight(width: inner)
        if apply { intro.frame = NSRect(x: insets.left, y: y, width: inner, height: introHeight) }
        y += introHeight + gap
        let listHeight = list.height
        if apply { list.frame = NSRect(x: insets.left, y: y, width: inner, height: listHeight) }
        y += listHeight + gap + Dims.selectTop
        let noteX = insets.left + Dims.selectWidth + Dims.selectGap
        let noteWidth = max(0, width - insets.right - noteX)
        let noteHeight = note.fittingHeight(width: noteWidth)
        if apply {
            select.frame = NSRect(x: insets.left, y: y, width: Dims.selectWidth, height: Dims.selectHeight)
            note.frame = NSRect(x: noteX, y: y + Dims.noteTop, width: noteWidth, height: noteHeight)
        }
        y += max(Dims.selectHeight, Dims.noteTop + noteHeight)
        return y + insets.bottom
    }

    /// `Drakkar writes .drakkar/workspace/workspace.json. The commands run these scripts beside it:`, the path in mono.
    private static var introText: NSAttributedString {
        let body: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.Text.body.nsFont, .foregroundColor: Theme.Color.textBody.nsColor,
        ]
        let text = NSMutableAttributedString(string: "Drakkar writes ", attributes: body)
        text.append(
            NSAttributedString(
                string: WorkspaceConfig.relativePath,
                attributes: [.font: Typography.monoRow, .foregroundColor: Theme.Color.textPrimary.nsColor]
            )
        )
        text.append(NSAttributedString(string: ". The commands run these scripts beside it:", attributes: body))
        return text
    }
}

/// The scripts of `.drakkar/workspace/` in a box: a file icon and the path in mono, a divider between rows.
private final class ScriptList: Surface {
    private let rows: [(icon: FileIconView, label: TextLabel)]
    private let rules: [NSView]

    init(paths: [String]) {
        rows = paths.map { path in
            (
                FileIconView(FileIconContent(fileName: path)),
                TextLabel(path, font: Typography.monoRow, color: Theme.Color.textPrimary)
            )
        }
        rules = paths.dropLast().map { _ in Surface(background: Theme.Color.borderDivider) }
        super.init(
            background: Theme.Color.surfaceTerminal,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.sm
        )
        clipsToBounds = true
        for row in rows {
            addSubview(row.icon)
            addSubview(row.label)
        }
        rules.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var height: CGFloat { CGFloat(rows.count) * MoveToProjectMetrics.rowHeight }

    override func layout() {
        super.layout()
        typealias Dims = MoveToProjectMetrics
        for (index, row) in rows.enumerated() {
            let top = CGFloat(index) * Dims.rowHeight
            row.icon.frame = NSRect(
                x: Dims.rowInset,
                y: top + (Dims.rowHeight - FileIcon.slot) / 2,
                width: FileIcon.slot,
                height: FileIcon.slot
            )
            let labelX = Dims.rowInset + FileIcon.slot + Dims.iconGap
            let labelHeight = row.label.fittingSize.height
            row.label.frame = NSRect(
                x: labelX,
                y: top + (Dims.rowHeight - labelHeight) / 2,
                width: max(0, bounds.width - labelX - Dims.rowInset),
                height: labelHeight
            )
            if index < rules.count {
                rules[index].frame = NSRect(x: 0, y: top + Dims.rowHeight - 1, width: bounds.width, height: 1)
            }
        }
    }
}
