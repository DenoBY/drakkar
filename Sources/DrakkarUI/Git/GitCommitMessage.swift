import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The message of a commit and where it stands: subject, blank line and body; hash, author, email and date;
/// the branches that hold it.
final class CommitMessageView: FlippedView {
    let branches = CommitBranchesLine()
    private let text = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
    /// `Merge of feature/login · merged cleanly` under a merge commit's message.
    private let mergeLine = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let meta = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted).wraps()

    override init(frame: NSRect) {
        super.init(frame: frame)
        [text, mergeLine, meta, branches].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(commit: Commit?, mergeLine line: String?, body: String, branches names: [String], showsAll: Bool) {
        guard let commit else { return }
        text.attributedStringValue = Self.message(subject: commit.subject, body: body)
        mergeLine.stringValue = line ?? ""
        mergeLine.isHidden = line == nil
        meta.attributedStringValue = Self.meta(of: commit)
        branches.isHidden = names.isEmpty
        branches.show(names, all: showsAll)
        resize(width: frame.width)
    }

    func resize(width: CGFloat) {
        typealias Dims = LogPanelMetrics
        let x = Dims.detailsPadding.width
        let inner = max(0, width - x * 2)
        var y = Dims.messageTop
        let textHeight = max(DesignTokens.Text.body.lineHeight, text.fittingHeight(width: inner))
        text.frame = NSRect(x: x, y: y, width: inner, height: textHeight)
        y += textHeight + Dims.detailsGap
        if !mergeLine.isHidden {
            let lineHeight = max(DesignTokens.Text.small.lineHeight, mergeLine.fittingHeight(width: inner))
            mergeLine.frame = NSRect(x: x, y: y, width: inner, height: lineHeight)
            y += lineHeight + Dims.detailsGap
        }
        let metaHeight = max(DesignTokens.Text.monoSmall.lineHeight, meta.fittingHeight(width: inner))
        meta.frame = NSRect(x: x, y: y, width: inner, height: metaHeight)
        y += metaHeight
        if !branches.isHidden {
            y += Dims.detailsGap
            let branchesHeight = branches.fit(width: inner)
            branches.frame = NSRect(x: x, y: y, width: inner, height: branchesHeight)
            y += branchesHeight
        }
        setFrameSize(NSSize(width: width, height: y + Dims.detailsPadding.height))
    }

    /// The subject in the strong weight, then the body after a blank line.
    private static func message(subject: String, body: String) -> NSAttributedString {
        let style = DesignTokens.Text.body
        let paragraph = lines(style)
        let text = NSMutableAttributedString(
            string: subject,
            attributes: [
                .font: DesignTokens.Text.bodySemibold.nsFont,
                .foregroundColor: Theme.Color.textPrimary.nsColor,
                .paragraphStyle: paragraph,
            ]
        )
        if !body.isEmpty {
            text.append(
                NSAttributedString(
                    string: "\n\n" + body,
                    attributes: [
                        .font: style.nsFont, .foregroundColor: Theme.Color.textBody.nsColor, .paragraphStyle: paragraph,
                    ]
                )
            )
        }
        return text
    }

    /// `5500080 Novak.J <alice@example.com> on 26.10.26 at 12:00`; the email and the date wrap whole.
    private static func meta(of commit: Commit) -> NSAttributedString {
        let font = DesignTokens.Text.monoSmall.nsFont
        let text = NSMutableAttributedString(
            attributedString: GitFormat.text(GitText.short(commit.hash), font, Theme.Color.statusWaiting)
        )
        text.append(GitFormat.text(" \(commit.author)", font, Theme.Color.textBody))
        if let project = commit.project { text.append(GitFormat.text(" · \(project)", font, Theme.Color.textMuted)) }
        if !commit.email.isEmpty { text.append(GitFormat.text(" <\(commit.email)>", font, Theme.Color.textMuted)) }
        let date = ("on " + GitFormat.dayAndTime(commit.date)).replacingOccurrences(of: " ", with: "\u{A0}")
        text.append(GitFormat.text(" " + date, font, Theme.Color.textMuted))
        text.addAttribute(
            .paragraphStyle,
            value: lines(DesignTokens.Text.monoSmall),
            range: NSRange(location: 0, length: text.length)
        )
        return text
    }

    /// Word-wrapped lines of the style's height.
    fileprivate static func lines(_ style: TextStyle) -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = style.lineHeight
        paragraph.maximumLineHeight = style.lineHeight
        paragraph.lineBreakMode = .byWordWrapping
        return paragraph
    }
}

/// `In 7 branches: HEAD, main, feature, origin/main, … Show all`, wrapped to the column; Show all lists every
/// branch in place.
///
/// Drawn with its own layout manager, so Show all can follow the last name on its line and be clicked there.
final class CommitBranchesLine: FlippedView {
    /// Called on a click on Show all.
    var onShowAll: (() -> Void)?
    private let storage = NSTextStorage()
    private let layoutManager = NSLayoutManager()
    private let container = NSTextContainer()
    /// The characters of Show all, `nil` while every branch is listed.
    private var linkRange: NSRange?
    /// Where Show all is drawn, in the view's coordinates.
    private var linkRect: NSRect?

    /// Branches listed before the rest hide behind Show all.
    private static let shownBeforeShowAll = 4
    /// More branches than this hide behind Show all.
    private static let listedWhole = 5

    override init(frame: NSRect) {
        super.init(frame: frame)
        // A label's cell insets its text by 2, so the line starts where the message and the meta above start.
        container.lineFragmentPadding = 2
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ names: [String], all: Bool) {
        let style = DesignTokens.Text.small
        let font = style.nsFont
        let cut = !all && names.count > Self.listedWhole
        let listed = cut ? Array(names.prefix(Self.shownBeforeShowAll)) : names
        let text = NSMutableAttributedString()
        let count = plural(names.count, "branch", "branches")
        text.append(GitFormat.text("In \(count): ", font, Theme.Color.textMuted))
        text.append(GitFormat.text(listed.joined(separator: ", "), font, Theme.Color.textBody))
        linkRange = nil
        if cut {
            text.append(GitFormat.text(", … ", font, Theme.Color.textMuted))
            // One word, so it never breaks across lines.
            let link = "Show\u{A0}all"
            linkRange = NSRange(location: text.length, length: (link as NSString).length)
            text.append(GitFormat.text(link, font, Theme.Color.accentText))
        }
        text.addAttribute(
            .paragraphStyle,
            value: CommitMessageView.lines(style),
            range: NSRange(location: 0, length: text.length)
        )
        storage.setAttributedString(text)
        setAccessibilityValue(text.string.replacingOccurrences(of: "\u{A0}", with: " "))
        setAccessibilityCustomActions(
            cut ? [NSAccessibilityCustomAction(name: "Show all") { [weak self] in self?.showAll() ?? false }] : nil
        )
        needsDisplay = true
    }

    /// Lays the text out `width` wide; returns its height.
    func fit(width: CGFloat) -> CGFloat {
        container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: container)
        linkRect = linkRange.map {
            let glyphs = layoutManager.glyphRange(forCharacterRange: $0, actualCharacterRange: nil)
            return layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
        }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
        return ceil(layoutManager.usedRect(for: container).height)
    }

    override func draw(_ dirtyRect: NSRect) {
        layoutManager.drawGlyphs(forGlyphRange: layoutManager.glyphRange(for: container), at: .zero)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if let linkRect { addCursorRect(linkRect, cursor: .pointingHand) }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let linkRect, linkRect.contains(point) else { return super.mouseDown(with: event) }
        _ = showAll()
    }

    private func showAll() -> Bool {
        guard linkRange != nil else { return false }
        onShowAll?()
        return true
    }
}
