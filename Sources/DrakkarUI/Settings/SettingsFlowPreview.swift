import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// How the Settings editor previews its text as Markdown; an editor without one has no switch and no page.
struct FlowCodePreview {
    /// Where a picked mode is kept.
    var modes: SettingsEditorModes
    /// The file or line among `modes`; `nil` keeps no mode, as for a line not saved yet.
    var key: String?
    /// The mode it opens in until another is picked.
    var defaultMode = MarkdownViewMode.editor
    /// Opens in `defaultMode` even when another was picked before.
    var ignoresPickedMode = false
    /// The shortcut that cycles the modes, which the switch's tooltips name.
    var cycleKeys: String?
    /// The file's path from its root and the files a link may open from there; without a list every relative
    /// link is plain text.
    var location = MarkdownLocation(path: "")
    /// Leaves the `---` header off the page, for a text that holds one; the code keeps it.
    var hidesHeader = false
    /// Reads a file for the page, by its path from the root as a URL writes it; `nil` shows no picture.
    var read: (@MainActor (String) async -> Data?)?
    /// Opens a listed file, by its path from the root, when a link is clicked.
    var openFile: ((String) -> Void)?
    /// Opens a web or mail address.
    var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// The mode the editor opens in.
    var startMode: MarkdownViewMode {
        ignoresPickedMode ? defaultMode : modes.mode(of: key) ?? defaultMode
    }

    /// The links a page of this description makes besides those its text writes, and how it reads them.
    nonisolated static let linkOptions: MarkdownLinkOptions = [.listedFilesOnly]

    /// A ``read`` that takes the path as a URL writes it, decodes it and stays under the root: what climbs out of
    /// it reads nothing.
    ///
    /// - Parameter file: Reads a file by its plain path from the root.
    /// - Returns: The ``read``.
    static func reading(
        _ file: @escaping @MainActor (String) async -> Data?
    ) -> @MainActor (String) async -> Data? {
        { path in
            guard case .file(let plain, _) = MarkdownLinkTarget.resolve("/" + path, from: "") else { return nil }
            return await file(plain)
        }
    }
}

// MARK: - What each page's file gets

extension FlowCodePreview {
    /// The preview of a line's own text; `nil` for a line that has none.
    ///
    /// A rule's and a role's text has no folder: no file or picture is reached from it.
    ///
    /// - Parameters:
    ///   - line: The line.
    ///   - address: Where its editor writes, which keeps its mode.
    ///   - modes: The page's modes.
    ///   - cycleKeys: The shortcut that cycles the modes.
    ///   - openFile: Opens a file of a skill's folder by its path in the folder.
    /// - Returns: The preview.
    static func line(
        _ line: FlowLine,
        at address: FlowEditorAddress,
        modes: SettingsEditorModes,
        cycleKeys: String?,
        openFile: @escaping (String) -> Void
    ) -> FlowCodePreview? {
        guard FlowsPage.hasMarkdownPreview(line) else { return nil }
        var preview = FlowCodePreview(modes: modes, key: FlowsPageState.editorModeKey(address), cycleKeys: cycleKeys)
        if case .skill(let skill) = line.kind, skill.isFolder {
            preview.openIn(skill, at: FlowFile.skillFileName, openFile: openFile)
        }
        return preview
    }

    /// The preview of a file of a skill's folder; `nil` for one that is not Markdown.
    ///
    /// - Parameters:
    ///   - path: The file's path in the folder.
    ///   - skill: The skill.
    ///   - address: Where its editor writes, which keeps its mode.
    ///   - modes: The page's modes.
    ///   - cycleKeys: The shortcut that cycles the modes.
    ///   - openFile: Opens a file of the folder by its path in it.
    /// - Returns: The preview.
    static func skillFile(  // swiftlint:disable:this function_parameter_count
        _ path: String,
        of skill: FlowSkill,
        at address: FlowEditorAddress,
        modes: SettingsEditorModes,
        cycleKeys: String?,
        openFile: @escaping (String) -> Void
    ) -> FlowCodePreview? {
        guard MarkdownFile.isMarkdown(path) else { return nil }
        var preview = FlowCodePreview(modes: modes, key: FlowsPageState.editorModeKey(address), cycleKeys: cycleKeys)
        preview.openIn(skill, at: path, openFile: openFile)
        return preview
    }

    private mutating func openIn(_ skill: FlowSkill, at path: String, openFile: @escaping (String) -> Void) {
        location = MarkdownLocation(path: path, files: [FlowFile.skillFileName] + skill.files.map(\.path))
        read = Self.reading { file in skill.files.first { $0.path == file }?.data }
        self.openFile = openFile
    }

    /// The preview of a file of an imported plugin; `nil` for one that is not Markdown.
    ///
    /// The file is someone else's: its folder is not read and no link leads into it. It opens in Preview, its
    /// header left off; while an update of the plugin waits for Allow it opens as text, whatever was picked: the
    /// page shows neither hidden comments nor the header.
    ///
    /// - Parameters:
    ///   - path: The file's path in the plugin's copy.
    ///   - plugin: The plugin's line.
    ///   - isWaitingForAllow: Whether an update of it waits.
    ///   - modes: The page's modes.
    ///   - cycleKeys: The shortcut that cycles the modes.
    /// - Returns: The preview.
    static func pluginFile(
        _ path: String,
        plugin: String,
        isWaitingForAllow: Bool,
        modes: SettingsEditorModes,
        cycleKeys: String?
    ) -> FlowCodePreview? {
        guard MarkdownFile.isMarkdown(path) else { return nil }
        return FlowCodePreview(
            modes: modes,
            key: FlowsPageState.editorModeKey(plugin: plugin, path: path),
            defaultMode: isWaitingForAllow ? .editor : .preview,
            ignoresPickedMode: isWaitingForAllow,
            cycleKeys: cycleKeys,
            hidesHeader: true
        )
    }

    /// The preview of a file of an automation or of its skill; `nil` for one that is not Markdown.
    ///
    /// - Parameters:
    ///   - path: The file's path from its root: the automation's folder, or the skill's for a skill's file.
    ///   - key: The key of its mode.
    ///   - files: What links may open, by their path from the same root.
    ///   - modes: The page's modes.
    ///   - cycleKeys: The shortcut that cycles the modes.
    ///   - read: Reads a file by its plain path from the same root.
    ///   - openFile: Opens a listed file.
    /// - Returns: The preview.
    static func automationFile(  // swiftlint:disable:this function_parameter_count
        _ path: String,
        key: String,
        files: [String],
        modes: SettingsEditorModes,
        cycleKeys: String?,
        read: @escaping @MainActor (String) async -> Data?,
        openFile: @escaping (String) -> Void
    ) -> FlowCodePreview? {
        guard MarkdownFile.isMarkdown(path) else { return nil }
        return FlowCodePreview(
            modes: modes,
            key: key,
            cycleKeys: cycleKeys,
            location: MarkdownLocation(path: path, files: files),
            read: reading(read),
            openFile: openFile
        )
    }
}

/// The switch, the page and the divider of an editor with a preview.
///
/// The code stays laid out for the whole width under the page in Preview: its height is real and its scroll
/// position stays, so coming back moves nothing.
final class FlowCodeMarkdown {
    private(set) var mode = MarkdownViewMode.editor
    private(set) var preview: MarkdownPreviewView?
    private weak var editor: FlowCodeView?
    private var description: FlowCodePreview
    private let modeSwitch = MarkdownModeSwitch()
    private let divider = Surface(background: Theme.Color.borderDivider)
    private let handle = DividerHandle(.horizontal)
    /// Share of the width the code takes in Split.
    private var splitFraction: CGFloat = 0.5
    private var splitDragStart: CGFloat = 0
    private var render: Task<Void, Never>?
    /// True while the code scrolls to follow the page, so it does not drive the page back.
    private var followingPreview = false

    init(editor: FlowCodeView, description: FlowCodePreview) {
        self.editor = editor
        self.description = description
        // A switch made in Editor lights nothing until its mode is set, and opening in Editor changes no mode.
        modeSwitch.mode = mode
        modeSwitch.cycleKeys = description.cycleKeys
        modeSwitch.onPick = { [weak self] in self?.pick($0) }
        editor.addSubview(modeSwitch)
        editor.textView.controlsOnTop = [modeSwitch]
    }

    /// Shows the mode the file opens in.
    func open() {
        show(description.startMode)
    }

    /// Takes the description the page gives now; the mode stays what the user sees.
    func update(_ description: FlowCodePreview) {
        let filesChanged = description.location != self.description.location
        self.description = description
        modeSwitch.cycleKeys = description.cycleKeys
        // A file added or gone makes a link of the text or text of a link.
        if filesChanged { renderPreview(after: nil) }
    }

    /// Takes the switch and the page off the editor.
    func remove() {
        render?.cancel()
        modeSwitch.removeFromSuperview()
        preview?.removeFromSuperview()
        divider.removeFromSuperview()
        handle.removeFromSuperview()
        editor?.textView.controlsOnTop = []
    }

    // MARK: - Modes

    /// Moves to the next mode, as ⌥⌘P does.
    func cycle() {
        pick(mode.next)
    }

    private func pick(_ mode: MarkdownViewMode) {
        description.modes.remember(mode, of: description.key)
        show(mode)
    }

    private func show(_ new: MarkdownViewMode) {
        guard let editor, new != mode else { return }
        let old = mode
        let hadFocus = (editor.window?.firstResponder as? NSView)?.isDescendant(of: editor) == true
        let line = editor.codeTopLine
        mode = new
        modeSwitch.mode = new
        if new != .editor { makePreview() }
        editor.modeChanged()
        switch new {
        case .editor:
            render?.cancel()
            if old == .preview { followPreviewTop() }
        case .split:
            renderPreview(after: nil)
            if old == .preview { followPreviewTop() }
        case .preview:
            renderPreview(after: nil, line: old == .editor ? line : nil)
        }
        if hadFocus { editor.window?.makeFirstResponder(keyView) }
    }

    /// The view that takes the keyboard in this mode.
    private var keyView: NSView? {
        mode == .preview ? preview?.focusView : editor?.textView
    }

    private func makePreview() {
        guard preview == nil, let editor else { return }
        let view = MarkdownPreviewView(
            directory: description.location.directory,
            links: FlowCodePreview.linkOptions
        ) { [weak self] path in
            guard let read = self?.description.read else { return nil }
            return await read(path)
        }
        view.owner = self
        view.controlsOnTop = [modeSwitch]
        editor.addSubview(view, positioned: .below, relativeTo: modeSwitch)
        preview = view
        editor.addSubview(divider, positioned: .below, relativeTo: modeSwitch)
        editor.addSubview(handle, positioned: .below, relativeTo: modeSwitch)
        handle.onBegin = { [weak self, weak editor] in
            guard let self, let editor else { return }
            self.splitDragStart = self.splitFraction * editor.bounds.width
        }
        handle.onDrag = { [weak self, weak editor] distance in
            guard let self, let editor, editor.bounds.width > 0 else { return }
            self.splitFraction = (self.splitDragStart + distance) / editor.bounds.width
            editor.needsLayout = true
        }
        handle.onReset = { [weak self, weak editor] in
            self?.splitFraction = 0.5
            editor?.needsLayout = true
        }
    }

    /// Scrolls the code to the page's top line once the page tells it.
    private func followPreviewTop() {
        guard let preview else { return }
        Task { [weak self, weak preview] in
            guard let line = await preview?.topLine() else { return }
            // Re-check after await: the mode may have changed again.
            guard let self, self.mode != .preview else { return }
            self.follow(line)
        }
    }

    private func follow(_ line: Double) {
        followingPreview = true
        defer { followingPreview = false }
        editor?.scrollCode(toLine: line)
    }

    // MARK: - Rendering

    /// Renders the editor's text into the page, now or after a pause in typing, saved or not.
    ///
    /// - Parameters:
    ///   - delay: The pause; `nil` renders at once.
    ///   - line: Where the page scrolls in Preview; Split follows the code anyway.
    func renderPreview(after delay: Duration?, line: Double? = nil) {
        guard mode != .editor, let preview, let editor else { return }
        render?.cancel()
        let source = editor.textView.string
        let text = description.hidesHeader ? Frontmatter.blankingHeader(in: source) : source
        let location = description.location
        render = Task { [weak self, weak preview] in
            if let delay {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            let page = await Self.page(of: text, at: location)
            // Re-check after await: the mode, the text or the editor may have changed meanwhile.
            guard !Task.isCancelled, let self, let preview, self.preview === preview, self.mode != .editor
            else { return }
            let split = self.mode == .split
            preview.show(page, split: split, line: split ? self.editor?.codeTopLine : line)
        }
    }

    @concurrent
    nonisolated private static func page(of text: String, at location: MarkdownLocation) async -> MarkdownPage {
        MarkdownHTML.render(text, at: location, options: FlowCodePreview.linkOptions)
    }

    // MARK: - Layout and scrolling

    /// Places the switch, the divider and the page for the mode.
    ///
    /// - Returns: The width the code is laid out for.
    func layout(in bounds: NSRect) -> CGFloat {
        typealias Dims = FilesMetrics
        let width = bounds.width
        var source = width
        let split = mode == .split
        divider.isHidden = !split
        handle.isHidden = !split
        preview?.isHidden = mode == .editor
        switch mode {
        case .editor:
            break
        case .split:
            let least = min(Dims.markdownMinimumSide, width / 2)
            source = min(max(least, (width * splitFraction).rounded()), width - least)
            divider.frame = NSRect(x: source, y: 0, width: 1, height: bounds.height)
            let thickness = Metrics.resizeHandleThickness
            handle.frame = NSRect(x: source + 0.5 - thickness / 2, y: 0, width: thickness, height: bounds.height)
            preview?.frame = NSRect(x: source + 1, y: 0, width: max(0, width - source - 1), height: bounds.height)
        case .preview:
            preview?.frame = bounds
        }
        placeSwitch(in: bounds)
        return source
    }

    private func placeSwitch(in bounds: NSRect) {
        typealias Dims = FilesMetrics
        let size = modeSwitch.fittingSize
        // Over the code the switch keeps clear of the scroller: off it straight onto the switch, the cursor
        // stayed the scroller's or the text's.
        let right =
            mode == .editor ? ScrollerMetrics.strip + Dims.markdownSwitchScrollerGap : Dims.markdownSwitchRight
        let frame = NSRect(
            x: bounds.width - right - size.width,
            y: bounds.height - Dims.markdownSwitchTop - size.height,
            width: size.width,
            height: size.height
        )
        if modeSwitch.frame != frame {
            modeSwitch.frame = frame
            if let editor { editor.window?.invalidateCursorRects(for: editor.textView) }
        }
        preview?.controlsMoved()
    }

    /// The code scrolled: in Split the page follows, unless the code is following it.
    func codeScrolled() {
        guard mode == .split, !followingPreview, let preview, let editor else { return }
        preview.scroll(toLine: editor.codeTopLine)
    }
}

// MARK: - The page's requests

extension FlowCodeMarkdown: MarkdownPreviewOwner {
    func previewScrolled(toLine line: Double) {
        guard mode == .split else { return }
        follow(line)
    }

    func previewOpens(_ target: MarkdownLinkTarget) {
        switch target {
        case .external(let url):
            description.openURL(url)
        case .anchor(let anchor):
            preview?.scroll(toAnchor: anchor)
        case .file(let path, let anchor) where path == description.location.path:
            if let anchor { preview?.scroll(toAnchor: anchor) }
        case .file(let path, _):
            // Raw HTML of the file can link to anything: only what the list holds opens.
            if description.location.files?.contains(path) == true { description.openFile?(path) }
        case .fileLine, .blocked:
            break
        }
    }

    // This page has no find bar.
    func previewWantsFind() {}

    func previewWantsFindNext(backwards: Bool) {}

    // Esc gives up nothing here: the page has nothing to give up.
    func previewCancelled() {}

    func previewWantsSave() {
        editor?.saveIfChanged()
    }
}
