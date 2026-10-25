import AppKit
import DrakkarCore
import DrakkarState

/// The comparison in place of the code: your buffer against the version on disk, rows aligned,
/// each difference under a strip with a button over each side.
///
/// Colour is the result: yellow still to choose, green goes into the file, red is dropped.
///
/// The same view shows a conflicted file's HEAD and incoming versions read-only: only the conflicts
/// get strips, all yellow, without buttons or the map.
final class MergeView: FlippedView {
    /// Which comparison of the document the view shows.
    enum Kind {
        /// Your buffer against the agent's version on disk (``EditorDocument/merge``).
        case agent
        /// HEAD's version of a conflicted file against the incoming one (``EditorDocument/conflictComparison``).
        case conflicts
    }

    private let kind: Kind
    private let document: EditorDocument
    private let store: FilesStore
    private let header = MergeHeader()
    private let sides = ConflictSidesHeader()
    private let scroll = ChromeScrollView()
    private let canvas = MergeCanvas()
    private let map = MergeMap()
    private var loop: ObservationLoop?
    private var shownCurrent: Int?

    init(_ kind: Kind, document: EditorDocument, store: FilesStore) {
        self.kind = kind
        self.document = document
        self.store = store
        super.init(frame: .zero)
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.Color.surfaceTerminal.nsColor
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = canvas
        canvas.onChoose = { [weak self] index, side in
            guard let self else { return }
            self.store.choose(side, at: index, in: self.document)
        }
        canvas.onFocus = { [weak self] index in
            guard let self else { return }
            switch self.kind {
            case .agent: self.store.focusDifference(index, in: self.document)
            case .conflicts: self.store.focusConflict(index, in: self.document)
            }
        }
        switch kind {
        case .agent: [header, scroll, map].forEach(addSubview)
        case .conflicts: [sides, scroll].forEach(addSubview)
        }
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    private func render() {
        let current: Int
        switch kind {
        case .agent:
            guard let session = document.merge else { return }
            header.show(agent: session.agent, date: session.date)
            canvas.show(MergeCanvas.Content(session), path: document.path)
            map.show(canvas.marks, total: canvas.contentHeight)
            current = session.current
        case .conflicts:
            guard let comparison = document.conflictComparison else { return }
            sides.show(comparison.operation)
            canvas.show(MergeCanvas.Content(comparison), path: document.path)
            current = comparison.current
        }
        if shownCurrent != current {
            shownCurrent = current
            if let top = canvas.stripTop(of: current) {
                let visible = scroll.contentView.bounds
                if top < visible.minY || top > visible.maxY - FilesMetrics.mergeStrip * 3 {
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, top - visible.height / 4)))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
            }
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let mapWidth = kind == .agent ? Dims.changeMapWidth : 0
        header.frame = NSRect(x: 0, y: 0, width: bounds.width - mapWidth, height: Dims.mergeHeader)
        sides.frame = header.frame
        scroll.frame = NSRect(
            x: 0,
            y: Dims.mergeHeader,
            width: bounds.width - mapWidth,
            height: bounds.height - Dims.mergeHeader
        )
        map.frame = NSRect(x: bounds.width - mapWidth, y: 0, width: mapWidth, height: bounds.height)
        canvas.frame = NSRect(
            x: 0,
            y: 0,
            width: scroll.contentSize.width,
            height: max(canvas.contentHeight, scroll.contentSize.height)
        )
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.shift, .command, .option, .control])
        let offset = flags == .shift ? -1 : 1
        switch (Int(event.keyCode), kind) {
        case (FilesKeyCode.f7, .agent):
            store.moveDifference(by: offset, in: document)
        case (FilesKeyCode.escape, .agent):
            store.cancelComparison(document)
        case (FilesKeyCode.f7, .conflicts):
            store.moveConflict(by: offset, in: document)
        case (FilesKeyCode.escape, .conflicts):
            store.closeConflictComparison(document)
        default:
            super.keyDown(with: event)
        }
    }
}

/// `HEAD (origin/main + commit 1) read-only` over the left side of the conflict comparison,
/// `Incoming a1b2c3d (commit 2 of 5: …) read-only` over the right.
private final class ConflictSidesHeader: Surface {
    private let head = TextLabel("HEAD", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    private let headNote = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let headReadOnly = TextLabel("read-only", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private let incoming = TextLabel("Incoming", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    private let commitHash = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textBody)
    private let incomingNote = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let incomingReadOnly = TextLabel(
        "read-only",
        style: DesignTokens.Text.caption,
        color: Theme.Color.textMuted
    )
    private let divider = Surface(background: Theme.Color.borderDivider)

    init() {
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.bottom]
        head.font = FilesFonts.sideTitle
        incoming.font = FilesFonts.sideTitle
        [head, headNote, headReadOnly, incoming, commitHash, incomingNote, incomingReadOnly, divider].forEach(
            addSubview
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ operation: GitOperation) {
        let left = OperationText.compareHead(operation)
        let right = OperationText.compareIncoming(operation)
        head.stringValue = left.title
        headNote.stringValue = left.note
        incoming.stringValue = right.title
        commitHash.stringValue = right.hash
        commitHash.isHidden = right.hash.isEmpty
        incomingNote.stringValue = right.note
        incomingNote.toolTip = right.note
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let half = (bounds.width / 2).rounded()
        divider.frame = NSRect(x: half, y: 0, width: 1, height: height)
        lay([head, headNote], readOnly: headReadOnly, from: 0, to: half)
        lay([incoming, commitHash, incomingNote], readOnly: incomingReadOnly, from: half, to: bounds.width)
    }

    /// Puts one side's labels left to right from `start` and `read-only` at its right edge; the last label
    /// gives way when the side is narrow.
    private func lay(_ labels: [TextLabel], readOnly: TextLabel, from start: CGFloat, to end: CGFloat) {
        let height = bounds.height
        let gap = DesignTokens.Space.s8
        let readOnlyWidth = readOnly.fittingWidth
        let readOnlyX = end - DesignTokens.Space.s12 - readOnlyWidth
        place(readOnly, x: readOnlyX, height: height, width: readOnlyWidth)
        var x = start + DesignTokens.Space.s16
        for label in labels where !label.isHidden {
            let width = min(label.fittingWidth, max(0, readOnlyX - gap - x))
            place(label, x: x, height: height, width: width)
            x += width + gap - DesignTokens.Space.s4
        }
    }
}

/// `Yours (not saved) read-only` over the left side, `✻ claude's (on disk, 10 s ago) read-only` over the right.
private final class MergeHeader: Surface {
    private let yours = TextLabel("Yours", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    private let yoursNote = TextLabel("(not saved)", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let star = TextLabel("✻", style: DesignTokens.Text.small, color: Theme.Color.accent)
    private let theirs = TextLabel("", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    private let theirsNote = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let yoursReadOnly = TextLabel("read-only", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private let theirsReadOnly = TextLabel("read-only", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
    private let divider = Surface(background: Theme.Color.borderDivider)
    private var shown: (agent: String?, date: Date)?
    private lazy var clock = AgeClock { [weak self] in self?.updateAge() }

    init() {
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.bottom]
        yours.font = FilesFonts.sideTitle
        theirs.font = FilesFonts.sideTitle
        // Mixing both versions by hand is rare; the editor does it, not the comparison.
        yoursReadOnly.toolTip = "To change your version: Cancel (Esc), edit it, then Show difference again."
        [yours, yoursNote, yoursReadOnly, star, theirs, theirsNote, theirsReadOnly, divider].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(agent: String?, date: Date) {
        star.isHidden = agent == nil
        theirs.stringValue = agent.map { "\($0)'s" } ?? "On disk"
        shown = (agent, date)
        updateAge()
        clock.start()
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { clock.stop() }
    }

    private func updateAge() {
        guard let shown else { return }
        let age = ConflictBanner.age(of: shown.date, now: .now)
        let note = shown.agent == nil ? "(\(age))" : "(on disk, \(age))"
        guard theirsNote.stringValue != note else { return }
        theirsNote.stringValue = note
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let half = (bounds.width / 2).rounded()
        let gap = DesignTokens.Space.s8
        var x = DesignTokens.Space.s16
        for label in [yours, yoursNote] {
            let width = label.fittingWidth
            place(label, x: x, height: height, width: width)
            x += width + gap - DesignTokens.Space.s4
        }
        divider.frame = NSRect(x: half, y: 0, width: 1, height: height)
        x = half + DesignTokens.Space.s16
        for label in [star, theirs, theirsNote] where !label.isHidden {
            let width = label.fittingWidth
            place(label, x: x, height: height, width: width)
            x += width + gap - DesignTokens.Space.s4
        }
        for (label, right) in [(yoursReadOnly, half), (theirsReadOnly, bounds.width)] {
            let width = label.fittingWidth
            place(label, x: right - DesignTokens.Space.s12 - width, height: height, width: width)
        }
    }
}

/// The aligned rows and strips, drawn; the strip buttons are subviews.
private final class MergeCanvas: FlippedView {
    /// What the canvas shows: two versions, and which of their differences are blocks under a strip.
    struct Content: Equatable {
        var merge: ThreeWayMerge
        /// True for the read-only conflict comparison: only places both sides changed are blocks.
        var conflictsOnly: Bool
        /// Side chosen for each block; empty when nothing is chosen.
        var choices: [ThreeWayMerge.Side?]
        /// The block in focus.
        var current: Int
        var agent: String?

        init(_ session: MergeSession) {
            merge = session.merge
            conflictsOnly = false
            choices = session.choices
            current = session.current
            agent = session.agent
        }

        init(_ comparison: ConflictComparison) {
            merge = comparison.merge
            conflictsOnly = true
            choices = []
            current = comparison.current
            agent = nil
        }

        /// True when `difference` gets a strip of its own.
        func isBlock(_ difference: ThreeWayMerge.Difference) -> Bool {
            !conflictsOnly || difference.origin == .both
        }

        func choice(of block: Int) -> ThreeWayMerge.Side? {
            choices.indices.contains(block) ? choices[block] : nil
        }
    }

    var onChoose: ((Int, ThreeWayMerge.Side) -> Void)?
    var onFocus: ((Int) -> Void)?
    private(set) var contentHeight: CGFloat = 0
    /// Top, height and state colour of each difference, for the map.
    private(set) var marks: [MapMark] = []

    private enum Row {
        case line(mine: (number: Int, text: String)?, theirs: (number: Int, text: String)?, block: Int?)
        case strip(Int)
    }

    private var rows: [(row: Row, top: CGFloat)] = []
    /// Top of each block's strip, in block order.
    private var stripTops: [CGFloat] = []
    private var content: Content?
    /// The difference of each block, in order.
    private var blocks: [ThreeWayMerge.Difference] = []
    private var strips: [StripControls] = []
    private var conflictStrips: [ConflictStrip] = []
    private var colors = (mine: [Int: [SyntaxToken]](), theirs: [Int: [SyntaxToken]]())
    /// Changed words of paired lines, by row index; worked out once per comparison.
    private var words: [Int: (mine: [Range<Int>], theirs: [Range<Int>])] = [:]
    private var prepared: [Int: Prepared] = [:]
    private var contexts: [Int: String] = [:]
    private let renderer: DiffLineRenderer
    private let font = FilesFonts.code
    private let advance: CGFloat
    private var language: SyntaxLanguage?

    override init(frame: NSRect) {
        advance = ("0" as NSString).size(withAttributes: [.font: FilesFonts.code]).width
        renderer = DiffLineRenderer(font: FilesFonts.code, advance: advance)
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func stripTop(of index: Int) -> CGFloat? {
        stripTops.indices.contains(index) ? stripTops[index] : nil
    }

    func show(_ content: Content, path: String) {
        let structureChanged =
            self.content?.merge != content.merge || self.content?.conflictsOnly != content.conflictsOnly
        let choicesChanged = self.content?.choices != content.choices
        self.content = content
        if structureChanged {
            language = SyntaxLanguage.forPath(path)
            build(content)
        }
        updateStrips(content)
        // The block in focus is drawn by its strip alone: moving it lays out no lines.
        if structureChanged || choicesChanged {
            prepare(content)
            needsDisplay = true
        }
    }

    private func build(_ content: Content) {
        rows = []
        blocks = []
        stripTops = []
        var y = DesignTokens.Space.s4
        var mineNumber = 1
        var theirsNumber = 1
        var mineLines: [String] = []
        var theirLines: [String] = []
        let lineHeight = DesignTokens.Text.code.lineHeight
        for segment in content.merge.segments {
            switch segment {
            case .same(let lines):
                for line in lines {
                    rows.append((.line(mine: (mineNumber, line), theirs: (theirsNumber, line), block: nil), y))
                    mineNumber += 1
                    theirsNumber += 1
                    mineLines.append(line)
                    theirLines.append(line)
                    y += lineHeight
                }
            case .difference(let difference):
                let block = content.isBlock(difference) ? blocks.count : nil
                if let block {
                    rows.append((.strip(block), y))
                    stripTops.append(y)
                    y += FilesMetrics.mergeStrip
                    contexts[block] = Self.context(above: mineLines, at: mineNumber)
                    blocks.append(difference)
                }
                for index in 0..<max(difference.mine.count, difference.theirs.count) {
                    let mine = index < difference.mine.count ? (mineNumber + index, difference.mine[index]) : nil
                    let theirs =
                        index < difference.theirs.count ? (theirsNumber + index, difference.theirs[index]) : nil
                    rows.append((.line(mine: mine, theirs: theirs, block: block), y))
                    y += lineHeight
                }
                mineNumber += difference.mine.count
                theirsNumber += difference.theirs.count
                mineLines += difference.mine
                theirLines += difference.theirs
            }
        }
        contentHeight = y + DesignTokens.Space.s4
        words = [:]
        for (index, entry) in rows.enumerated() {
            guard case .line(let mine?, let theirs?, .some) = entry.row else { continue }
            let ranges = WordDiff.changedRanges(old: mine.text, new: theirs.text)
            words[index] = (ranges.old, ranges.new)
        }
        if let language {
            colors.mine = Self.colors(mineLines, language: language)
            colors.theirs = Self.colors(theirLines, language: language)
        }
        makeStrips(conflictsOnly: content.conflictsOnly)
    }

    /// One strip per block: buttons to choose a side, or in the read-only comparison only the conflict's
    /// number and place.
    private func makeStrips(conflictsOnly: Bool) {
        strips.forEach { $0.removeFromSuperview() }
        conflictStrips.forEach { $0.removeFromSuperview() }
        strips = []
        conflictStrips = []
        for index in blocks.indices {
            if conflictsOnly {
                let strip = ConflictStrip()
                addSubview(strip)
                conflictStrips.append(strip)
                continue
            }
            let controls = StripControls()
            controls.onMine = { [weak self] in self?.onChoose?(index, .mine) }
            controls.onTheirs = { [weak self] in self?.onChoose?(index, .theirs) }
            addSubview(controls)
            strips.append(controls)
        }
    }

    private func updateStrips(_ content: Content) {
        marks = []
        for (index, difference) in blocks.enumerated() {
            guard let top = stripTop(of: index) else { continue }
            let frame = NSRect(x: 0, y: top, width: bounds.width, height: FilesMetrics.mergeStrip)
            let isCurrent = index == content.current
            if index < conflictStrips.count {
                conflictStrips[index].frame = frame
                conflictStrips[index].show(
                    index: index,
                    total: blocks.count,
                    context: contexts[index] ?? "",
                    isCurrent: isCurrent
                )
            } else if index < strips.count {
                strips[index].frame = frame
                strips[index].show(
                    index: index,
                    total: blocks.count,
                    context: contexts[index] ?? "",
                    difference: difference,
                    choice: content.choice(of: index),
                    isCurrent: isCurrent,
                    agent: content.agent ?? "disk"
                )
            }
            let rowCount = max(difference.mine.count, difference.theirs.count)
            let height = FilesMetrics.mergeStrip + CGFloat(rowCount) * DesignTokens.Text.code.lineHeight
            let color = content.choice(of: index) == nil ? Theme.Color.statusWaiting : Theme.Color.statusDone
            marks.append(MapMark(top: top, height: height, color: color))
        }
    }

    override func layout() {
        super.layout()
        if let content { updateStrips(content) }
    }

    /// The function or class a difference sits in: `attach()`.
    private static func context(above lines: [String], at number: Int) -> String {
        let numbered = lines.enumerated().suffix(400).map { (number: $0.offset + 1, text: $0.element) }
        let scopes = DiffScopes(lines: numbered)
        guard let definition = scopes.enclosing(line: number, text: "") ?? scopes.definitions.last else { return "" }
        let text = definition.text.trimmingCharacters(in: .whitespaces)
        guard let keyword = text.range(of: #"^(\S+\s+)+?"#, options: .regularExpression) else { return "" }
        let name = text[keyword.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "_" }
        return name.isEmpty ? "" : name + "()"
    }

    private static func colors(_ lines: [String], language: SyntaxLanguage) -> [Int: [SyntaxToken]] {
        let tokens = SyntaxHighlighter.tokens(in: lines.joined(separator: "\n"), language: language)
        var result: [Int: [SyntaxToken]] = [:]
        for (index, lineTokens) in DiffSyntaxColors.perLine(tokens, lines).enumerated() where !lineTokens.isEmpty {
            result[index + 1] = lineTokens
        }
        return result
    }

    // MARK: - Drawing

    /// One drawn row: each side's line laid out with its colours, and the result colour.
    private struct Prepared {
        var mine: (number: Int, line: DiffLineRenderer.Line)?
        var theirs: (number: Int, line: DiffLineRenderer.Line)?
        var mineMode: Mode?
        var theirsMode: Mode?
    }

    /// Lays out every line once per change of the choices, so drawing only paints.
    private func prepare(_ content: Content) {
        prepared = [:]
        for (index, entry) in rows.enumerated() {
            guard case .line(let mine, let theirs, let block) = entry.row else { continue }
            let choice = block.flatMap(content.choice(of:))
            let mineMode: Mode? = block == nil ? nil : (choice == nil ? .open : (choice == .mine ? .keep : .drop))
            let theirsMode: Mode? = block == nil ? nil : (choice == nil ? .open : (choice == .theirs ? .keep : .drop))
            let ranges = words[index]
            prepared[index] = Prepared(
                mine: mine.map { ($0.number, layOut($0, mode: mineMode, words: ranges?.mine ?? [], mine: true)) },
                theirs: theirs.map {
                    ($0.number, layOut($0, mode: theirsMode, words: ranges?.theirs ?? [], mine: false))
                },
                mineMode: mineMode,
                theirsMode: theirsMode
            )
        }
    }

    private func layOut(_ line: (number: Int, text: String), mode: Mode?, words: [Range<Int>], mine: Bool)
        -> DiffLineRenderer.Line
    {
        let tokens = (mine ? colors.mine : colors.theirs)[line.number] ?? []
        let highlights = mode?.word.map { style in words.map { LineHighlight(range: $0, style: style) } } ?? []
        return renderer.line(line.text, color: Theme.Color.textTerminal.nsColor, tokens: tokens, highlights: highlights)
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.Color.surfaceTerminal.nsColor.setFill()
        bounds.intersection(dirtyRect).fill()
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let half = (bounds.width / 2).rounded()
        let lineHeight = DesignTokens.Text.code.lineHeight
        let baseline = ((lineHeight - (font.ascender - font.descender)) / 2 + font.ascender).rounded()
        for (index, entry) in rows.enumerated() {
            guard entry.top + lineHeight >= dirtyRect.minY, entry.top <= dirtyRect.maxY,
                let row = prepared[index]
            else { continue }
            let mine = Side(x: 0, width: half, mode: row.mineMode, line: row.mine)
            let theirs = Side(x: half, width: bounds.width - half, mode: row.theirsMode, line: row.theirs)
            for side in [mine, theirs] {
                draw(side, top: entry.top, baseline: baseline, context: context)
            }
        }
        Theme.Color.borderDivider.nsColor.setFill()
        NSRect(x: half, y: dirtyRect.minY, width: 1, height: dirtyRect.height).fill()
        // Each column's gutter ends in the editor's 1-point separator.
        for x in [0, half] {
            NSRect(
                x: x + FilesMetrics.gutterWidth - FilesMetrics.gutterDivider,
                y: dirtyRect.minY,
                width: FilesMetrics.gutterDivider,
                height: dirtyRect.height
            ).fill()
        }
    }

    private enum Mode {
        case open
        case keep
        case drop

        var fill: RGBA {
            switch self {
            case .open: Theme.Color.promptFill
            case .keep: Theme.Color.diffAddFill
            case .drop: Theme.Color.diffDelFill
            }
        }

        var bar: RGBA {
            switch self {
            case .open: Theme.Color.promptBorder
            case .keep: Theme.Color.statusDone
            case .drop: Theme.Color.statusError
            }
        }

        var word: LineHighlight.Style? {
            switch self {
            case .open: nil
            case .keep: .addedWord
            case .drop: .removedWord
            }
        }
    }

    /// One half of a row as it is drawn.
    private struct Side {
        var x: CGFloat
        var width: CGFloat
        var mode: Mode?
        var line: (number: Int, line: DiffLineRenderer.Line)?
    }

    private func draw(_ side: Side, top: CGFloat, baseline: CGFloat, context: CGContext) {
        typealias Dims = FilesMetrics
        let lineHeight = DesignTokens.Text.code.lineHeight
        if let mode = side.mode {
            mode.fill.nsColor.setFill()
            NSRect(x: side.x, y: top, width: side.width, height: lineHeight).fill()
            mode.bar.nsColor.setFill()
            NSRect(x: side.x + Dims.numberColumn, y: top, width: Dims.changeBarWidth, height: lineHeight).fill()
        }
        guard let line = side.line else { return }
        let number = NSAttributedString(
            string: "\(line.number)",
            attributes: [.font: font, .foregroundColor: Theme.Color.textFaint.nsColor]
        )
        let numberWidth = number.size().width
        number.draw(
            at: NSPoint(
                x: side.x + Dims.numberColumn - Dims.numberPadding - numberWidth,
                y: top + baseline - font.ascender
            )
        )
        let textX = side.x + Dims.codeOrigin
        context.saveGState()
        context.clip(to: CGRect(x: textX, y: top, width: side.x + side.width - textX, height: lineHeight))
        renderer.draw(line.line, x: textX, rowTop: top, baseline: baseline, in: context)
        context.restoreGState()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let lineHeight = DesignTokens.Text.code.lineHeight
        let hit = rows.last { $0.top <= point.y }
        guard let hit, point.y < hit.top + lineHeight else { return }
        if case .line(_, _, let block?) = hit.row { onFocus?(block) }
    }
}

/// The strip over one difference: number, context and who changed it; a button over each side.
private final class StripControls: Surface {
    var onMine: (() -> Void)?
    var onTheirs: (() -> Void)?
    private let number = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let context = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let who = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let mine = StripButton()
    private let theirs = StripButton()
    private let statusDot = StatusDotView(.waiting, diameter: Metrics.dotMedium)
    private let status = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.statusWaiting)
    private let accentEdge = Surface(background: Theme.Color.accent)
    private let middle = Surface(background: Theme.Color.borderDivider)

    init() {
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.top, .bottom]
        mine.onPress = { [weak self] in self?.onMine?() }
        theirs.onPress = { [weak self] in self?.onTheirs?() }
        [number, context, who, mine, theirs, statusDot, status, accentEdge, middle].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // swiftlint:disable:next function_parameter_count
    func show(
        index: Int,
        total: Int,
        context text: String,
        difference: ThreeWayMerge.Difference,
        choice: ThreeWayMerge.Side?,
        isCurrent: Bool,
        agent: String
    ) {
        number.stringValue = "\(index + 1) of \(total)"
        number.color = isCurrent ? Theme.Color.textPrimary : Theme.Color.textMuted
        context.stringValue = text
        context.color = isCurrent ? Theme.Color.syntaxFunction : Theme.Color.textMuted
        who.stringValue =
            switch difference.origin {
            case .theirs: agent == "disk" ? "changed on disk" : "changed by \(agent)"
            case .mine: "changed by you"
            case .both: agent == "disk" ? "changed by you and on disk" : "changed by you and \(agent)"
            }
        background = isCurrent ? Theme.Color.surfaceChrome : Theme.Color.surfaceSidebar
        accentEdge.isHidden = !isCurrent
        mine.show(chosen: choice == .mine, idle: "Use mine", done: "Using mine")
        theirs.show(chosen: choice == .theirs, idle: "Use \(agent)'s", done: "Using \(agent)'s")
        switch (choice, difference.origin) {
        case (nil, _):
            status.stringValue = "Choose a side"
        case (.theirs, .theirs):
            status.stringValue = agent == "disk" ? "Taken: only the disk changed it" : "Taken: only \(agent) changed it"
        case (.mine, .mine):
            status.stringValue = "Kept: only you changed it"
        default:
            status.stringValue = "Chosen"
        }
        status.color = choice == nil ? Theme.Color.statusWaiting : Theme.Color.textBody
        statusDot.style = choice == nil ? .waiting : .done
        needsLayout = true
    }

    override func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let height = bounds.height
        let half = (bounds.width / 2).rounded()
        let gap = DesignTokens.Space.s8
        accentEdge.frame = NSRect(x: 0, y: 0, width: Metrics.activeTabLine, height: height)
        middle.frame = NSRect(x: half, y: 0, width: 1, height: height)
        var x = DesignTokens.Space.s16
        for label in [number, context] where !label.stringValue.isEmpty {
            let width = label.fittingWidth
            place(label, x: x, height: height, width: width)
            x += width + gap - DesignTokens.Space.s4
        }
        let mineWidth = mine.fittingWidth
        mine.frame = NSRect(
            x: half - gap - mineWidth,
            y: (height - Dims.mergeStripButton) / 2,
            width: mineWidth,
            height: Dims.mergeStripButton
        )
        place(who, x: x, height: height, width: max(0, mine.frame.minX - x - gap))
        let theirsWidth = theirs.fittingWidth
        theirs.frame = NSRect(
            x: half + gap,
            y: (height - Dims.mergeStripButton) / 2,
            width: theirsWidth,
            height: Dims.mergeStripButton
        )
        let statusWidth = status.fittingWidth
        place(status, x: bounds.width - DesignTokens.Space.s16 - statusWidth, height: height, width: statusWidth)
        let dot = Metrics.dotMedium
        statusDot.frame = NSRect(
            x: status.frame.minX - DesignTokens.Space.s6 - dot,
            y: (height - dot) / 2,
            width: dot,
            height: dot
        )
    }
}

/// The strip over one conflict of the read-only comparison: `1 of 2 open() conflict` over the left side,
/// `● Both changed` at the right; nothing to choose.
private final class ConflictStrip: Surface {
    private let number = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let context = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let word = TextLabel("conflict", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let statusDot = StatusDotView(.waiting, diameter: Metrics.dotMedium)
    private let status = TextLabel("Both changed", style: DesignTokens.Text.small, color: Theme.Color.statusWaiting)
    private let accentEdge = Surface(background: Theme.Color.accent)
    private let middle = Surface(background: Theme.Color.borderDivider)

    init() {
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.top, .bottom]
        [number, context, word, statusDot, status, accentEdge, middle].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(index: Int, total: Int, context text: String, isCurrent: Bool) {
        number.stringValue = "\(index + 1) of \(total)"
        number.color = isCurrent ? Theme.Color.textPrimary : Theme.Color.textMuted
        context.stringValue = text
        context.color = isCurrent ? Theme.Color.syntaxFunction : Theme.Color.textMuted
        background = isCurrent ? Theme.Color.surfaceChrome : Theme.Color.surfaceSidebar
        accentEdge.isHidden = !isCurrent
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let half = (bounds.width / 2).rounded()
        let gap = DesignTokens.Space.s8
        accentEdge.frame = NSRect(x: 0, y: 0, width: Metrics.activeTabLine, height: height)
        middle.frame = NSRect(x: half, y: 0, width: 1, height: height)
        var x = DesignTokens.Space.s16
        for label in [number, context, word] where !label.stringValue.isEmpty {
            let width = min(label.fittingWidth, max(0, half - gap - x))
            place(label, x: x, height: height, width: width)
            x += width + gap - DesignTokens.Space.s4
        }
        let statusWidth = status.fittingWidth
        place(status, x: bounds.width - DesignTokens.Space.s16 - statusWidth, height: height, width: statusWidth)
        let dot = Metrics.dotMedium
        statusDot.frame = NSRect(
            x: status.frame.minX - DesignTokens.Space.s6 - dot,
            y: (height - dot) / 2,
            width: dot,
            height: dot
        )
    }
}

/// `Use mine` / `✓ Using mine` over one side of a difference.
private final class StripButton: Surface {
    var onPress: (() -> Void)?
    private let tick = PathButton(
        path: FilesIcon.tick,
        iconSize: FilesMetrics.mergeTick,
        lineWidth: FilesMetrics.tickStroke
    )
    private let label = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody)
    private var chosen = false

    init() {
        super.init(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.sm)
        tick.color = Theme.Color.statusDone
        showsPointingHand = true
        tick.onPress = { [weak self] in self?.onPress?() }
        [tick, label].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(chosen: Bool, idle: String, done: String) {
        self.chosen = chosen
        label.stringValue = chosen ? done : idle
        label.color = chosen ? Theme.Color.textPrimary : Theme.Color.textBody
        background = chosen ? Theme.Color.surfacePressed : nil
        tick.isHidden = !chosen
        needsLayout = true
    }

    var fittingWidth: CGFloat {
        DesignTokens.Space.s10 * 2 + label.fittingWidth - DesignTokens.Space.s4
            + (chosen ? FilesMetrics.mergeTick + DesignTokens.Space.s6 : 0)
    }

    override func layout() {
        super.layout()
        var x = DesignTokens.Space.s10
        if chosen {
            tick.frame = NSRect(
                x: x,
                y: (bounds.height - FilesMetrics.mergeTick) / 2,
                width: FilesMetrics.mergeTick,
                height: FilesMetrics.mergeTick
            )
            x += FilesMetrics.mergeTick + DesignTokens.Space.s6
        }
        place(label, x: x, height: bounds.height, width: bounds.width - x)
    }

    override func mouseDown(with event: NSEvent) {
        onPress?()
    }
}

/// The map right of the comparison: one mark per difference, coloured by its state.
private final class MergeMap: Surface {
    private var views: [Surface] = []

    init() {
        super.init(background: Theme.Color.surfaceTerminal)
        dividers = [.left]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var marks: [MapMark] = []
    private var total: CGFloat = 1

    func show(_ marks: [MapMark], total: CGFloat) {
        self.total = max(total, 1)
        if marks.count != views.count {
            views.forEach { $0.removeFromSuperview() }
            views = marks.map { _ in
                let view = Surface(cornerRadius: FilesMetrics.markRadius)
                addSubview(view)
                return view
            }
        }
        for (view, mark) in zip(views, marks) { view.background = mark.color }
        self.marks = marks
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let inset = FilesMetrics.changeMapInset
        let top = FilesMetrics.mergeHeader
        let height = bounds.height - top
        for (view, mark) in zip(views, marks) {
            view.frame = NSRect(
                x: inset,
                y: top + mark.top / total * height,
                width: bounds.width - inset * 2,
                height: max(DesignTokens.Space.s2, mark.height / total * height)
            )
        }
    }
}

/// A difference on the map: where it is in the comparison and the colour of its state.
private struct MapMark {
    var top: CGFloat
    var height: CGFloat
    var color: RGBA
}
