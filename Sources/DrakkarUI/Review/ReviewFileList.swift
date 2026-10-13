import AppKit
import DrakkarCore
import DrakkarState

/// The CHANGED FILES column: a folder tree of the changed files, note counts and line counts.
package final class ReviewFileList: Surface {
    var onSelect: ((String) -> Void)?
    private let header = TextLabel("CHANGED FILES", style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
    private let count = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let scrollView = NSScrollView()
    private let list = FlippedView()
    private var collapsed: Set<String> = []
    private var shown: Shown?

    private struct Shown: Equatable {
        var files: [ReviewFile]
        var selected: String?
        var notes: [String: Int]
    }

    init() {
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.right]
        header.attributedStringValue = NSAttributedString(
            string: "CHANGED FILES",
            attributes: [
                .font: DesignTokens.Text.labelCaps.nsFont,
                .foregroundColor: Theme.Color.textMuted.nsColor,
                .kern: DesignTokens.Text.labelCaps.tracking * DesignTokens.Text.labelCaps.size,
            ]
        )
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = list
        addSubview(header)
        addSubview(count)
        addSubview(scrollView)
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `files`, highlighting `selected`; `notes` counts notes per path.
    func show(_ files: [ReviewFile], selected: String?, notes: [String: Int]) {
        let wanted = Shown(files: files, selected: selected, notes: notes)
        if shown == wanted { return }
        shown = wanted
        count.stringValue = "\(files.count)"
        needsLayout = true
        rebuild()
    }

    private func rebuild() {
        guard let shown else { return }
        list.subviews.forEach { $0.removeFromSuperview() }
        var y: CGFloat = 0
        let width = bounds.width - ReviewMetrics.filesPadding * 2
        for row in ReviewTree.rows(shown.files, collapsed: collapsed) {
            let view: NSView
            switch row {
            case .folder(let path, let name, let depth, let fileCount):
                let inside = shown.files.filter { $0.path.hasPrefix(path + "/") }
                let folder = FolderRow(
                    path: path,
                    name: name,
                    depth: depth,
                    count: fileCount,
                    notes: inside.reduce(0) { $0 + (shown.notes[$1.path] ?? 0) },
                    open: !collapsed.contains(path)
                )
                folder.onToggle = { [weak self] in self?.toggle(path) }
                view = folder
            case .file(let file, let depth):
                let fileRow = FileRow(
                    file,
                    depth: depth,
                    notes: shown.notes[file.path] ?? 0,
                    selected: file.path == shown.selected
                )
                fileRow.onSelect = { [weak self] in self?.onSelect?(file.path) }
                view = fileRow
            }
            // No autoresizing: `layout` sets the rows' width itself, and a mask would widen them a
            // second time when the list's frame follows.
            view.frame = NSRect(x: 0, y: y, width: width, height: ReviewMetrics.fileRowHeight)
            list.addSubview(view)
            y += ReviewMetrics.fileRowHeight + ReviewMetrics.fileRowGap
        }
        list.frame = NSRect(x: 0, y: 0, width: width, height: max(y, 0))
    }

    private func toggle(_ folder: String) {
        if collapsed.contains(folder) { collapsed.remove(folder) } else { collapsed.insert(folder) }
        rebuild()
    }

    override package func layout() {
        super.layout()
        let padding = ReviewMetrics.filesPadding
        let rowHeight = ReviewMetrics.fileRowHeight
        let inner = bounds.width - padding * 2
        place(header, x: padding * 2, top: padding, height: rowHeight, width: inner - padding * 2)
        let countWidth = count.fittingWidth
        place(count, x: bounds.width - padding * 2 - countWidth, top: padding, height: rowHeight, width: countWidth)
        let top = padding + rowHeight + ReviewMetrics.filesHeaderBottom
        scrollView.frame = NSRect(x: padding, y: top, width: inner, height: max(0, bounds.height - top - padding))
        if list.frame.width != inner { resizeRows(to: inner) }
    }

    /// Widens or narrows the rows in place: a drag of the column's edge calls this on every move,
    /// and building the rows again each time made the drag stutter.
    private func resizeRows(to width: CGFloat) {
        for row in list.subviews where row.frame.width != width {
            row.frame.size.width = width
            row.needsLayout = true
        }
        list.frame.size.width = width
    }
}

/// Where a row of `depth` starts: the chevron of a folder, the room for one in front of a file.
private func rowStart(_ depth: Int) -> CGFloat {
    ReviewMetrics.fileRowPadding + CGFloat(depth) * ReviewMetrics.treeIndent
}

/// A row of the tree that measures its labels once.
///
/// The texts of a row never change, and measuring them on every layout cost most of a drag of
/// the column's edge, which lays out every row on each move.
private class TreeRow: Surface {
    private var sizes: [ObjectIdentifier: NSSize] = [:]

    /// The width `label` needs on one line and its height.
    func measured(_ label: TextLabel) -> NSSize {
        let key = ObjectIdentifier(label)
        if let size = sizes[key] { return size }
        let size = NSSize(width: label.fittingWidth, height: label.fittingSize.height)
        sizes[key] = size
        return size
    }

    /// Centres `label` vertically in the row, `width` wide, its measured width by default.
    func place(_ label: TextLabel, x: CGFloat, width: CGFloat? = nil) {
        let size = measured(label)
        let height = min(size.height, bounds.height)
        label.frame = NSRect(x: x, y: (bounds.height - height) / 2, width: width ?? size.width, height: height)
    }
}

/// A folder row: chevron, folder icon, its name, notes and changed files at any depth in it.
private final class FolderRow: TreeRow {
    var onToggle: (() -> Void)?
    private let depth: Int
    private let chevron: IconView
    private let icon = IconView(.folder, size: ReviewMetrics.folderIcon, color: Theme.Color.textMuted)
    private let name: TextLabel
    private let notes: TextLabel?
    private let count: TextLabel

    init(path: String, name: String, depth: Int, count: Int, notes: Int, open: Bool) {
        self.depth = depth
        chevron = IconView(
            open ? .chevronDown : .chevronRight,
            size: ReviewMetrics.chevron,
            color: Theme.Color.textMuted
        )
        self.name = TextLabel(name, font: ReviewType.folder, color: Theme.Color.textPrimary)
        self.notes =
            notes > 0 ? TextLabel("● \(notes)", style: DesignTokens.Text.monoSmall, color: Theme.Color.accentText) : nil
        self.count = TextLabel("\(count)", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        super.init(cornerRadius: DesignTokens.Radius.sm)
        [chevron, icon, self.name, self.count].forEach(addSubview)
        showsPointingHand = true
        if let notes = self.notes { addSubview(notes) }
        toolTip = path
        setAccessibilityRole(.button)
        setAccessibilityLabel(path)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let gap = DesignTokens.Space.s6
        var x = rowStart(depth)
        place(chevron, x: x, height: bounds.height)
        x += ReviewMetrics.chevron + gap
        place(icon, x: x, height: bounds.height)
        x += ReviewMetrics.folderIcon + gap
        var right = bounds.width - ReviewMetrics.fileRowPadding
        right -= measured(count).width
        place(count, x: right)
        if let notes {
            right -= gap + measured(notes).width
            place(notes, x: right)
        }
        place(name, x: x, width: max(0, right - gap - x))
    }

    override func mouseDown(with event: NSEvent) {
        onToggle?()
    }
}

/// A file row: change letter, name, notes, `+a −d`.
private final class FileRow: TreeRow {
    var onSelect: (() -> Void)?
    private let letter: TextLabel
    private let name: TextLabel
    private let notes: TextLabel?
    private let stat: TextLabel
    private let depth: Int

    init(_ file: ReviewFile, depth: Int, notes: Int, selected: Bool) {
        self.depth = depth
        letter = TextLabel(file.letter, font: ReviewType.letter, color: Self.letterColor(file.kind))
        name = TextLabel(file.name, font: Typography.row, color: Theme.Color.textPrimary)
        self.notes =
            notes > 0 ? TextLabel("● \(notes)", style: DesignTokens.Text.monoSmall, color: Theme.Color.accentText) : nil
        if file.isBinary {
            stat = TextLabel("bin", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        } else {
            let color = selected ? Theme.Color.textBody : Theme.Color.textMuted
            var parts: [String] = []
            if file.additions > 0 { parts.append("+\(file.additions)") }
            if file.deletions > 0 { parts.append("−\(file.deletions)") }
            stat = TextLabel(parts.joined(separator: " "), style: DesignTokens.Text.monoSmall, color: color)
        }
        super.init(background: selected ? Theme.Color.surfaceSelected : nil, cornerRadius: DesignTokens.Radius.sm)
        showsPointingHand = true
        [letter, name, stat].forEach(addSubview)
        if let notes = self.notes { addSubview(notes) }
        toolTip = file.path
        setAccessibilityRole(.button)
        setAccessibilityLabel(file.path)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    static func letterColor(_ kind: FileChangeKind) -> RGBA {
        switch kind {
        case .added, .untracked, .copied: Theme.Color.statusDone
        case .deleted, .conflicted: Theme.Color.statusError
        case .modified, .renamed: Theme.Color.statusWorking
        }
    }

    override func layout() {
        super.layout()
        let gap = DesignTokens.Space.s8
        var x = rowStart(depth) + ReviewMetrics.chevron + DesignTokens.Space.s6
        place(letter, x: x, width: ReviewMetrics.letterWidth)
        x += ReviewMetrics.letterWidth + gap
        var right = bounds.width - ReviewMetrics.fileRowPadding - measured(stat).width
        place(stat, x: right)
        if let notes {
            right -= gap + measured(notes).width
            place(notes, x: right)
        }
        place(name, x: x, width: max(0, right - gap - x))
    }

    override func mouseDown(with event: NSEvent) {
        onSelect?()
    }
}
