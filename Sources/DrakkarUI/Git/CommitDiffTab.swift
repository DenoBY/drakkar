import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the commit diff tab, from `CommitDiff.dc.html`: the commit row at least 44 tall with
/// `padding: 6px 16px`, the file row 38 with `padding: 0 8px 0 16px`, buttons 28.
private enum CommitDiffMetrics {
    static let commitRow: CGFloat = 44
    static let fileRow: CGFloat = 38
    static let button: CGFloat = 28
    static let copyIcon: CGFloat = 13
    static let gap: CGFloat = 10
    static let fileRightPadding: CGFloat = 8
    /// How long Copy hash says Copied.
    static let copiedFor: Duration = .seconds(2)
}

/// The commit diff tab: what one commit did to one file, read-only, with Prev and Next file.
///
/// The diff has the line cursor, selection and copy keys of Review, without notes; ⌥↓ and ⌥↑ step
/// through the files as Next and Prev do.
final class CommitDiffTab: FlippedView, DiffViewDelegate {
    private let store: CommitDiffStore
    private let commitRow = Surface(background: Theme.Color.surfaceChrome)
    private let subject = TextLabel("", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    private let meta = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let copy = ChromeButton("Copy hash", icon: .copy, style: .outline)
    private let fileRow = Surface(background: Theme.Color.surfaceSidebar)
    private let letter: TextLabel
    private let path = TextLabel("", font: Typography.monoRow, color: Theme.Color.textMuted)
    private let counts = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let kind = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let previous = TextIconButton("Prev file", icon: .chevronLeft, iconFirst: true)
    private let position = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let next = TextIconButton("Next file", icon: .chevronRight, iconFirst: false)
    private let diffView = DiffView(options: DiffView.Options(lines: .copy))
    private let message = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private var loop: ObservationLoop?
    private var copiedTask: Task<Void, Never>?

    init(store: CommitDiffStore) {
        self.store = store
        let bold = NSFontManager.shared.convert(DesignTokens.Text.monoSmall.nsFont, toHaveTrait: .boldFontMask)
        letter = TextLabel("", font: bold, color: Theme.Color.textMuted)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.Color.surfaceTerminal.nsColor.cgColor
        commitRow.dividers = [.bottom]
        fileRow.dividers = [.bottom]
        copy.iconSize = CommitDiffMetrics.copyIcon
        copy.textFont = DesignTokens.Text.small.nsFont
        copy.onPress = { [weak self] in self?.copyHash() }
        previous.onClick = { [weak store] in Task { await store?.step(by: -1) } }
        next.onClick = { [weak store] in Task { await store?.step(by: 1) } }
        diffView.delegate = self
        [subject, meta, copy].forEach(commitRow.addSubview)
        [letter, path, counts, kind, previous, position, next].forEach(fileRow.addSubview)
        [commitRow, fileRow, diffView, message].forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func render() {
        guard let commit = store.commit else { return }
        subject.stringValue = commit.subject
        let font = DesignTokens.Text.monoSmall.nsFont
        let text = NSMutableAttributedString(
            attributedString: GitFormat.text(GitText.short(commit.hash), font, Theme.Color.statusWaiting)
        )
        text.append(GitFormat.text("   \(commit.author)   \(GitFormat.date(commit.date))", font, Theme.Color.textMuted))
        meta.attributedStringValue = text
        copy.toolTip = "Copy the full hash of \(GitText.short(commit.hash))"
        let file = store.file
        let filePath = store.path ?? ""
        let slash = filePath.lastIndex(of: "/").map { filePath.index(after: $0) } ?? filePath.startIndex
        let pathText = NSMutableAttributedString(
            attributedString: GitFormat.text(String(filePath[..<slash]), Typography.monoRow, Theme.Color.textMuted)
        )
        pathText.append(GitFormat.text(String(filePath[slash...]), Typography.monoRow, Theme.Color.textPrimary))
        path.attributedStringValue = pathText
        letter.stringValue = file.map { GitColors.letter($0.kind) } ?? ""
        letter.color = file.map { GitColors.kind($0.kind) } ?? Theme.Color.textMuted
        counts.attributedStringValue =
            file.map { GitFormat.counts(additions: $0.additions, deletions: $0.deletions, font: font) }
            ?? NSAttributedString()
        kind.stringValue = file.map { "\(GitColors.word($0.kind)) · read-only" } ?? "read-only"
        let index = store.index ?? 0
        position.stringValue = store.files.isEmpty ? "" : "\(index + 1) of \(store.files.count)"
        previous.isEnabled = index > 0
        next.isEnabled = index + 1 < store.files.count
        previous.toolTip =
            index > 0 ? "Previous file: \(store.files[index - 1].name)" : "This is the first file of the commit"
        next.toolTip =
            index + 1 < store.files.count
            ? "Next file: \(store.files[index + 1].name)" : "This is the last file of the commit"
        if let diff = store.diff {
            let document = DiffDocument(diff: diff, newFileLines: store.newLines)
            if diffView.document != document { diffView.document = document }
        }
        message.stringValue = store.error ?? (store.diff?.isBinary == true ? "Binary file: no text to show" : "")
        message.isHidden = message.stringValue.isEmpty
        needsLayout = true
    }

    func diffView(_ diffView: DiffView, stepFileBy offset: Int) {
        Task { [weak store] in await store?.step(by: offset) }
    }

    private func copyHash() {
        guard let hash = store.commit?.hash else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(hash, forType: .string)
        copy.title = "Copied"
        needsLayout = true
        copiedTask?.cancel()
        copiedTask = Task { [weak self] in
            try? await Task.sleep(for: CommitDiffMetrics.copiedFor)
            guard !Task.isCancelled, let self else { return }
            self.copy.title = "Copy hash"
            self.needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        typealias Dims = CommitDiffMetrics
        let width = bounds.width
        let side = DesignTokens.Space.s16
        commitRow.frame = NSRect(x: 0, y: 0, width: width, height: Dims.commitRow)
        let copyWidth = copy.intrinsicContentSize.width
        copy.frame = NSRect(
            x: width - side - copyWidth,
            y: (Dims.commitRow - Dims.button) / 2,
            width: copyWidth,
            height: Dims.button
        )
        let subjectWidth = min(subject.fittingWidth, copy.frame.minX - side - Dims.gap - meta.fittingWidth)
        commitRow.place(subject, x: side, height: Dims.commitRow - 1, width: max(0, subjectWidth))
        commitRow.place(
            meta,
            x: side + max(0, subjectWidth) + Dims.gap,
            height: Dims.commitRow - 1,
            width: min(meta.fittingWidth, max(0, copy.frame.minX - side - subjectWidth - Dims.gap * 2))
        )

        fileRow.frame = NSRect(x: 0, y: Dims.commitRow, width: width, height: Dims.fileRow)
        let rowHeight = Dims.fileRow - 1
        var right = width - Dims.fileRightPadding
        next.frame = NSRect(
            x: right - next.fittingWidth,
            y: (rowHeight - Dims.button) / 2,
            width: next.fittingWidth,
            height: Dims.button
        )
        right = next.frame.minX - DesignTokens.Space.s2
        fileRow.place(position, x: right - position.fittingWidth, height: rowHeight, width: position.fittingWidth)
        right -= position.fittingWidth + DesignTokens.Space.s2
        previous.frame = NSRect(
            x: right - previous.fittingWidth,
            y: (rowHeight - Dims.button) / 2,
            width: previous.fittingWidth,
            height: Dims.button
        )
        right = previous.frame.minX - Dims.gap
        var x = side
        fileRow.place(letter, x: x, height: rowHeight, width: letter.fittingWidth)
        x += letter.fittingWidth + Dims.gap
        let tail = counts.fittingWidth + kind.fittingWidth + Dims.gap * 2
        let pathWidth = max(0, min(path.fittingWidth, right - x - tail))
        fileRow.place(path, x: x, height: rowHeight, width: pathWidth)
        x += pathWidth + Dims.gap
        fileRow.place(counts, x: x, height: rowHeight, width: counts.fittingWidth)
        x += counts.fittingWidth + Dims.gap
        fileRow.place(kind, x: x, height: rowHeight, width: max(0, min(kind.fittingWidth, right - x)))

        let top = Dims.commitRow + Dims.fileRow
        diffView.frame = NSRect(x: 0, y: top, width: width, height: max(0, bounds.height - top))
        place(message, x: side, top: top + DesignTokens.Space.s16, height: Dims.button, width: width - side * 2)
    }
}
