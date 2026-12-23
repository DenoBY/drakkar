import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The tab of a file of a commit, opened from the Git log: Review's diff of the file, read-only, under a header
/// with the file, the commit's chip, its counts and Open commit in Review.
///
/// Whole file, Changes and Final open as Settings › Open files as says, as in Review. No notes, no rollback, no
/// footer. A tab brought back after a launch whose commit is gone says so, with Close tab.
@MainActor
protocol CommitDiffTabProject: CommitFileDiffProject {
    var windowApp: (any ProjectWindowApp)? { get }
    var tabState: ProjectTabs { get }
}

extension ProjectStore: CommitDiffTabProject {}

final class CommitDiffTabView: FlippedView, DiffViewDelegate, CustomTabView {
    private var model: CommitFileDiff
    private weak var project: (any CommitDiffTabProject)?
    private weak var tab: TabModel?
    /// Open commit in Review: the whole commit in Review at this file.
    private let openInReview: (Commit, CommitFileTab) -> Void
    private let header = CommitDiffHeader()
    private let diffView = DiffView(options: DiffView.Options(lines: .read, namesUnreadable: true))
    /// Over the diff while it shows a changed image or PDF: its versions as pictures.
    private let pictures = ReviewPictureCompare()
    /// The commit is gone, or git could not read it: centred where the diff would be.
    private var empty: NSView?
    /// The phase `empty` was made for.
    private var emptyPhase = CommitFileDiff.Phase.loading
    private var openMode: ReviewOpenModeFollow
    /// The tab came forward while its diff was still read.
    private var wantsKeyboard = false
    private var shown: CommitFileDiff.Shown?
    private var loop: ObservationLoop?

    /// Creates the view of the tab `tab` of `project`, showing `file`.
    init(
        _ file: CommitFileTab,
        tab: TabModel,
        project: any CommitDiffTabProject,
        openInReview: @escaping (Commit, CommitFileTab) -> Void
    ) {
        model = CommitFileDiff(file, project: project)
        self.project = project
        self.tab = tab
        self.openInReview = openInReview
        openMode = ReviewOpenModeFollow(project.windowApp?.settings.reviewOpenMode ?? .diff)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.Color.surfaceTerminal.nsColor.cgColor
        diffView.delegate = self
        diffView.revision = file.shortHash
        diffView.mode = openMode.openingMode
        diffView.isHidden = true
        pictures.mode = diffView.mode
        pictures.keymap = { [weak project] in project?.windowApp?.settings.keymap ?? [:] }
        diffView.keymap = { [weak project] in project?.windowApp?.settings.keymap ?? [:] }
        pictures.isHidden = true
        header.isHidden = true
        header.modes.onChange = { [weak self] index in
            guard let self else { return }
            diffView.mode = DiffModeSegments.modes[index]
            pictures.mode = diffView.mode
        }
        header.modes.selectedIndex = DiffModeSegments.modes.firstIndex(of: diffView.mode) ?? 1
        header.review.onPress = { [weak self] in
            guard let self, let commit = shown?.commit else { return }
            self.openInReview(commit, model.file)
        }
        [header, diffView, pictures].forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
        model.load()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ content: CustomTabContent) -> Bool {
        guard let file = CommitFileTab(content) else { return false }
        guard file != model.file, let project else { return true }
        model = CommitFileDiff(file, project: project)
        shown = nil
        diffView.revision = file.shortHash
        loop?.renderNow()
        model.load()
        return true
    }

    func takeKeyboard() {
        guard !diffView.isHidden else {
            // Brought forward before its diff was read: the diff takes the keyboard once it shows.
            wantsKeyboard = true
            return
        }
        if pictures.isHidden { diffView.takeKeyboard() } else { pictures.takeKeyboard() }
    }

    private func render() {
        let phase = model.phase
        // As Settings promises, a new Open files as applies to the file shown at once.
        if let mode = openMode.take(project?.windowApp?.settings.reviewOpenMode ?? .diff) {
            diffView.mode = mode
            pictures.mode = mode
            header.modes.selectedIndex = DiffModeSegments.modes.firstIndex(of: mode) ?? 1
        }
        switch phase {
        case .loading:
            showEmpty(nil, phase: phase)
        case .shown(let shown):
            showEmpty(nil, phase: .loading)
            show(shown)
        case .missing:
            showEmpty(missingView(), phase: phase)
        case .failed(let message):
            showEmpty(EmptyStateView(title: "Can't show \(model.file.name)", message: message), phase: phase)
        }
        needsLayout = true
    }

    private func show(_ shown: CommitFileDiff.Shown) {
        guard shown != self.shown else { return }
        self.shown = shown
        header.show(shown, file: model.file)
        diffView.document = DiffDocument(diff: shown.diff, newFileLines: shown.newFileLines)
        pictures.show(shown.pictures, path: shown.file.path)
        header.isHidden = false
        diffView.isHidden = false
        // The diff stays under the pictures: its keys work from them, and it says why when nothing was read.
        pictures.isHidden = !pictures.showsPictures
        if wantsKeyboard, !isHiddenOrHasHiddenAncestor { takeKeyboard() }
        wantsKeyboard = false
    }

    /// Puts `view` where the diff would be, once per phase: a render that changes nothing keeps it.
    private func showEmpty(_ view: @autoclosure () -> NSView?, phase: CommitFileDiff.Phase) {
        guard phase != emptyPhase else { return }
        emptyPhase = phase
        empty?.removeFromSuperview()
        empty = view()
        guard let empty else { return }
        header.isHidden = true
        diffView.isHidden = true
        pictures.isHidden = true
        addSubview(empty)
    }

    private func missingView() -> MissingCommitView {
        MissingCommitView(hash: model.file.shortHash) { [weak self] in
            guard let self, let project, let tab else { return }
            project.tabState.requestClose(tab)
        }
    }

    override func layout() {
        super.layout()
        let headerHeight = header.isHidden ? 0 : ReviewMetrics.diffHeaderHeight
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
        diffView.frame = NSRect(
            x: 0,
            y: headerHeight,
            width: bounds.width,
            height: max(0, bounds.height - headerHeight)
        )
        pictures.frame = diffView.frame
        empty?.frame = bounds
    }

    override func keyDown(with event: NSEvent) {
        if !diffView.performCommandKey(event) { super.keyDown(with: event) }
    }

    // MARK: - DiffViewDelegate

    func diffView(_ diffView: DiffView, didChangeModeTo mode: DiffMode) {
        header.modes.selectedIndex = DiffModeSegments.modes.firstIndex(of: mode) ?? 1
        pictures.mode = mode
    }
}

/// A tab's own view that takes the keyboard when its tab comes forward.
@MainActor
protocol CustomTabView: NSView {
    func takeKeyboard()
    /// Shows what the tab holds now, as the preview tab goes from file to file; false when the view cannot.
    func show(_ content: CustomTabContent) -> Bool
}

// MARK: - Header

/// `daemon/session.py  ◦ a41c9e2  +18 −4  Open commit in Review` and the view switch.
private final class CommitDiffHeader: Surface {
    let modes = SegmentedControl(DiffModeSegments.all, selectedIndex: 1, size: .medium)
    /// Open commit in Review.
    let review = DottedLink("Open commit in Review", font: DesignTokens.Text.small.nsFont, color: Theme.Color.textMuted)
    private let icon = FileIconView(outlineSize: FilesMetrics.tabIcon, outlineColor: Theme.Color.textPrimary)
    private let path = TextLabel("", font: Typography.monoRow, color: Theme.Color.textPrimary)
    private let chip = ReviewCommitChip(closes: false)
    private let stats = TextLabel("", font: ReviewType.mono12, color: Theme.Color.textMuted)

    init() {
        super.init(background: Theme.Color.surfaceChrome)
        dividers = [.bottom]
        review.toolTip = "The whole commit in Review: its files in the panel, this one selected"
        path.lineBreakMode = .byTruncatingHead
        [icon, path, chip, stats, review, modes].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ shown: CommitFileDiff.Shown, file: CommitFileTab) {
        icon.content = FileIconContent(fileName: file.name)
        path.stringValue = file.path
        chip.show(shown.commit, against: file.parent)
        stats.attributedStringValue =
            RichText.counts(shown.file.additions, shown.file.deletions, font: ReviewType.mono12)
            .value
        stats.isHidden = shown.file.unreadable != nil
        needsLayout = true
    }

    /// The view switch stays whole on the right; on the left the link goes first, then the counts, and the path
    /// shortens from its start.
    override func layout() {
        super.layout()
        let gap = ReviewMetrics.headerGap
        // The band above the bottom divider: its middle is the tab strip's line.
        let height = bounds.height - 1
        let modesSize = modes.fittingSize
        let modesX = bounds.width - DesignTokens.Space.s16 - modesSize.width
        modes.frame = NSRect(
            x: modesX,
            y: (height - modesSize.height) / 2,
            width: modesSize.width,
            height: modesSize.height
        )
        var x = DesignTokens.Space.s16
        place(icon, x: x, height: height, width: FileIcon.slot)
        x += FileIcon.slot + DesignTokens.Space.s8
        typealias Part = CommitDiffHeaderFit.Part
        let pathMinimum = CommitDiffHeaderFit.textMinimum
        let parts: [(NSView, Part)] = [
            (path, Part(width: path.fittingWidth, gap: 0, gives: .shortens(to: pathMinimum), rank: 3)),
            (chip, Part(width: chip.fittingWidth, gap: gap, gives: .goes, rank: 2)),
            (stats, Part(width: stats.isHidden ? 0 : stats.fittingWidth, gap: gap, gives: .goes, rank: 1)),
            (review, Part(width: review.fittingSize.width, gap: gap, gives: .goes, rank: 0)),
        ]
        let widths = CommitDiffHeaderFit.plan(budget: modesX - gap - x, parts: parts.map(\.1))
        for ((view, part), width) in zip(parts, widths) {
            view.isHidden = width == nil || (view === stats && stats.attributedStringValue.length == 0)
            guard let width, !view.isHidden else { continue }
            if view !== path { x += part.gap }
            if view === review {
                let linkHeight = review.fittingSize.height
                review.frame = NSRect(x: x, y: (height - linkHeight) / 2 + 1, width: width, height: linkHeight)
            } else if view === chip {
                let chipHeight = SegmentedControl.Size.medium.segmentHeight
                chip.frame = NSRect(x: x, y: (height - chipHeight) / 2, width: width, height: chipHeight)
            } else {
                place(view, x: x, height: height, width: width)
            }
            x += width
        }
        path.toolTip = path.frame.width < path.fittingWidth ? path.stringValue : nil
    }
}

// MARK: - Missing commit

/// `Commit a41c9e2 is not in the repository` and Close tab, centred in the tab.
private final class MissingCommitView: FlippedView {
    private let title = TextLabel("", font: ReviewType.strong, color: Theme.Color.textPrimary)
    private let close: ChromeButton

    init(hash: String, close: @escaping () -> Void) {
        self.close = ChromeButton("Close tab", style: .secondary, onPress: close)
        super.init(frame: .zero)
        title.attributedStringValue =
            RichText()
            .add("Commit ", ReviewType.strong, Theme.Color.textPrimary)
            .add(hash, Typography.monoRow, Theme.Color.textPrimary)
            .add(" is not in the repository", ReviewType.strong, Theme.Color.textPrimary)
            .value
        [title, self.close].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let titleSize = title.fittingSize
        let buttonSize = close.intrinsicContentSize
        let gap = ReviewMetrics.missingCommitGap
        let top = ((bounds.height - titleSize.height - gap - buttonSize.height) / 2).rounded()
        title.frame = NSRect(
            x: ((bounds.width - titleSize.width) / 2).rounded(),
            y: top,
            width: min(titleSize.width, bounds.width),
            height: titleSize.height
        )
        close.frame = NSRect(
            x: ((bounds.width - buttonSize.width) / 2).rounded(),
            y: top + titleSize.height + gap,
            width: buttonSize.width,
            height: buttonSize.height
        )
    }
}
