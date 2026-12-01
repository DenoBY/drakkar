import AppKit
import DrakkarCore
import DrakkarState
import SwiftUI

/// The editor of Settings › Flows: a file of a line or skill with line numbers and syntax colours,
/// long lines wrapped, greyed `placeholder` while empty; with a `preview`, the switch between the code and its
/// rendered Markdown.
///
/// It saves its text through `save` on ⌘S, as it loses focus and as it goes (another selection, the
/// page closing), never while typing; the caller gives it an `.id` per file, so a save always
/// reaches the file it was opened for. With `disk`, it saves through that instead. It takes the height it is
/// given, or with `fit` grows with its text.
struct FlowCodeEditor: View {
    var text: String
    var language: SyntaxLanguage?
    var isEditable: Bool
    var placeholder: String
    var preview: FlowCodePreview?
    var save: (String) -> Void = { _ in }
    /// Esc gives up what was typed and shows the text this returns; `nil` leaves Esc alone.
    var revert: (() -> String)?
    /// A file that may change on disk while it is edited, `nil` for text only the page writes.
    var disk: FlowCodeDisk?
    var fit: FlowCodeFit?
    @State private var isEmpty = false
    /// The height of the text as last laid out at the editor's width, wrapped rows included.
    @State private var textHeight: CGFloat?
    @State private var isPreviewOnly = false
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        FlowCodeArea(
            text: text,
            language: language,
            isEditable: isEditable,
            preview: preview,
            save: save,
            revert: revert,
            disk: disk,
            emptied: { isEmpty = $0 },
            previewOnly: { isPreviewOnly = $0 },
            textHeight: fit == nil ? nil : { textHeight = $0 }
        )
        .frame(height: fit?.height(ofText: text, laidOut: textHeight))
        .overlay(alignment: .topLeading) {
            if isEmpty, !isPreviewOnly, !placeholder.isEmpty {
                Text(placeholder)
                    .font(fonts.field)
                    .foregroundStyle(Theme.Color.textFaint.color)
                    .lineLimit(1)
                    .frame(height: FilesMetrics.codeLineHeight)
                    .padding(.leading, FilesMetrics.codeOrigin)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// How tall an editor that grows with its text is: as its rows at its width, at least `minLines` of them, at most
/// `maxHeight`, past which it scrolls.
struct FlowCodeFit {
    var minLines: Int
    var maxHeight: CGFloat

    /// The height for `text` laid out `laidOut` tall; before its first layout, one row per line.
    func height(ofText text: String, laidOut: CGFloat?) -> CGFloat {
        let lines = CGFloat(text.count { $0 == "\n" } + 1)
        let least = CGFloat(minLines) * FilesMetrics.codeLineHeight
        return min(max(laidOut ?? lines * FilesMetrics.codeLineHeight, least), maxHeight)
    }
}

/// The AppKit side of ``FlowCodeEditor``.
private struct FlowCodeArea: NSViewRepresentable {
    var text: String
    var language: SyntaxLanguage?
    var isEditable: Bool
    var preview: FlowCodePreview?
    var save: (String) -> Void
    var revert: (() -> String)?
    var disk: FlowCodeDisk?
    var emptied: (Bool) -> Void
    var previewOnly: (Bool) -> Void
    var textHeight: ((CGFloat) -> Void)?

    func makeNSView(context: Context) -> FlowCodeView {
        let view = FlowCodeView()
        view.language = language
        update(view)
        view.load(text)
        return view
    }

    func updateNSView(_ view: FlowCodeView, context: Context) {
        update(view)
        view.follow(text)
    }

    private func update(_ view: FlowCodeView) {
        view.save = save
        view.revert = revert
        view.setDisk(disk)
        view.emptied = emptied
        view.previewOnly = previewOnly
        view.textHeightChanged = textHeight
        view.textView.isEditable = isEditable
        if view.language != language {
            view.language = language
            view.recolor()
        }
        view.setPreview(preview)
    }

    static func dismantleNSView(_ view: FlowCodeView, coordinator: ()) {
        view.saveIfChanged()
    }
}

/// What an editor of a file the disk may change under needs: its saves name the text they grew from, and the yellow
/// bar of Files shows over it when a save found another version on disk.
struct FlowCodeDisk {
    /// What a save found on disk, `nil` while nothing waits for an answer.
    var conflict: ExternalChange?
    /// Saves the text typed over `base`, the text the editor last loaded or saved.
    var save: (_ text: String, _ base: String) -> Void
    /// Tells whether the editor holds text typed since its last save.
    var edited: (Bool) -> Void
    /// Take the disk version: the editor shows the text of ``conflict`` already.
    var takeDisk: () -> Void
    /// Keep mine, with the editor's text.
    var keepMine: (String) -> Void
    /// Close, of a file gone or no longer text: the editor lets go of its text.
    var close: () -> Void
}

/// A code view in a scroll view with the gutter, as the Files editor lays them out.
final class FlowCodeView: NSView, NSTextViewDelegate, CodeTextViewSaving {
    let textView = CodeTextView.make()
    var language: SyntaxLanguage?
    var save: ((String) -> Void)?
    var revert: (() -> String)?
    private var disk: FlowCodeDisk?
    /// The bar over the code once a save found another version on disk.
    private var banner: ConflictBanner?
    /// The last ``FlowCodeDisk/edited`` told.
    private var wasEdited = false
    var emptied: ((Bool) -> Void)?
    /// Runs as the code goes out of sight behind the page or comes back.
    var previewOnly: ((Bool) -> Void)?
    /// Runs as the height of the laid-out text changes: with an edit, or as the lines wrap anew at another width.
    var textHeightChanged: ((CGFloat) -> Void)?
    private var toldTextHeight: CGFloat?
    private(set) var markdown: FlowCodeMarkdown?
    private let scroll = ChromeScrollView()
    private let gutter: CodeGutter
    private var coloring = SyntaxColoring()
    private var lines = LineIndex()
    private let undo = UndoManager()
    private var editedRange: NSRange?
    /// The text last loaded or saved: what the line or file holds as far as the editor knows.
    private var known = ""
    /// The text before the last save, which the page may still pass until the store reloads.
    private var replaced: String?
    private var wasEmpty: Bool?
    private var wasPreviewOnly = false
    /// What the top of the view showed when the width last changed, until the text scrolls or changes.
    private var wrapAnchor: WrapAnchor?

    /// A character on the top row in sight: it stays there as the lines wrap anew at another width.
    private struct WrapAnchor {
        let offset: Int
        /// How far the view's top is below the top of the character's row.
        let depth: CGFloat
        /// Where the view's top stood, to tell a scroll since: a row's first character changes with the width,
        /// and taking a new one on each step of a resize would creep up the text.
        let top: CGFloat
    }

    init() {
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.Color.surfaceTerminal.nsColor
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.documentView = textView
        gutter = CodeGutter(scrollView: scroll, codeView: textView)
        scroll.verticalRulerView = gutter
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        super.init(frame: .zero)
        addSubview(scroll)
        // Lines wrap at the editor's width: rules and instructions are prose. A wrapped line keeps one
        // number in the gutter, at its first row.
        textView.isHorizontallyResizable = false
        // The text stops short of the scroller, which lies over the view; the caret line's band goes on to the edge.
        textView.textContainer?.widthTracksTextView = false
        textView.delegate = self
        textView.commands = self
        for change in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(undoneOrRedone),
                name: change,
                object: undo
            )
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrolled),
            name: NSView.boundsDidChangeNotification,
            object: scroll.contentView
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        var area = bounds
        if let banner, !banner.isHidden {
            let height = banner.fittingHeight(width: bounds.width)
            banner.frame = NSRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
            area.size.height = max(0, bounds.height - height)
        }
        let width = markdown?.layout(in: area) ?? area.width
        scroll.isHidden = markdown?.mode == .preview
        scroll.frame = NSRect(x: 0, y: 0, width: width, height: area.height)
        fitCodeView()
    }

    /// Shows `text` as the file's own, with nothing to undo and the caret at its start.
    func load(_ text: String) {
        textView.string = text
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        known = text
        undo.removeAllActions()
        recolor()
        textChanged()
        markdown?.renderPreview(after: nil)
    }

    /// Takes the file's text as the page passes it: a change saved elsewhere or on disk replaces what
    /// is shown, unless the user typed since the last save — that stays until it is saved — or the bar waits for an
    /// answer.
    func follow(_ text: String) {
        guard text != known, disk?.conflict == nil else { return }
        if text == replaced { return }
        replaced = nil
        guard textView.string == known else { return }
        load(text)
    }

    func recolor() {
        guard let storage = textView.textStorage else { return }
        coloring.reset(storage, language: language, semantic: [])
    }

    /// Saves what the user typed since the last save, as leaving the editor or ⌘S does; while the bar waits for an
    /// answer, nothing.
    func saveIfChanged() {
        let text = textView.string
        guard textView.isEditable, text != known, disk?.conflict == nil else { return }
        let base = known
        replaced = known
        known = text
        if let disk {
            disk.save(text, base)
        } else {
            save?(text)
        }
        noteEdited()
    }

    func codeViewSave() {
        saveIfChanged()
    }

    // MARK: - Disk

    /// Takes what the page says of the file on disk: the bar comes and goes with its conflict.
    func setDisk(_ disk: FlowCodeDisk?) {
        self.disk = disk
        guard let conflict = disk?.conflict else {
            if let banner, !banner.isHidden {
                banner.isHidden = true
                needsLayout = true
            }
            return
        }
        let banner = banner ?? makeBanner()
        if banner.isHidden || banner.frame.isEmpty { needsLayout = true }
        banner.isHidden = false
        banner.show(conflict)
    }

    private func makeBanner() -> ConflictBanner {
        let banner = ConflictBanner()
        // Merge… opens on a file of a project only.
        banner.offersDifference = false
        banner.wrapsMessage = true
        banner.onTakeTheirs = { [weak self] in self?.takeDiskVersion() }
        banner.onKeepMine = { [weak self] in self?.keepMine() }
        banner.onClose = { [weak self] in self?.closeUnwritten() }
        addSubview(banner)
        self.banner = banner
        return banner
    }

    private func takeDiskVersion() {
        guard let disk, let text = disk.conflict?.text else { return }
        replaced = nil
        load(text)
        noteEdited()
        disk.takeDisk()
    }

    private func keepMine() {
        guard let disk else { return }
        let text = textView.string
        replaced = nil
        known = text
        noteEdited()
        disk.keepMine(text)
    }

    private func closeUnwritten() {
        guard let disk else { return }
        known = textView.string
        noteEdited()
        disk.close()
    }

    /// Tells the page whether the text differs from what was last loaded or saved.
    private func noteEdited() {
        guard let disk else { return }
        let edited = textView.string != known
        guard edited != wasEdited else { return }
        wasEdited = edited
        disk.edited(edited)
    }

    /// Sizes the text view to the visible area's width, its lines wrapping there, and to the height of all of them.
    private func fitCodeView() {
        scroll.tile()
        let content = scroll.contentSize
        let visible = NSSize(
            width: max(0, content.width - scroll.contentView.contentInsets.left),
            height: content.height
        )
        textView.minSize = visible
        let anchor = textView.frame.width == visible.width ? nil : anchorAtTop
        wrapText(inViewWidth: visible.width)
        keepCodeView(at: NSSize(width: visible.width, height: textView.frame.height))
        let height = wholeTextHeight
        keepCodeView(at: NSSize(width: visible.width, height: max(height ?? 0, visible.height)))
        if let anchor { scroll(to: anchor) }
        if let height { tellTextHeight(height) }
    }

    private func tellTextHeight(_ height: CGFloat) {
        guard height != toldTextHeight, let textHeightChanged else { return }
        toldTextHeight = height
        // Not during SwiftUI's layout of the view, which wraps the text at its width.
        Task { textHeightChanged(height) }
    }

    /// The anchor for the text in sight now; `nil` at the start of the text, which stays there anyway.
    private var anchorAtTop: WrapAnchor? {
        let top = scroll.contentView.bounds.minY
        guard textView.frame.width > 0, top > 0 else { return nil }
        if let wrapAnchor, wrapAnchor.top == top { return wrapAnchor }
        guard let offset = textView.rowStart(at: top),
            let row = textView.rects(for: NSRange(location: offset, length: 1)).first
        else { return nil }
        return WrapAnchor(offset: offset, depth: top - row.minY, top: top)
    }

    private func scroll(to anchor: WrapAnchor) {
        guard let row = textView.rects(for: NSRange(location: anchor.offset, length: 1)).first else { return }
        let clip = scroll.contentView
        let wanted = NSRect(origin: NSPoint(x: clip.bounds.minX, y: row.minY + anchor.depth), size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(wanted).origin)
        scroll.reflectScrolledClipView(clip)
        wrapAnchor = WrapAnchor(offset: anchor.offset, depth: anchor.depth, top: clip.bounds.minY)
    }

    /// Wraps the lines clear of the strip the scroller lies in.
    private func wrapText(inViewWidth width: CGFloat) {
        let wrap = max(0, width - textView.textContainerInset.width * 2 - ScrollerMetrics.strip)
        guard let container = textView.textContainer, container.size.width != wrap else { return }
        container.size = NSSize(width: wrap, height: CGFloat.greatestFiniteMagnitude)
    }

    private func keepCodeView(at size: NSSize) {
        textView.keptSize = size
        if textView.frame.size != size { textView.setFrameSize(size) }
    }

    /// Lays out every line for the text view's width and gives their height; `nil` without a width to wrap at.
    ///
    /// TextKit 2 lays out only the lines around the visible ones and guesses the height of the rest. A wrapped
    /// line's height is far from the guess, so without this each line that comes into view moves the text, and
    /// the end of the text turns out far from where the scroller shows it.
    private var wholeTextHeight: CGFloat? {
        guard let layout = textView.textLayoutManager, textView.frame.width > 0 else { return nil }
        layout.ensureLayout(for: layout.documentRange)
        return ceil(layout.usageBoundsForTextContainer.maxY) + textView.textContainerInset.height * 2
    }

    private func textChanged() {
        wrapAnchor = nil
        lines.rebuild(textView.string)
        gutter.lines = lines
        noteEdited()
        let isEmpty = textView.string.isEmpty
        if isEmpty != wasEmpty, let emptied {
            wasEmpty = isEmpty
            // Not during SwiftUI's update of the view, which loads the text.
            Task { emptied(isEmpty) }
        }
        needsLayout = true
    }

    // MARK: - Preview

    /// Takes what the page says of the preview: the switch and the page come and go with it.
    func setPreview(_ preview: FlowCodePreview?) {
        guard let preview else {
            guard let markdown else { return }
            markdown.remove()
            self.markdown = nil
            modeChanged()
            return
        }
        if let markdown {
            markdown.update(preview)
            return
        }
        scroll.contentView.postsBoundsChangedNotifications = true
        let part = FlowCodeMarkdown(editor: self, description: preview)
        markdown = part
        part.open()
        modeChanged()
    }

    /// Lays the views out anew for the mode.
    func modeChanged() {
        needsLayout = true
        let isPreviewOnly = markdown?.mode == .preview
        guard isPreviewOnly != wasPreviewOnly, let previewOnly else { return }
        wasPreviewOnly = isPreviewOnly
        // Not during SwiftUI's update of the view, which opens it in its mode.
        Task { previewOnly(isPreviewOnly) }
    }

    /// The source line at the top of the view, one-based and fractional: a wrapped line takes many rows.
    var codeTopLine: Double {
        let top = scroll.contentView.bounds.minY
        guard let offset = textView.rowStart(at: top) else { return 1 }
        let line = lines.line(of: offset)
        let start = lineTop(line)
        let end = lineTop(line + 1)
        guard end > start else { return Double(line + 1) }
        return Double(line + 1) + min(1, max(0, (top - start) / (end - start)))
    }

    /// Scrolls so that the source line `line`, fractional, is at the top.
    func scrollCode(toLine line: Double) {
        let whole = max(0, Int(line) - 1)
        let start = lineTop(whole)
        let y = start + (line - Double(whole + 1)) * (lineTop(whole + 1) - start)
        let clip = scroll.contentView
        let wanted = NSRect(origin: NSPoint(x: clip.bounds.minX, y: y), size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(wanted).origin)
        scroll.reflectScrolledClipView(clip)
    }

    /// Where a zero-based source line starts in the view; past the last line, the view's end.
    ///
    /// Every line is one paragraph: its layout fragment holds all of its rows, the empty line's too.
    private func lineTop(_ line: Int) -> CGFloat {
        guard line < lines.lineCount, let layout = textView.textLayoutManager, let content = layout.textContentManager,
            let location = content.location(content.documentRange.location, offsetBy: lines.starts[line]),
            let fragment = layout.textLayoutFragment(for: location)
        else { return textView.frame.height }
        return fragment.layoutFragmentFrame.minY + textView.textContainerOrigin.y
    }

    @objc private func scrolled() {
        markdown?.codeScrolled()
    }

    /// The shown editor with a preview under `view`, the one ⌥⌘P cycles.
    static func withPreview(under view: NSView?) -> FlowCodeView? {
        guard let view, !view.isHidden else { return nil }
        if let editor = view as? FlowCodeView, editor.markdown != nil { return editor }
        for child in view.subviews {
            if let editor = withPreview(under: child) { return editor }
        }
        return nil
    }

    // MARK: - Text delegate

    func undoManager(for view: NSTextView) -> UndoManager? {
        undo
    }

    func textDidChange(_ notification: Notification) {
        takeEditedText()
    }

    /// Takes the text after Undo or Redo: `NSTextView` changes it without sending `textDidChange`.
    @objc private func undoneOrRedone() {
        takeEditedText()
    }

    private func takeEditedText() {
        guard let storage = textView.textStorage else { return }
        let edited = editedRange.map { NSIntersectionRange($0, NSRange(location: 0, length: storage.length)) }
        editedRange = nil
        coloring.apply(to: storage, language: language, semantic: [], edited: edited)
        textChanged()
        // Now, not on the next layout: the text view scrolls to the caret as soon as this returns.
        fitCodeView()
        markdown?.renderPreview(after: FilesMetrics.markdownRenderDelay)
    }

    func textDidEndEditing(_ notification: Notification) {
        saveIfChanged()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        gutter.needsDisplay = true
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)), let revert, textView.isEditable else {
            return false
        }
        replaced = nil
        load(revert())
        return true
    }

    func textView(
        _ textView: NSTextView,
        shouldChangeTextIn affectedCharRange: NSRange,
        replacementString: String?
    ) -> Bool {
        // The text storage's delegate is TextKit 2's content storage, so edits are noted here.
        let inserted = NSRange(
            location: affectedCharRange.location,
            length: (replacementString as NSString?)?.length ?? 0
        )
        editedRange = editedRange.map { NSUnionRange($0, inserted) } ?? inserted
        return true
    }
}
