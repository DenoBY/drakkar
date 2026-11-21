import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// A parent's group under the files of a merge commit in the Git log, as the Git log shows it: its row, closed at
/// first, and under it the files the merge brought on top of that parent, one step in.
final class MergeParentGroupView: FlippedView {
    let tree = ChangedFilesTree()
    private let header = MergeGroupHeader()
    private(set) var parent: MergeParentFiles?
    /// Opens or closes the group: its row's chevron, or Expand all and Collapse all.
    var isOpen = false {
        didSet {
            guard isOpen != oldValue else { return }
            header.isOpen = isOpen
            tree.isHidden = !isOpen
            onResize?()
        }
    }
    /// The height changed: the group opened or closed, or its tree's folders did.
    var onResize: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        tree.isHidden = true
        [header, tree].forEach(addSubview)
        header.onPress = { [weak self] in self?.isOpen.toggle() }
        tree.onResize = { [weak self] in self?.onResize?() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the group of `parent`; one of another commit starts closed with its folders open, as the top's do.
    func show(_ parent: MergeParentFiles, resetFolds: Bool) {
        self.parent = parent
        header.show(parent)
        // Each group's list has a name of its own: VoiceOver tells them apart from the top's.
        tree.listLabel = "Changes to \(GitText.short(parent.hash))"
        if resetFolds { isOpen = false }
        tree.show(parent.files.map(ReviewFile.init), selected: nil, resetFolds: resetFolds)
    }

    /// Lays the row and the open tree out `width` wide, the tree one step in.
    func resize(width: CGFloat) {
        let row = ReviewMetrics.fileRowHeight
        header.frame = NSRect(x: 0, y: 0, width: width, height: row)
        let indent = ReviewMetrics.treeIndent
        tree.resize(width: max(0, width - indent))
        tree.setFrameOrigin(NSPoint(x: indent, y: row + ReviewMetrics.fileRowGap))
        let treeHeight = isOpen ? ReviewMetrics.fileRowGap + tree.frame.height : 0
        setFrameSize(NSSize(width: width, height: row + treeHeight))
    }
}

/// The row of a parent's group: `› Changes to f09ecfa build: Package.swift with GhosttyKit   2 files`, laid out as
/// a folder's row with its icon's place empty, so the text stands on the line of the names.
private final class MergeGroupHeader: FlippedView {
    var onPress: (() -> Void)?
    var isOpen = false {
        didSet {
            chevron.icon = isOpen ? .chevronDown : .chevronRight
            updateLabel()
        }
    }
    private let chevron = IconView(.chevronRight, size: ReviewMetrics.chevron)
    private let title = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textBody)
    private let count = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textMuted)
    private var label = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        [chevron, title, count].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ parent: MergeParentFiles) {
        let hash = GitText.short(parent.hash)
        let text = NSMutableAttributedString(
            string: "Changes to ",
            attributes: [.font: DesignTokens.Text.body.nsFont, .foregroundColor: Theme.Color.textBody.nsColor]
        )
        text.append(
            NSAttributedString(
                string: hash,
                attributes: [.font: DesignTokens.Text.monoSmall.nsFont, .foregroundColor: Theme.Color.textBody.nsColor]
            )
        )
        text.append(
            NSAttributedString(
                string: " " + parent.subject,
                attributes: [.font: DesignTokens.Text.body.nsFont, .foregroundColor: Theme.Color.textBody.nsColor]
            )
        )
        title.attributedStringValue = text
        count.stringValue = GitText.count(parent.files.count, "file")
        label = "Changes to \(hash) \(parent.subject)"
        toolTip = "\(label) · \(count.stringValue)"
        updateLabel()
        needsLayout = true
    }

    private func updateLabel() {
        setAccessibilityLabel("\(label), \(count.stringValue), \(isOpen ? "expanded" : "collapsed")")
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        var x = ReviewMetrics.fileRowPadding
        let side = ReviewMetrics.chevron
        chevron.frame = NSRect(x: x, y: (height - side) / 2, width: side, height: side)
        // The icon's place stays empty: the text stands where folder names do.
        x += side + ReviewMetrics.chevronGap + FileIcon.slot + FileIcon.nameGap
        let right = bounds.width - ReviewMetrics.fileRowTrailing
        let countWidth = count.fittingWidth
        let lineHeight = DesignTokens.Text.body.lineHeight
        let y = (height - lineHeight) / 2
        count.frame = NSRect(x: right - countWidth, y: y, width: countWidth, height: lineHeight)
        title.frame = NSRect(
            x: x,
            y: y,
            width: max(0, right - countWidth - DesignTokens.Space.s8 - x),
            height: lineHeight
        )
    }

    override func mouseDown(with event: NSEvent) {
        onPress?()
    }

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }
}
