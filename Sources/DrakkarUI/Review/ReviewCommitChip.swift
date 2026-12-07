import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The commit chip `◦ a41c9e2 ×`, in the compare switch's track in place of its two sides.
///
/// A merge ends `· vs first parent`, a first commit `· root commit`. Its tooltip has the subject, the author and the
/// date. The × brings Review back as it was; the chip of a commit's file in a tab of its own has none.
final class ReviewCommitChip: Surface {
    /// The × was pressed.
    var onClose: (() -> Void)?
    private let icon = IconView(.commit, size: ReviewMetrics.commitChipIcon, color: Theme.Color.textPrimary)
    private let shortHash = TextLabel("", font: ReviewType.mono12, color: Theme.Color.textPrimary)
    /// `· vs first parent` of a merge, `· root commit` of a first commit; hidden for any other.
    private let parent = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let close = ChromeButton(icon: .close, style: .statusIcon)

    /// Creates the chip, with its × when `closes`.
    init(closes: Bool = true) {
        super.init(background: Theme.Color.surfacePressed, cornerRadius: DesignTokens.Radius.sm)
        close.isHidden = !closes
        close.iconSize = ReviewMetrics.commitChipCloseIcon
        close.toolTip = "Close commit"
        close.setAccessibilityLabel("Close commit")
        close.onPress = { [weak self] in self?.onClose?() }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        [icon, shortHash, parent, close].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `commit`, a merge against `base` when it is not its first parent; its tooltip has the whole subject, the
    /// author and the date.
    func show(_ commit: Commit, against base: String? = nil) {
        shortHash.stringValue = GitText.short(commit.hash)
        parent.stringValue = Self.parentNote(of: commit, against: base) ?? ""
        parent.isHidden = parent.stringValue.isEmpty
        toolTip = "\(commit.subject)\n\(commit.author) · \(GitFormat.date(commit.date))"
        setAccessibilityLabel("Commit \(shortHash.stringValue)")
        needsLayout = true
    }

    /// What the diff is against when it is not the only parent: `· vs first parent`, `· vs 9b4f310`, `· root
    /// commit`.
    static func parentNote(of commit: Commit, against parent: String? = nil) -> String? {
        if let parent { return "· vs \(GitText.short(parent))" }
        if commit.parents.isEmpty { return "· root commit" }
        return commit.parents.count > 1 ? "· vs first parent" : nil
    }

    /// The paddings, the icon, the hash, the note and the ×, 6 apart; the chip does not shorten.
    var fittingWidth: CGFloat {
        let gap = DesignTokens.Space.s6
        let note = parent.isHidden ? 0 : parent.fittingWidth + gap
        let end =
            close.isHidden
            ? ReviewMetrics.commitChipLeft - gap : ReviewMetrics.commitChipClose + ReviewMetrics.commitChipRight
        return ReviewMetrics.commitChipLeft + ReviewMetrics.commitChipIcon + gap + shortHash.fittingWidth + gap
            + note + end
    }

    override func layout() {
        super.layout()
        let gap = DesignTokens.Space.s6
        let height = bounds.height
        var x = ReviewMetrics.commitChipLeft
        place(icon, x: x, height: height)
        x += ReviewMetrics.commitChipIcon + gap
        place(shortHash, x: x, height: height, width: shortHash.fittingWidth)
        x += shortHash.fittingWidth + gap
        if !parent.isHidden { place(parent, x: x, height: height, width: parent.fittingWidth) }
        let size = ReviewMetrics.commitChipClose
        close.frame = NSRect(
            x: bounds.width - ReviewMetrics.commitChipRight - size,
            y: (height - size) / 2,
            width: size,
            height: size
        )
    }
}
