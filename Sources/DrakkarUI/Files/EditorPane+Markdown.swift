import AppKit
import DrakkarCore
import DrakkarState

/// The menu command of the Markdown and SVG preview, for the app menu's View › Markdown / SVG Preview item.
@MainActor
@objc package protocol MarkdownMenuCommands {
    /// View › Markdown / SVG Preview (⌥⌘P): Editor → Split → Preview.
    func cycleMarkdownView(_ sender: Any?)
}

// MARK: - Modes

extension EditorPane {
    /// True when ⌘F searches the rendered text: in Preview, and in Split after ⌘F in the preview.
    ///
    /// An SVG's picture has no text, and a table has its own filter: ⌘F searches their code.
    var searchesPreview: Bool {
        guard !document.isSVG, !document.isTable else { return false }
        return markdownMode == .preview || (markdownMode == .split && findsInPreview)
    }

    /// The view that takes the keyboard when the tab is shown.
    var keyView: NSView {
        guard markdownMode == .preview else { return codeView }
        return preview?.focusView ?? svgViewer?.keyView ?? tableView?.keyView ?? codeView
    }

    /// The preview beside or over the code: Markdown's rendered page, an SVG's picture or a CSV file's table.
    private var previewView: NSView? {
        preview ?? svgViewer ?? tableView
    }

    /// Shows the code beside an SVG's picture for ⌘F in Preview, and beside a table for ⌘R: neither has text to
    /// find or replace.
    func revealCodeForFind() {
        guard document.isSVG || document.isTable, markdownMode == .preview else { return }
        store.setMarkdownMode(.split, for: document)
        updateMarkdown()
        layoutSubtreeIfNeeded()
    }

    /// Follows the file's mode in the store: the switch, then the preview beside or over the code.
    func updateMarkdown() {
        // A file renamed to another kind with a preview gets the other preview.
        let isOtherKind =
            preview != nil && !document.isMarkdown || svgViewer != nil && !document.isSVG
            || tableView != nil && !document.isTable
        if isOtherKind { removeMarkdown() }
        guard document.hasPreview else {
            if modeSwitch != nil { removeMarkdown() }
            return
        }
        let mode = store.markdownMode(of: document)
        if modeSwitch == nil {
            let control = MarkdownModeSwitch()
            control.onPick = { [weak self] mode in
                guard let self else { return }
                self.store.setMarkdownMode(mode, for: self.document)
            }
            addSubview(control)
            modeSwitch = control
            codeView.controlsOnTop = [changeMap, control]
            needsLayout = true
        }
        modeSwitch?.mode = mode
        modeSwitch?.previewName = document.isTable ? "table" : "preview"
        let keymap = store.project?.app?.settings.keymap ?? [:]
        modeSwitch?.cycleKeys = Keymap.keys(ofCommand: "markdownPreview", in: keymap)
        if mode != markdownMode { switchMode(to: mode) }
        if document.isTable { followDelimiter() }
    }

    /// A file renamed away from Markdown, SVG, CSV or TSV loses the switch and the preview.
    private func removeMarkdown() {
        modeSwitch?.removeFromSuperview()
        modeSwitch = nil
        codeView.controlsOnTop = [changeMap]
        previewRender?.cancel()
        preview?.removeFromSuperview()
        preview = nil
        svgViewer?.removeFromSuperview()
        svgViewer = nil
        if tableView != nil { store.tableShowed(nil, in: document) }
        tableView?.removeFromSuperview()
        tableView = nil
        markdownMode = .editor
        scroll.isHidden = false
        changeMap.isHidden = false
        needsLayout = true
    }

    private func switchMode(to mode: MarkdownViewMode) {
        let old = markdownMode
        let hadFocus = (window?.firstResponder as? NSView)?.isDescendant(of: self) == true
        let line = codeTopLine
        markdownMode = mode
        findsInPreview = mode == .preview
        if mode != .editor { makePreview() }
        needsLayout = true
        switch mode {
        case .editor:
            previewRender?.cancel()
            if old == .preview { followPreviewTop() }
        case .split:
            renderPreview(after: nil)
            if old == .preview { followPreviewTop() }
        case .preview:
            renderPreview(after: nil, line: old == .editor ? line : nil)
        }
        if old == .preview, !codeLaidOut { showCodeStart() }
        if hadFocus { window?.makeFirstResponder(keyView) }
        // The find bar searches the other side now.
        owner?.paneTextChanged()
    }

    /// Brings the code's start into view when it is shown for the first time after Preview.
    private func showCodeStart() {
        // Workaround: a clip view first laid out hidden at no width keeps its origin at zero instead of
        // left of it under the gutter's inset, so the first columns hide under the gutter. Remove when
        // SVGPreviewTests.findShowsCode passes without it.
        layoutSubtreeIfNeeded()
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: -clip.contentInsets.left, y: clip.bounds.minY))
        scroll.reflectScrolledClipView(clip)
    }

    private func makePreview() {
        guard previewView == nil else { return }
        if document.isSVG {
            makeSVGViewer()
            return
        }
        if document.isTable {
            makeTable()
            return
        }
        let copy = document.copy
        let read: @MainActor (String) async -> Data? = { [weak store] path in
            await store?.previewResource(path, in: copy)
        }
        let view = MarkdownPreviewView(directory: MarkdownLocation(path: document.path).directory, read: read)
        view.owner = self
        view.controlsOnTop = modeSwitch.map { [$0] } ?? []
        addSubview(view, positioned: .below, relativeTo: modeSwitch)
        preview = view
        addDivider()
    }

    private func makeSVGViewer() {
        let viewer = PictureViewer(kind: .svg)
        viewer.keymap = { [weak store] in store?.project?.app?.settings.keymap ?? [:] }
        viewer.onFacts = { [weak self] facts in
            guard let self else { return }
            self.store.viewerShowed(facts, in: self.document)
        }
        addSubview(viewer, positioned: .below, relativeTo: modeSwitch)
        svgViewer = viewer
        addDivider()
    }

    /// The divider of Split and its handle, which drags it.
    func addDivider() {
        addSubview(previewDivider, positioned: .below, relativeTo: modeSwitch)
        addSubview(previewHandle, positioned: .below, relativeTo: modeSwitch)
        previewHandle.onBegin = { [weak self] in
            guard let self else { return }
            self.splitDragStart = self.splitFraction * self.bounds.width
        }
        previewHandle.onDrag = { [weak self] distance in
            guard let self, self.bounds.width > 0 else { return }
            self.splitFraction = (self.splitDragStart + distance) / self.bounds.width
            self.needsLayout = true
        }
        previewHandle.onReset = { [weak self] in
            self?.splitFraction = 0.5
            self?.needsLayout = true
        }
    }

    /// Scrolls the code to the preview's top line once the preview tells it.
    private func followPreviewTop() {
        guard let preview else { return }
        Task { [weak self, weak preview] in
            guard let line = await preview?.topLine() else { return }
            // Re-check after await: the mode may have changed again.
            guard let self, self.markdownMode != .preview else { return }
            self.scrollCode(toLine: line)
        }
    }

    /// Renders the text into the preview, now or after a pause in typing.
    ///
    /// - Parameters:
    ///   - delay: The pause; `nil` renders at once.
    ///   - line: Where the preview scrolls in Preview; Split follows the code anyway.
    func renderPreview(after delay: Duration?, line: Double? = nil) {
        if document.isSVG {
            renderSVG(after: delay)
            return
        }
        if document.isTable {
            renderTable(after: delay)
            return
        }
        guard markdownMode != .editor, let preview, loaded else { return }
        previewRender?.cancel()
        let text = codeView.string
        let location = MarkdownLocation(path: document.path, files: store.listings[document.copy]?.files)
        previewRender = Task { [weak self, weak preview] in
            if let delay {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            let page = await Self.render(text, at: location)
            // Re-check after await: the mode, the text or the pane may have changed meanwhile.
            guard !Task.isCancelled, let self, let preview, self.preview === preview, self.markdownMode != .editor
            else { return }
            let split = self.markdownMode == .split
            preview.show(page, split: split, line: split ? self.codeTopLine : line)
            if self.searchesPreview { self.owner?.paneTextChanged() }
        }
    }

    /// Draws the SVG's text, now or after a pause in typing, saved or not.
    ///
    /// While typing breaks the XML, the last picture stays and the words come only after a further
    /// pause: a tag half typed would make the picture blink on every key.
    private func renderSVG(after delay: Duration?) {
        guard markdownMode != .editor, let viewer = svgViewer, loaded else { return }
        previewRender?.cancel()
        let text = codeView.string
        let name = document.name
        previewRender = Task { [weak self, weak viewer] in
            if let delay {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            guard let viewer else { return }
            let decoded = DecodedPicture.svg(Data(text.utf8))
            self?.svgProblemWaits = false
            switch decoded {
            case .success(let picture):
                viewer.show(picture)
            case .failure(let problem):
                if delay != nil, viewer.showsPicture {
                    self?.svgProblemWaits = true
                    try? await Task.sleep(for: FilesMetrics.svgErrorDelay)
                    // Re-check after await: typing goes on, or the mode or the pane changed.
                    guard !Task.isCancelled, let self, self.svgViewer === viewer, self.markdownMode != .editor
                    else { return }
                    self.svgProblemWaits = false
                }
                viewer.show(problem: problem, name: name)
            }
        }
    }

    @concurrent
    nonisolated private static func render(_ text: String, at location: MarkdownLocation) async -> MarkdownPage {
        MarkdownHTML.render(text, at: location)
    }

    // MARK: - Layout and scrolling

    /// Places the switch, the divider and the preview for the mode.
    ///
    /// - Returns: The width left for the source and its change map.
    func layoutMarkdown() -> CGFloat {
        typealias Dims = FilesMetrics
        let width = bounds.width
        var source = width
        let split = markdownMode == .split
        scroll.isHidden = markdownMode == .preview
        changeMap.isHidden = markdownMode == .preview
        previewDivider.isHidden = !split
        previewHandle.isHidden = !split
        previewView?.isHidden = markdownMode == .editor
        switch markdownMode {
        case .editor:
            break
        case .split:
            let least = min(Dims.markdownMinimumSide, width / 2)
            source = min(max(least, (width * splitFraction).rounded()), width - least)
            previewDivider.frame = NSRect(x: source, y: 0, width: 1, height: bounds.height)
            let thickness = Metrics.resizeHandleThickness
            previewHandle.frame = NSRect(
                x: source + 0.5 - thickness / 2,
                y: 0,
                width: thickness,
                height: bounds.height
            )
            previewView?.frame = NSRect(x: source + 1, y: 0, width: max(0, width - source - 1), height: bounds.height)
        case .preview:
            source = 0
            previewView?.frame = bounds
        }
        if let modeSwitch {
            let size = modeSwitch.fittingSize
            // Over the code the switch keeps clear of the scroller: off it straight onto the switch, the
            // cursor stayed the scroller's or the text's.
            let right =
                markdownMode == .editor
                ? Dims.changeMapWidth + ScrollerMetrics.strip + Dims.markdownSwitchScrollerGap
                : Dims.markdownSwitchRight
            let frame = NSRect(
                x: width - right - size.width,
                y: Dims.markdownSwitchTop,
                width: size.width,
                height: size.height
            )
            if modeSwitch.frame != frame {
                modeSwitch.frame = frame
                window?.invalidateCursorRects(for: codeView)
            }
            preview?.controlsMoved()
            // An SVG's zoom group stands left of the switch.
            svgViewer?.controlTrailing = right + size.width + Dims.zoomSwitchGap
        }
        return source
    }

    /// The source line at the top of the code, one-based and fractional: lines never wrap, so
    /// each is one code line tall.
    var codeTopLine: Double {
        let top = scroll.contentView.bounds.minY - codeView.textContainerOrigin.y
        return max(1, top / FilesMetrics.codeLineHeight + 1)
    }

    /// Scrolls the code so that the source line `line`, fractional, is at the top.
    func scrollCode(toLine line: Double) {
        let visible = scroll.contentView.bounds
        let limit = max(0, codeView.frame.height - visible.height)
        let y = codeView.textContainerOrigin.y + (line - 1) * FilesMetrics.codeLineHeight
        followingPreview = true
        defer { followingPreview = false }
        scroll.contentView.scroll(to: NSPoint(x: visible.minX, y: min(max(0, y), limit)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// The code scrolled: in Split the preview or the table follows, unless the code is following it.
    func codeScrolled() {
        guard markdownMode == .split, !followingPreview else { return }
        preview?.scroll(toLine: codeTopLine)
        tableView?.follow(line: codeTopLine)
    }
}

// MARK: - Menu

extension EditorPane: MarkdownMenuCommands, NSMenuItemValidation {
    func cycleMarkdownView(_ sender: Any?) {
        store.cycleMarkdownMode(of: document)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action == #selector(cycleMarkdownView(_:)) ? document.hasPreview : true
    }
}

// MARK: - Preview's requests

extension EditorPane: MarkdownPreviewOwner {
    func previewScrolled(toLine line: Double) {
        guard markdownMode == .split else { return }
        scrollCode(toLine: line)
    }

    func previewOpens(_ target: MarkdownLinkTarget) {
        switch target {
        case .external(let url):
            NSWorkspace.shared.open(url)
        case .file(let path, let anchor) where path == document.path:
            if let anchor { preview?.scroll(toAnchor: anchor) }
        case .file(let path, _):
            store.openMarkdownLink(to: path, from: document)
        case .anchor(let anchor):
            preview?.scroll(toAnchor: anchor)
        case .fileLine, .blocked:
            // Files renders without file-line links: a path with a line is plain code here.
            break
        }
    }

    func previewWantsFind() {
        findsInPreview = true
        owner?.paneWantsFind(replace: false)
    }

    func previewWantsFindNext(backwards: Bool) {
        owner?.paneWantsFindNext(backwards: backwards)
    }

    func previewCancelled() {
        _ = owner?.paneCancelled()
    }

    func previewWantsSave() {
        Task { await store.save(document) }
    }
}
