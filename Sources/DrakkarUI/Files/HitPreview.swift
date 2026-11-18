import AppKit
import DrakkarCore
import DrakkarState

/// The selected match in its file: a header with the path, and the whole file under it, opened on the match's
/// line and scrolled with the wheel or trackpad.
final class HitPreview: FlippedView {
    private let header = Surface(background: Theme.Color.surfaceSidebar)
    private let icon = FileIconView(outlineSize: FilesMetrics.tabIcon)
    private let title = TextLabel("", font: FilesFonts.pathCaption, color: Theme.Color.textMuted)
    private let scroll = ChromeScrollView()
    private let code = HitPreviewLines()
    /// True until the code is laid out at the size it is seen at and scrolled to the match.
    private var needsCentring = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.Color.surfaceTerminal.nsColor.cgColor
        header.dividers = [.bottom]
        [icon, title].forEach(header.addSubview)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.tracksContentWidth = true
        scroll.documentView = code
        [scroll, header].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the file of `hit`, centred on its line.
    ///
    /// - Parameters:
    ///   - hit: The match.
    ///   - file: The file's lines, uncoloured but for `tokens`.
    ///   - colours: The colours of some lines, by one-based line number; the others are coloured on their own until
    ///     ``colour(_:matches:)`` gives theirs.
    ///   - matches: The query's matches in some lines, by one-based line number.
    func show(
        _ hit: SearchHit,
        _ file: SearchPreview,
        colours: [Int: [SyntaxToken]],
        matches: [Int: [NSRange]]
    ) {
        icon.content = FileIconContent(fileName: hit.path)
        title.attributedStringValue = Self.title(of: hit, font: title.font ?? FilesFonts.monoSmall)
        code.show(hit, file, colours: colours, matches: matches)
        needsCentring = true
        needsLayout = true
    }

    /// Adds the colours and matches of more lines of the file shown, keeping where it is scrolled to.
    func colour(_ colours: [Int: [SyntaxToken]], matches: [Int: [NSRange]]) {
        code.add(colours, matches: matches)
    }

    private static func title(of hit: SearchHit, font: NSFont) -> NSAttributedString {
        let folder = (hit.path as NSString).deletingLastPathComponent
        let text = NSMutableAttributedString(
            string: folder.isEmpty ? "" : folder + "/",
            attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
        )
        text.append(
            NSAttributedString(
                string: (hit.path as NSString).lastPathComponent,
                attributes: [.font: font, .foregroundColor: Theme.Color.textPrimary.nsColor]
            )
        )
        text.append(
            NSAttributedString(
                string: ":\(hit.line)",
                attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
            )
        )
        return text
    }

    override package func layout() {
        super.layout()
        let height = FilesMetrics.findPreviewHeader
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
        let x = FilesMetrics.panelInset
        icon.frame = NSRect(x: x, y: (height - FileIcon.slot) / 2, width: FileIcon.slot, height: FileIcon.slot)
        place(title, x: x + FileIcon.slot + DesignTokens.Space.s8, height: height, width: bounds.width - x * 2)
        scroll.frame = NSRect(x: 0, y: height, width: bounds.width, height: max(0, bounds.height - height))
        let width = scroll.contentSize.width
        code.frame = NSRect(x: 0, y: 0, width: width, height: max(code.contentHeight, scroll.contentSize.height))
        if needsCentring, scroll.contentSize.height > 0 {
            needsCentring = false
            centre()
        }
    }

    /// Scrolls the match's line to the middle of what is seen, as far as the file reaches.
    private func centre() {
        let seen = scroll.contentSize.height
        let line = code.lineRect(code.hitLine)
        let top = min(max(0, line.midY - seen / 2), max(0, code.frame.height - seen))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: top))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}

/// The lines of a file in the Find in files preview, drawn as they come into sight: a numbers column, the
/// code coloured and its matches lit, the match's line on a band.
package final class HitPreviewLines: FlippedView {
    private var hit: SearchHit?
    private var first = 1
    private var lines: [String] = []
    private var language: SyntaxLanguage?
    private var colours: [Int: [SyntaxToken]] = [:]
    private var matches: [Int: [NSRange]] = [:]
    /// The lines made into coloured text, by one-based number, kept until the file or its colours change.
    private var rendered: [Int: NSAttributedString] = [:]

    /// The line of the match, one-based.
    package private(set) var hitLine = 1

    /// The top of the first line.
    private static var inset: CGFloat { DesignTokens.Space.Base.s4 }
    private static var lineHeight: CGFloat { DesignTokens.Text.code.lineHeight }

    var contentHeight: CGFloat { Self.inset * 2 + CGFloat(lines.count) * Self.lineHeight }

    /// The one-based numbers of the lines in sight, at least partly.
    package var linesInSight: ClosedRange<Int>? {
        guard !lines.isEmpty else { return nil }
        let seen = visibleRect
        let top = max(0, Int((seen.minY - Self.inset) / Self.lineHeight))
        let bottom = min(lines.count - 1, Int((seen.maxY - Self.inset - 1) / Self.lineHeight))
        guard top <= bottom else { return nil }
        return (first + top)...(first + bottom)
    }

    func show(_ hit: SearchHit, _ file: SearchPreview, colours: [Int: [SyntaxToken]], matches: [Int: [NSRange]]) {
        self.hit = hit
        first = file.first
        lines = file.lines
        hitLine = hit.line
        language = SyntaxLanguage.forPath(hit.path)
        self.colours = colours
        self.matches = matches
        rendered = [:]
        needsDisplay = true
    }

    func add(_ colours: [Int: [SyntaxToken]], matches: [Int: [NSRange]]) {
        self.colours.merge(colours) { _, new in new }
        self.matches.merge(matches) { _, new in new }
        rendered = [:]
        needsDisplay = true
    }

    /// The rect of the line `number`, one-based.
    func lineRect(_ number: Int) -> NSRect {
        let index = max(0, min(lines.count - 1, number - first))
        return NSRect(
            x: 0,
            y: Self.inset + CGFloat(index) * Self.lineHeight,
            width: bounds.width,
            height: Self.lineHeight
        )
    }

    private func text(of number: Int) -> NSAttributedString {
        if let text = rendered[number] { return text }
        // Colours and matches are worked out once per line; drawing only paints.
        let text = HitText.attributed(
            lines[number - first],
            match: number == hit?.line ? hit?.range : nil,
            current: true,
            language: language,
            tokens: colours[number],
            trimLeading: false,
            others: matches[number] ?? []
        )
        rendered[number] = text
        return text
    }

    override package func draw(_ dirtyRect: NSRect) {
        Theme.Color.surfaceTerminal.nsColor.setFill()
        bounds.intersection(dirtyRect).fill()
        guard hit != nil, !lines.isEmpty else { return }
        let font = FilesFonts.codeSmall
        let lineHeight = Self.lineHeight
        let top = max(0, Int((dirtyRect.minY - Self.inset) / lineHeight))
        let bottom = min(lines.count - 1, Int((dirtyRect.maxY - Self.inset) / lineHeight))
        guard top <= bottom else { return }
        for index in top...bottom {
            let number = first + index
            let y = Self.inset + CGFloat(index) * lineHeight
            let here = number == hitLine
            if here {
                Theme.Color.surfaceChrome.nsColor.setFill()
                NSRect(x: 0, y: y, width: bounds.width, height: lineHeight).fill()
            }
            let numberText = NSAttributedString(
                string: "\(number)",
                attributes: [
                    .font: font, .foregroundColor: (here ? Theme.Color.textBody : Theme.Color.textFaint).nsColor,
                ]
            )
            let numberSize = numberText.size()
            numberText.draw(
                at: NSPoint(
                    x: FilesMetrics.previewNumberColumn - FilesMetrics.previewNumberPadding - numberSize.width,
                    y: y + (lineHeight - numberSize.height) / 2
                )
            )
            let text = text(of: number)
            let size = text.size()
            text.draw(
                with: NSRect(
                    x: FilesMetrics.previewNumberColumn,
                    y: y + (lineHeight - size.height) / 2,
                    width: bounds.width - FilesMetrics.previewNumberColumn,
                    height: size.height
                ),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
            )
        }
    }
}
