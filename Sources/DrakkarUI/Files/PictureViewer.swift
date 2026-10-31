import AppKit
import DrakkarCore
import DrakkarState
import PDFKit

/// The picture viewer of Files: an image or an SVG in the middle on a checkerboard, or a PDF's pages
/// one under another, with the zoom group at the top right; or words in the middle when there is
/// nothing to show.
///
/// The zoom is the tab's: it lives with the view, through tab switches and rewrites of the file.
/// ⌘+, ⌘− and ⌘0 act while the viewer has the keyboard; pinch and ⌘ with the wheel zoom from the
/// point under the pointer.
final class PictureViewer: FlippedView {
    /// What the viewer shows a picture as: an image, an SVG or a PDF's pages.
    let kind: PictureKind
    /// Runs when what the status bar shows of the picture changes: its size or the page.
    var onFacts: ((ViewerFacts?) -> Void)?
    /// The user's keymap, for the zoom keys and the tooltips.
    var keymap: () -> [String: String] = { [:] }
    /// Space right of the zoom group: an SVG's Editor | Split | Preview stands there.
    var controlTrailing = FilesMetrics.markdownSwitchRight {
        didSet { if controlTrailing != oldValue { needsLayout = true } }
    }
    /// True while a picture or pages are shown, not words.
    private(set) var showsPicture = false
    /// The zoom; `nil` until the first picture is laid out.
    private(set) var zoom: PictureZoom?

    private let scroll = ChromeScrollView()
    private let canvas = PictureCanvas()
    private var pdfView: PDFView?
    private let zoomControl = ZoomControl()
    private let message = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textMuted)
    private let detail = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private var picture: DecodedPicture?
    /// The read of the file shown, so a render without a new read decodes nothing.
    private var shownVersion: Int?
    private var wheelMonitor: Any?
    /// True while the viewer sets the PDF's scale itself, so the change is not taken as a pinch.
    private var settingPDFScale = false
    /// The page a PDF just shown scrolls to once the view has a size and the scale that fits it.
    private var pendingPage: Int?
    /// Makes a PDF's pages paper of the design system; a document keeps its delegate weakly.
    private let paperPages = PaperPages()

    init(kind: PictureKind) {
        self.kind = kind
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.Color.surfaceTerminal.nsColor.cgColor
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .noBorder
        scroll.documentView = canvas
        canvas.onFocus = { [weak self] in self?.takeKeyboard() }
        message.alignment = .center
        detail.alignment = .center
        zoomControl.onPress = { [weak self] action in self?.pressed(action) }
        zoomControl.keymap = { [weak self] in self?.keymap() ?? [:] }
        [scroll, message, detail, zoomControl].forEach(addSubview)
        scroll.isHidden = true
        zoomControl.isHidden = true
        message.isHidden = true
        detail.isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
        NotificationCenter.default.removeObserver(self)
    }

    /// The view that takes the keyboard when the tab is shown.
    var keyView: NSView {
        pdfView?.documentView ?? canvas
    }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let wheelMonitor {
            NSEvent.removeMonitor(wheelMonitor)
            self.wheelMonitor = nil
        }
        guard window != nil else { return }
        // A PDF's own scroll view takes the wheel before any view around it: only a monitor hears ⌘ with it.
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, self.zoomsWithWheel(event) else { return event }
            return nil
        }
    }

    // MARK: - Showing

    /// Shows the bytes of an image or a PDF; a new read of the file is decoded, the same one is not.
    ///
    /// - Parameters:
    ///   - bytes: The bytes and the number of their read.
    ///   - name: The file name, for the words when the bytes are no picture.
    func show(_ bytes: PictureBytes, name: String) {
        guard bytes.version != shownVersion else { return }
        shownVersion = bytes.version
        switch kind {
        case .pdf:
            showPDF(bytes.data, name: name)
        case .raster:
            if let decoded = DecodedPicture.raster(bytes.data) {
                show(decoded)
            } else {
                show(problem: .notImage, name: name)
            }
        case .svg:
            switch DecodedPicture.svg(bytes.data) {
            case .success(let decoded): show(decoded)
            case .failure(let problem): show(problem: problem, name: name)
            }
        }
    }

    /// Shows a decoded image or SVG; the zoom stays as it is.
    func show(_ decoded: DecodedPicture) {
        picture = decoded
        canvas.picture = decoded
        showsPicture = true
        scroll.isHidden = false
        hideMessage()
        report(.size(width: Int(decoded.size.width.rounded()), height: Int(decoded.size.height.rounded())))
        needsLayout = true
        layoutSubtreeIfNeeded()
        updateControl()
    }

    /// Shows why there is no picture, in the middle, the detail under it.
    func show(problem: UnviewablePicture, name: String) {
        picture = nil
        canvas.picture = nil
        removePDF()
        showsPicture = false
        scroll.isHidden = true
        zoomControl.isHidden = true
        message.stringValue = problem.sentence(name: name)
        detail.stringValue = problem.detail ?? ""
        message.isHidden = false
        detail.isHidden = problem.detail == nil
        report(nil)
        needsLayout = true
    }

    private func hideMessage() {
        message.isHidden = true
        detail.isHidden = true
    }

    private func report(_ facts: ViewerFacts?) {
        onFacts?(facts)
    }

    // MARK: - PDF

    private func showPDF(_ data: Data, name: String) {
        guard let document = PDFDocument(data: data), document.pageCount > 0 else {
            show(problem: .notPDF, name: name)
            return
        }
        guard !document.isLocked else {
            show(problem: .locked, name: name)
            return
        }
        document.delegate = paperPages
        let view = pdfView ?? makePDFView()
        // A rewrite of the file keeps the page in sight; a new view starts at the first page.
        let page = view.currentPage.flatMap { view.document?.index(for: $0) } ?? 0
        view.document = document
        showsPicture = true
        hideMessage()
        pendingPage = min(page, document.pageCount - 1)
        needsLayout = true
        layoutSubtreeIfNeeded()
        updateControl()
        reportPage()
        // A tab opened from Open file or a search took the keyboard before its pages came: the
        // pages take it now, so the arrows, Page Down, ⌘A and ⌘C work at once.
        if let window, let pages = view.documentView, window.firstResponder === canvas || window.firstResponder === self
        {
            window.makeFirstResponder(pages)
        }
    }

    /// Scrolls the PDF so that `page` starts at the top of the view, the viewer's margin above it.
    private func scrollPDF(toTopOf page: PDFPage) {
        // Workaround: PDFView.go(to:) right after a new scale in the same layout pass leaves the
        // pages where PDFKit centred them for the scale. Remove when go(to:) alone opens the
        // files-image-viewer scenario's PDF at the top of page 1.
        guard let pdfView, let document = pdfView.documentView, let scroll = document.enclosingScrollView else {
            return
        }
        let inView = pdfView.convert(page.bounds(for: pdfView.displayBox), from: page)
        let inDocument = document.convert(inView, from: pdfView)
        let clip = scroll.contentView
        let gap = FilesMetrics.viewerMargin / max(pdfView.scaleFactor, PictureZoom.smallest)
        let top = document.isFlipped ? inDocument.minY - gap : inDocument.maxY + gap - clip.bounds.height
        let target = NSPoint(x: clip.bounds.minX, y: top)
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: target, size: clip.bounds.size)).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func makePDFView() -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.pageShadowsEnabled = false
        view.backgroundColor = Theme.Color.surfaceTerminal.nsColor
        view.autoScales = false
        view.minScaleFactor = PictureZoom.smallest
        view.maxScaleFactor = PictureZoom.largest
        addSubview(view, positioned: .below, relativeTo: zoomControl)
        pdfView = view
        if let inner = view.documentView?.enclosingScrollView {
            inner.verticalScroller = ChromeScroller()
            inner.horizontalScroller = ChromeScroller()
            inner.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(pdfScrolled),
                name: NSView.boundsDidChangeNotification,
                object: inner.contentView
            )
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(pdfScaled),
            name: .PDFViewScaleChanged,
            object: view
        )
        return view
    }

    private func removePDF() {
        guard let pdfView else { return }
        NotificationCenter.default.removeObserver(self, name: nil, object: pdfView)
        if let clip = pdfView.documentView?.enclosingScrollView?.contentView {
            NotificationCenter.default.removeObserver(self, name: nil, object: clip)
        }
        pdfView.removeFromSuperview()
        self.pdfView = nil
    }

    @objc private func pdfScrolled() {
        reportPage()
    }

    /// A pinch changed the PDF's scale: the zoom is the user's from now on.
    @objc private func pdfScaled() {
        guard !settingPDFScale, let pdfView else { return }
        zoom = .scale(pdfView.scaleFactor)
        fitPDFMargins(to: pdfView.scaleFactor)
        updateControl()
        reportPage()
    }

    /// Says the page at the middle of the view's height and how many there are.
    private func reportPage() {
        guard let pdfView, let document = pdfView.document else { return }
        let middle = NSPoint(x: pdfView.bounds.midX, y: pdfView.bounds.midY)
        let page = pdfView.page(for: middle, nearest: true).map { document.index(for: $0) + 1 } ?? 1
        report(.page(page, of: document.pageCount))
    }

    /// The widest page and the first page's height, at 100%.
    private var pdfPageSize: CGSize {
        guard let document = pdfView?.document else { return .zero }
        var size = CGSize.zero
        for index in 0..<document.pageCount {
            guard let bounds = document.page(at: index)?.bounds(for: .cropBox) else { continue }
            size.width = max(size.width, bounds.width)
            if index == 0 { size.height = bounds.height }
        }
        return size
    }

    // MARK: - Zoom

    /// The picture's size at 100%.
    private var contentSize: CGSize {
        kind == .pdf ? pdfPageSize : picture?.size ?? .zero
    }

    /// The scale that fits the picture into the view now.
    ///
    /// An SVG fits up to 400%. A PDF fits its width beside the vertical scroller, which its pages taller
    /// than the view always show.
    private var fitScale: CGFloat {
        guard kind == .pdf else {
            return PictureZoom.fitScale(
                of: contentSize,
                in: bounds.size,
                margin: FilesMetrics.viewerMargin,
                upTo: kind == .svg ? PictureZoom.largestSVGFit : PictureZoom.largest
            )
        }
        let scroller = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        return PictureZoom.fitWidthScale(
            of: contentSize.width,
            in: bounds.width - scroller,
            margin: FilesMetrics.viewerMargin
        )
    }

    /// The scale shown now.
    private var scale: CGFloat {
        (zoom ?? .fit).scale(fitting: fitScale)
    }

    private func pressed(_ action: ZoomControl.Action) {
        switch action {
        case .zoomOut: step(in: false)
        case .zoomIn: step(in: true)
        case .fit: zoom(to: .fit, at: nil)
        case .actualSize: zoom(to: .scale(1), at: nil)
        }
    }

    private func step(in zoomsIn: Bool) {
        let current = zoom ?? .fit
        let next = zoomsIn ? current.stepIn(fitting: fitScale) : current.stepOut(fitting: fitScale)
        if let next { zoom(to: next, at: nil) }
    }

    /// Zooms keeping the point under `anchor` in place: the pointer for pinch and the wheel, the
    /// middle of the view for the buttons and keys.
    private func zoom(to next: PictureZoom, at anchor: NSPoint?) {
        guard showsPicture, let clip = activeScroll?.contentView, let document = activeScroll?.documentView,
            document.frame.width > 0, document.frame.height > 0
        else { return }
        let point = anchor ?? NSPoint(x: bounds.midX, y: bounds.midY)
        // The clip's bounds are in the document's coordinates: the point keeps its share of the
        // document and its distance from the clip's corner.
        let inDocument = clip.convert(point, from: self)
        let offset = NSPoint(x: inDocument.x - clip.bounds.minX, y: inDocument.y - clip.bounds.minY)
        let share = NSPoint(x: inDocument.x / document.frame.width, y: inDocument.y / document.frame.height)
        zoom = next
        applyZoom()
        document.layoutSubtreeIfNeeded()
        let size = document.frame.size
        let target = NSPoint(x: share.x * size.width - offset.x, y: share.y * size.height - offset.y)
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: target, size: clip.bounds.size)).origin)
        activeScroll?.reflectScrolledClipView(clip)
        updateControl()
        if kind == .pdf { reportPage() }
    }

    /// The scroll view the picture moves in: the viewer's own, or the PDF view's.
    private var activeScroll: NSScrollView? {
        if let pdfView { return pdfView.documentView?.enclosingScrollView }
        return scroll
    }

    /// Sizes the picture or the pages for the zoom and shows it in the group.
    private func applyZoom() {
        guard showsPicture, bounds.width > 0, bounds.height > 0 else { return }
        let fit = fitScale
        if zoom == nil {
            zoom = .initial(fitScale: fit, alwaysFits: kind != .raster)
            updateControl()
        }
        let scale = self.scale
        if let pdfView {
            fitPDFMargins(to: scale)
            if abs(pdfView.scaleFactor - scale) > 0.0001 {
                settingPDFScale = true
                pdfView.scaleFactor = scale
                settingPDFScale = false
            }
        } else if let picture {
            let size = CGSize(
                width: max(1, (picture.size.width * scale).rounded()),
                height: max(1, (picture.size.height * scale).rounded())
            )
            let margin = FilesMetrics.viewerMargin
            let area = scroll.contentSize
            let documentSize = NSSize(
                width: max(area.width, size.width + margin * 2),
                height: max(area.height, size.height + margin * 2)
            )
            if canvas.frame.size != documentSize { canvas.setFrameSize(documentSize) }
            let origin = NSPoint(
                x: ((documentSize.width - size.width) / 2).rounded(),
                y: ((documentSize.height - size.height) / 2).rounded()
            )
            canvas.place(NSRect(origin: origin, size: size), sharp: scale >= PictureZoom.sharpPixels)
        }
        // A fitted scale follows the view: its percent too.
        if zoom?.fits == true { updateControl() }
    }

    /// Shows the scale in the group, which lights Fit or 1:1 when the zoom equals them.
    private func updateControl() {
        let zoom = zoom ?? .fit
        zoomControl.show(scale: scale, fits: zoom.fits, fitsWidth: kind == .pdf)
        zoomControl.isHidden = !showsPicture
    }

    /// Keeps the space around the pages at the viewer's margins on screen at any scale: PDFKit scales
    /// the margins of its pages with them, and the space above the first page and below the last is
    /// the scroll view's inset.
    private func fitPDFMargins(to scale: CGFloat) {
        guard let pdfView, scale > 0 else { return }
        let gap = FilesMetrics.pdfPageGap / 2
        let side = FilesMetrics.viewerMargin
        let margins = NSEdgeInsets(top: gap / scale, left: side / scale, bottom: gap / scale, right: side / scale)
        let old = pdfView.pageBreakMargins
        if abs(old.top - margins.top) > 0.0001 || abs(old.left - margins.left) > 0.0001 {
            pdfView.pageBreakMargins = margins
        }
        guard let scroll = pdfView.documentView?.enclosingScrollView else { return }
        let ends = side - gap
        if scroll.contentInsets.top != ends || scroll.contentInsets.bottom != ends {
            scroll.automaticallyAdjustsContentInsets = false
            scroll.contentInsets = NSEdgeInsets(top: ends, left: 0, bottom: ends, right: 0)
        }
    }

    /// Zooms on ⌘ with the wheel over the picture; other wheel events scroll as usual.
    private func zoomsWithWheel(_ event: NSEvent) -> Bool {
        guard event.window === window, showsPicture, !isHiddenOrHasHiddenAncestor,
            event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command)
        else { return false }
        let point = convert(event.locationInWindow, from: nil)
        // Only the picture under the pointer zooms: not a dialog or menu over it, not the zoom group.
        guard let content = window?.contentView,
            let hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? point),
            hit.isDescendant(of: self), !hit.isDescendant(of: zoomControl)
        else { return false }
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)
        guard delta != 0 else { return true }
        zoom(to: .scale(scale * exp(delta)), at: point)
        return true
    }

    override func magnify(with event: NSEvent) {
        guard showsPicture, pdfView == nil else {
            super.magnify(with: event)
            return
        }
        zoom(to: .scale(scale * (1 + event.magnification)), at: convert(event.locationInWindow, from: nil))
    }

    // MARK: - Keys

    /// True while the keyboard is in the viewer.
    private var hasKeyboard: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder === self || responder.isDescendant(of: self)
    }

    private func takeKeyboard() {
        window?.makeFirstResponder(keyView)
    }

    // ⌘-shortcuts come here before the app menu; only while the viewer has the keyboard.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard showsPicture, hasKeyboard, !isHiddenOrHasHiddenAncestor,
            let command = Keymap.zoomCommand(pressedBy: event, in: keymap())
        else { return super.performKeyEquivalent(with: event) }
        switch command {
        case .zoomIn: step(in: true)
        case .zoomOut: step(in: false)
        case .fit: zoom(to: .fit, at: nil)
        }
        return true
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        scroll.frame = bounds
        pdfView?.frame = bounds
        applyZoom()
        // The page to show is known only once the pages have the view's size and scale; scrolling
        // to it tells the page through `pdfScrolled`.
        if let page = pendingPage, bounds.width > 0, let shown = pdfView?.document?.page(at: page) {
            pendingPage = nil
            pdfView?.layoutDocumentView()
            scrollPDF(toTopOf: shown)
        }
        let size = zoomControl.fittingSize
        zoomControl.frame = NSRect(
            x: bounds.width - controlTrailing - size.width,
            y: Dims.markdownSwitchTop,
            width: size.width,
            height: size.height
        )
        let title = Dims.emptyTitleHeight
        let total = title + (detail.isHidden ? 0 : Dims.viewerDetailGap + Dims.viewerDetailHeight)
        let top = ((bounds.height - total) / 2).rounded()
        let inset = Dims.viewerMargin
        let width = max(0, bounds.width - inset * 2)
        message.frame = NSRect(x: inset, y: top, width: width, height: title)
        detail.frame = NSRect(
            x: inset,
            y: top + title + Dims.viewerDetailGap,
            width: width,
            height: Dims.viewerDetailHeight
        )
    }
}

/// The document of the viewer's scroll view: the checkerboard under the picture, then the picture.
///
/// Cells keep their size at any zoom, so where the picture is transparent stays plain to see.
private final class PictureCanvas: FlippedView {
    var picture: DecodedPicture? {
        didSet { pictureChanged() }
    }
    /// Takes the keyboard for the viewer on a click.
    var onFocus: (() -> Void)?
    private var pictureRect = NSRect.zero
    private var sharp = false
    /// Plays an animated GIF; a still picture is drawn by the canvas itself.
    private var player: NSImageView?

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        onFocus?()
    }

    /// Puts the picture at `rect`; a bitmap shows its pixels sharp when `sharp`.
    func place(_ rect: NSRect, sharp: Bool) {
        let sharp = sharp && picture?.isBitmap == true
        guard rect != pictureRect || sharp != self.sharp else { return }
        pictureRect = rect
        self.sharp = sharp
        player?.frame = rect
        needsDisplay = true
    }

    private func pictureChanged() {
        if let picture, picture.animates {
            let view = player ?? NSImageView()
            view.imageScaling = .scaleAxesIndependently
            view.animates = true
            view.image = picture.image
            view.frame = pictureRect
            if view.superview == nil { addSubview(view) }
            player = view
        } else {
            player?.removeFromSuperview()
            player = nil
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let area = pictureRect.intersection(dirtyRect)
        guard picture != nil, !area.isEmpty else { return }
        Theme.Color.surfaceChrome.nsColor.setFill()
        area.fill()
        let cell = FilesMetrics.checkerCell
        let cells = NSBezierPath()
        let firstColumn = Int(((area.minX - pictureRect.minX) / cell).rounded(.down))
        let firstRow = Int(((area.minY - pictureRect.minY) / cell).rounded(.down))
        let lastColumn = Int(((area.maxX - pictureRect.minX) / cell).rounded(.up))
        let lastRow = Int(((area.maxY - pictureRect.minY) / cell).rounded(.up))
        for row in firstRow..<max(firstRow, lastRow) {
            for column in firstColumn..<max(firstColumn, lastColumn) where (row + column) % 2 == 1 {
                cells.appendRect(
                    NSRect(
                        x: pictureRect.minX + CGFloat(column) * cell,
                        y: pictureRect.minY + CGFloat(row) * cell,
                        width: cell,
                        height: cell
                    )
                )
            }
        }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: pictureRect).addClip()
        Theme.Color.surfaceSelected.nsColor.setFill()
        cells.fill()
        NSGraphicsContext.restoreGraphicsState()
        guard let picture, player == nil else { return }
        NSGraphicsContext.current?.imageInterpolation = sharp ? .none : .high
        picture.image.draw(
            in: pictureRect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: nil
        )
    }
}

/// The page class of the viewer's PDFs: a page under its content is ``DesignTokens/Color/pdfPage``.
///
/// PDFKit draws pages on its own threads, so the page knows no actor.
private nonisolated final class PaperPage: PDFPage {
    override func draw(with box: PDFDisplayBox, to context: CGContext) {
        let paper = DesignTokens.Color.pdfPage
        context.setFillColor(CGColor(srgbRed: paper.red, green: paper.green, blue: paper.blue, alpha: paper.alpha))
        context.fill(bounds(for: box))
        super.draw(with: box, to: context)
    }
}

/// Gives a PDF document ``PaperPage`` pages.
private nonisolated final class PaperPages: NSObject, PDFDocumentDelegate {
    func classForPage() -> AnyClass {
        PaperPage.self
    }
}
