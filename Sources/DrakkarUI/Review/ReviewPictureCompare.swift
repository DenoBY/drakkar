import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Which version of a changed picture a half of ``ReviewPictureCompare`` shows.
enum ReviewPictureHalf: Hashable, CaseIterable {
    case before
    case after

    /// The caption over the half.
    var caption: String {
        switch self {
        case .before: "Before"
        case .after: "After"
        }
    }

    /// Returns the halves Review shows of a changed picture: in Changes the old version beside the new one, in Whole
    /// file and Final the new one alone, or the old one of a deleted file.
    ///
    /// - Parameters:
    ///   - pictures: The versions read; an added file has no old one, a deleted file no new one.
    ///   - mode: The mode of the header.
    /// - Returns: The halves left to right.
    static func shown(of pictures: ReviewPictures, in mode: DiffMode) -> [ReviewPictureHalf] {
        switch mode {
        case .changes:
            allCases.filter { pictures.side($0) != nil }
        case .wholeFile, .final:
            pictures.after != nil ? [.after] : pictures.before != nil ? [.before] : []
        }
    }
}

extension ReviewPictures {
    /// The version a half shows, `nil` when the change has none.
    func side(_ half: ReviewPictureHalf) -> ReviewPictureSide? {
        switch half {
        case .before: before
        case .after: after
        }
    }
}

/// A changed image or PDF in Review, in place of the diff: its versions in the picture viewer of Files, each with
/// its caption over it and its size under it, side by side in Changes.
final class ReviewPictureCompare: FlippedView {
    /// The mode of the header, which picks the versions shown.
    var mode = DiffMode.changes {
        didSet { if mode != oldValue { arrange() } }
    }
    /// The user's keymap, for the zoom keys and the tooltips.
    var keymap: () -> [String: String] = { [:] }
    /// True while it shows a changed picture.
    private(set) var showsPictures = false

    private var pictures: ReviewPictures?
    private var path: String?
    private var panes: [ReviewPictureHalf: PicturePane] = [:]
    private var halves: [ReviewPictureHalf] = []
    private let divider = Surface(background: Theme.Color.borderDivider)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = Theme.Color.surfaceTerminal.nsColor.cgColor
        divider.isHidden = true
        addSubview(divider)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the versions of a changed file; `nil` shows nothing.
    ///
    /// - Parameters:
    ///   - pictures: The versions read.
    ///   - path: The file's path; another file starts from new viewers, so its zoom is not the last file's.
    func show(_ pictures: ReviewPictures?, path: String?) {
        if path != self.path || pictures?.kind != self.pictures?.kind {
            panes.values.forEach { $0.removeFromSuperview() }
            panes = [:]
        }
        self.pictures = pictures
        self.path = path
        showsPictures = pictures != nil
        arrange()
    }

    /// Puts the keyboard into the first version shown, for the zoom keys; the keys of the diff go on to Review.
    func takeKeyboard() {
        guard let half = halves.first, let pane = panes[half] else { return }
        window?.makeFirstResponder(pane.keyView)
    }

    private func arrange() {
        halves = pictures.map { ReviewPictureHalf.shown(of: $0, in: mode) } ?? []
        let name = path.map { ($0 as NSString).lastPathComponent } ?? ""
        for half in ReviewPictureHalf.allCases {
            guard halves.contains(half), let pictures, let side = pictures.side(half) else {
                panes[half]?.isHidden = true
                continue
            }
            let pane = panes[half] ?? makePane(half, kind: pictures.kind)
            pane.show(side, name: name)
            pane.isHidden = false
        }
        divider.isHidden = halves.count < 2
        needsLayout = true
    }

    private func makePane(_ half: ReviewPictureHalf, kind: PictureKind) -> PicturePane {
        let pane = PicturePane(half: half, kind: kind)
        pane.viewer.keymap = { [weak self] in self?.keymap() ?? [:] }
        addSubview(pane, positioned: .below, relativeTo: divider)
        panes[half] = pane
        return pane
    }

    override func layout() {
        super.layout()
        let line = ReviewMetrics.pictureDivider
        let count = CGFloat(max(halves.count, 1))
        let width = ((bounds.width - line * (count - 1)) / count).rounded(.down)
        var x: CGFloat = 0
        for (index, half) in halves.enumerated() {
            let isLast = index == halves.count - 1
            let paneWidth = isLast ? bounds.width - x : width
            panes[half]?.frame = NSRect(x: x, y: 0, width: paneWidth, height: bounds.height)
            x += paneWidth
            if !isLast {
                divider.frame = NSRect(x: x, y: 0, width: line, height: bounds.height)
                x += line
            }
        }
    }
}

/// One version of a changed picture: its caption, the picture viewer, and the picture's size and bytes; words in
/// place of the picture when the version was not read.
private final class PicturePane: FlippedView {
    let viewer: PictureViewer
    private let caption: TextLabel
    private let message = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textMuted)
    private let info = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private var shown: ReviewPictureSide?
    /// Reads shown so far; numbers ``PictureBytes/version``, so the viewer decodes each read once.
    private var reads = 0
    private var bytes: Int?

    init(half: ReviewPictureHalf, kind: PictureKind) {
        viewer = PictureViewer(kind: kind)
        caption = TextLabel(half.caption, style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
        super.init(frame: .zero)
        [caption, info, message].forEach { $0.alignment = .center }
        message.isHidden = true
        viewer.onFacts = { [weak self] facts in self?.showInfo(facts) }
        [viewer, caption, message, info].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The view that takes the keyboard for the zoom keys.
    var keyView: NSView { viewer.keyView }

    func show(_ side: ReviewPictureSide, name: String) {
        guard side != shown else { return }
        shown = side
        switch side {
        case .bytes(let data):
            bytes = data.count
            reads += 1
            viewer.isHidden = false
            message.isHidden = true
            info.isHidden = false
            showInfo(nil)
            viewer.show(PictureBytes(data: data, version: reads), name: name)
        case .tooLarge(let size):
            let words =
                size.map { UnreadableText.tooLarge(bytes: $0).sentence(name: name, use: "show") }
                ?? "\(name) is too large to show (over \(UnreadableText.size(PictureKind.largestRead)))"
            showMessage(words)
        case .unread:
            showMessage("\(name) could not be read")
        }
        needsLayout = true
    }

    private func showMessage(_ words: String) {
        bytes = nil
        viewer.isHidden = true
        message.stringValue = words
        message.isHidden = false
        info.isHidden = true
    }

    /// `1280 × 800 · 245 KB` under an image, `Page 2 of 5 · 1.2 MB` under a PDF; the bytes alone while the
    /// viewer shows no picture.
    private func showInfo(_ facts: ViewerFacts?) {
        info.stringValue = StatusFileInfo.text(facts: facts, type: nil, bytes: bytes)
    }

    override func layout() {
        super.layout()
        let top = ReviewMetrics.pictureCaptionHeight
        let bottom = ReviewMetrics.pictureInfoHeight
        let inset = DesignTokens.Space.s8
        let width = max(0, bounds.width - inset * 2)
        let captionHeight = ceil(DesignTokens.Text.caption.lineHeight)
        caption.frame = NSRect(x: inset, y: ((top - captionHeight) / 2).rounded(), width: width, height: captionHeight)
        let area = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top - bottom))
        viewer.frame = area
        let messageHeight = ceil(DesignTokens.Text.body.lineHeight)
        message.frame = NSRect(
            x: inset,
            y: (area.midY - messageHeight / 2).rounded(),
            width: width,
            height: messageHeight
        )
        let infoHeight = ceil(DesignTokens.Text.monoSmall.lineHeight)
        info.frame = NSRect(
            x: inset,
            y: area.maxY + ((bottom - infoHeight) / 2).rounded(),
            width: width,
            height: infoHeight
        )
    }
}
