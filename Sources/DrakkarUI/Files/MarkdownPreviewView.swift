import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import UniformTypeIdentifiers
import WebKit

/// What a Markdown preview asks of the editor it belongs to.
@MainActor
protocol MarkdownPreviewOwner: AnyObject {
    /// The user scrolled the preview; `line` is the one-based source line at its top, fractional.
    func previewScrolled(toLine line: Double)
    /// A link to a file of the copy or to the web was clicked.
    func previewOpens(_ target: MarkdownLinkTarget)
    /// ⌘F, ⌘G, ⇧⌘G and Esc in the preview.
    func previewWantsFind()
    func previewWantsFindNext(backwards: Bool)
    func previewCancelled()
    func previewWantsSave()
    /// A double click on the page's text, away from its links and buttons.
    func previewDoubleClicked()
}

extension MarkdownPreviewOwner {
    func previewDoubleClicked() {}
}

/// The rendered Markdown file: a web view that runs none of the document's scripts, loads nothing
/// from the network and no file by itself; images come from the copy through the app.
package final class MarkdownPreviewView: FlippedView, EditorMenuCommands, NSMenuItemValidation {
    weak var owner: (any MarkdownPreviewOwner)?
    private var webView: PreviewWebView
    private let read: @MainActor (String) async -> Data?
    private let directory: String
    /// The links the page was rendered with besides those its text writes; a click reads them the same way.
    private let links: MarkdownLinkOptions
    private let base: URL
    /// The background of a page set flush with the view's edges; `nil` for the page with its margins.
    private let flushBackground: RGBA?
    /// Rules after the stylesheet's, for a page of its own look.
    private let style: String
    /// True once the first page finished loading.
    package private(set) var isLoaded = false
    /// True once the first page is on screen with its fonts: before it the text is still unset or invisible.
    package private(set) var isDrawn = false
    /// Told once, when ``isDrawn`` turns true.
    var onDrawn: (() -> Void)?
    var onEachLoad: (() -> Void)?
    private var isSplit = true
    /// The page to show once the first load finished, the line to scroll it to and whether it is split.
    private var pending: MarkdownPage?
    private var pendingLine: Double?
    private var pendingSplit: Bool?
    private var shown: MarkdownPage?
    private var pendingPosition: Double?
    private var pendingFocus = false
    private(set) var graphicsWatch: GraphicsProcessWatch?
    private var lostGraphics = false
    private let messages = MessageRelay()
    /// The page's scroller: a page draws its own by WebKit's rules, which take width and cannot fade.
    private let scroller = ChromeScroller(frame: NSRect(x: 0, y: 0, width: 10, height: 100))
    private let navigation = NavigationGuard()
    private static let log = DrakkarLog(.editor)
    private static let scriptCallsLand = Duration.milliseconds(30)

    /// Creates the preview of a file of a copy.
    ///
    /// - Parameters:
    ///   - directory: Folder of the file in the copy: empty, or ending with `/`.
    ///   - links: The ``MarkdownHTML/render(_:at:options:)`` options of the pages it shows.
    ///   - flush: Sets the text flush with the view's edges, without the page's margins and column, over this
    ///     background; `nil` for the page of a file.
    ///   - style: CSS rules after the stylesheet's, such as the Ask panel's look of a conversation.
    ///   - read: Reads a file of the copy by its path from the root, as a URL writes it; `nil`
    ///     for one outside the copy.
    init(
        directory: String,
        links: MarkdownLinkOptions = [],
        flush: RGBA? = nil,
        style: String = "",
        read: @escaping @MainActor (String) async -> Data?
    ) {
        self.directory = directory
        self.links = links
        flushBackground = flush
        self.style = style
        self.read = read
        base = MarkdownPreviewScript.fileURL(directory)
        webView = Self.makeWebView(read: read, messages: messages)
        super.init(frame: .zero)
        navigation.onLoaded = { [weak self] in self?.loaded() }
        navigation.onCrashed = { [weak self] in self?.reload() }
        messages.onMessage = { [weak self] body in self?.received(body) }
        wantsLayer = true
        layer?.backgroundColor = background.nsColor.cgColor
        scroller.target = self
        scroller.action = #selector(scrollerMoved)
        addSubview(scroller)
        placeWebView()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    private var background: RGBA { flushBackground ?? Theme.Color.surfaceTerminal }

    private static func makeWebView(
        read: @escaping @MainActor (String) async -> Data?,
        messages: MessageRelay
    ) -> PreviewWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(FontSchemeHandler(), forURLScheme: MarkdownPreviewScript.fontScheme)
        configuration.setURLSchemeHandler(
            CopyFileSchemeHandler(read: read),
            forURLScheme: MarkdownPreviewScript.fileScheme
        )
        let controller = configuration.userContentController
        controller.addUserScript(
            WKUserScript(
                source: MarkdownPreviewScript.source,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true,
                in: .defaultClient
            )
        )
        controller.add(messages, contentWorld: .defaultClient, name: MarkdownPreviewScript.handler)
        return PreviewWebView(frame: .zero, configuration: configuration)
    }

    private func placeWebView() {
        // The page loads and takes its place back at this size: a layout pass may come after both.
        webView.frame = Self.wholePoints(bounds, of: self)
        webView.underPageBackgroundColor = background.nsColor
        // Workaround: the page draws its own background; the view's, near black in Dark, would show as a dark line
        // along the edge a widening preview gains before the page draws it. WebKit's setter is the private
        // `_setDrawsBackground:`. Remove when WKWebView has a public way to turn its background off.
        if webView.responds(to: NSSelectorFromString("_setDrawsBackground:")) {
            webView.setValue(false, forKey: "drawsBackground")
        }
        webView.allowsMagnification = false
        webView.allowsBackForwardNavigationGestures = false
        webView.navigationDelegate = navigation
        webView.commands = self
        // Hidden until the page is there: an empty web view is white.
        webView.isHidden = true
        addSubview(webView, positioned: .below, relativeTo: scroller)
        needsLayout = true
    }

    package override func layout() {
        super.layout()
        webView.frame = Self.wholePoints(bounds, of: self)
        scroller.frame = NSRect(
            x: bounds.maxX - ScrollerMetrics.strip,
            y: 0,
            width: ScrollerMetrics.strip,
            height: bounds.height
        )
        controlsMoved()
    }

    // The whole points depend on where the preview sits in the window, not only on its size.
    package override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        needsLayout = true
    }

    package override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
        replaceLostPage()
    }

    package override func viewDidUnhide() {
        super.viewDidUnhide()
        replaceLostPage()
    }

    /// Returns the rect grown to whole points of the window, in the coordinates of the view.
    ///
    /// The page covers only whole points from a whole point: off them, as a scaled interface lays out, a strip of
    /// the web view's own background shows as a line along an edge. The page reaches under the fraction of a point
    /// round the preview instead.
    static func wholePoints(_ rect: NSRect, of view: NSView) -> NSRect {
        guard view.window != nil else { return rect }
        let inWindow = view.convert(rect, to: nil)
        let minX = inWindow.minX.rounded(.down)
        let minY = inWindow.minY.rounded(.down)
        let whole = NSRect(
            x: minX,
            y: minY,
            width: inWindow.maxX.rounded(.up) - minX,
            height: inWindow.maxY.rounded(.up) - minY
        )
        return view.convert(whole, from: nil)
    }

    // MARK: - Controls on top

    /// Controls floating over the page, such as the Markdown mode switch.
    var controlsOnTop: [NSView] = [] {
        didSet { controlsMoved() }
    }
    /// The areas the page last got for ``controlsOnTop``, in its pixels from the top left.
    private var shownControls: [[Double]]?

    /// Gives the page an area with the pointing hand under each control on top, after the controls or
    /// the preview moved.
    ///
    /// WebKit sets the cursor itself, a moment later, from what the page has under the mouse: without
    /// the area it puts the I-beam back over a control's hand, as the mouse comes off the page's
    /// scroller onto the control. Clicks never reach the area: the control on top takes them.
    func controlsMoved() {
        guard isLoaded else { return }
        let rects = controlsOnTop.filter { $0.superview != nil && !$0.isHidden }.map { control in
            let rect = webView.convert(control.bounds, from: control)
            let top = webView.isFlipped ? rect.minY : webView.bounds.height - rect.maxY
            return [rect.minX, top, rect.width, rect.height].map(Double.init)
        }
        guard rects != shownControls else { return }
        shownControls = rects
        call("drakkar.setControls(rects)", ["rects": rects])
    }

    /// The view that takes the keyboard: ⌘F, ⌘G and text selection.
    package var focusView: NSView { webView }

    // MARK: - Content

    /// Shows a rendered page; the scroll position stays.
    func show(_ page: MarkdownPage, split: Bool, line: Double?) {
        guard isLoaded else {
            if shown == nil {
                isSplit = split
                pendingLine = line
                load(page)
            } else {
                pending = page
                pendingLine = line ?? pendingLine
                pendingSplit = split
            }
            return
        }
        if split != isSplit {
            isSplit = split
            call("drakkar.setSplit(split)", ["split": split])
        }
        if page != shown {
            shown = page
            call(
                "drakkar.update(html, empty, lines)",
                ["html": page.html, "empty": page.isEmpty, "lines": page.lineCount]
            )
        }
        if let line { scroll(toLine: line) }
    }

    /// Scrolls so that the source line `line`, fractional, is at the top.
    func scroll(toLine line: Double) {
        guard isLoaded else {
            pendingLine = line
            return
        }
        call("drakkar.scrollToLine(line)", ["line": line])
    }

    @objc private func scrollerMoved() {
        call("drakkar.scrollToPosition(position)", ["position": scroller.doubleValue])
    }

    /// Hands the wheel to the scroll view around, but for a gesture sideways, which scrolls a wide code block or table:
    /// the page is as tall as its text and has nothing else to scroll.
    func passScrollUp() {
        webView.passesScrollUp = true
        scroller.isHidden = true
    }

    /// The wheel over the scroller scrolls the page under it.
    package override func scrollWheel(with event: NSEvent) {
        webView.scrollWheel(with: event)
    }

    /// Scrolls to the heading or named element `id`.
    func scroll(toAnchor id: String) {
        guard isLoaded else { return }
        call("drakkar.anchor(id)", ["id": id])
    }

    /// Takes the selection off the page.
    func clearSelection() {
        guard isLoaded else { return }
        call("window.getSelection()?.removeAllRanges()", [:])
    }

    /// The text selected on the page; `nil` before the page loaded.
    package func selectedText() async -> String? {
        guard isLoaded else { return nil }
        return await evaluate("return window.getSelection()?.toString() ?? ''", [:]) as? String
    }

    /// The source line at the top, fractional; `nil` before the page loaded.
    func topLine() async -> Double? {
        guard isLoaded else { return pendingLine }
        return await evaluate("return drakkar.topLine()", [:]) as? Double
    }

    func textHeight() async -> CGFloat? {
        try? await Task.sleep(for: Self.scriptCallsLand)
        // Measured after the fonts: they change where lines wrap.
        let script = """
            document.documentElement.style.overflow = 'hidden';
            document.body.style.overflow = 'hidden';
            await document.fonts.ready;
            return Math.ceil(document.getElementById('md-root').getBoundingClientRect().bottom);
            """
        return (await evaluate(script, [:]) as? NSNumber).map { CGFloat(truncating: $0) }
    }

    /// Loads the page with `page` in it, at the file's folder in the copy.
    private func load(_ page: MarkdownPage) {
        shown = page
        navigation.allowsNextLoad = true
        webView.loadHTMLString(
            MarkdownPreviewScript.page(
                body: page.html,
                page: page,
                base: base,
                split: isSplit,
                flush: flushBackground,
                style: style
            ),
            baseURL: base
        )
    }

    /// Loads the last page again after the web content process ended.
    private func reload() {
        guard let page = pending ?? shown else { return }
        isLoaded = false
        pending = nil
        isSplit = pendingSplit ?? isSplit
        pendingSplit = nil
        load(page)
    }

    func graphicsExited() {
        graphicsWatch = nil
        lostGraphics = true
        replaceLostPage()
    }

    private func replaceLostPage() {
        guard lostGraphics, window != nil, !isHiddenOrHasHiddenAncestor else { return }
        lostGraphics = false
        Self.log.notice("Preview lost its graphics process, showing it again")
        if isLoaded { pendingPosition = scroller.doubleValue }
        if let focused = window?.firstResponder as? NSView, focused.isDescendant(of: webView) { pendingFocus = true }
        let lost = webView
        lost.navigationDelegate = nil
        lost.configuration.userContentController.removeAllScriptMessageHandlers()
        webView = Self.makeWebView(read: read, messages: messages)
        webView.passesScrollUp = lost.passesScrollUp
        lost.removeFromSuperview()
        placeWebView()
        reload()
    }

    private func restorePlace() {
        if let position = pendingPosition, position > 0, pendingLine == nil {
            call("drakkar.scrollToPosition(position)", ["position": position])
        }
        pendingPosition = nil
        if pendingFocus, let window, window.firstResponder === window { window.makeFirstResponder(webView) }
        pendingFocus = false
    }

    private func loaded() {
        isLoaded = true
        webView.isHidden = false
        graphicsWatch = GraphicsProcessWatch(of: webView) { [weak self] in self?.graphicsExited() }
        if !isDrawn { waitUntilDrawn() }
        // A new page has none of the areas.
        shownControls = nil
        controlsMoved()
        restorePlace()
        if let pending {
            self.pending = nil
            let line = pendingLine
            let split = pendingSplit ?? isSplit
            pendingLine = nil
            pendingSplit = nil
            show(pending, split: split, line: line)
        } else if let line = pendingLine {
            pendingLine = nil
            scroll(toLine: line)
        }
        onEachLoad?()
    }

    /// Sets ``isDrawn`` once the loaded page has its fonts and has gone to the screen.
    ///
    /// The bundled fonts come after the page, and until they do its text is invisible; two frames after them the
    /// page with them is on screen. A page out of sight gets no frames: there the wait ends after a moment.
    private func waitUntilDrawn() {
        Task { [weak self] in
            let script = """
                await document.fonts.ready;
                await Promise.race([
                    new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))),
                    new Promise(done => setTimeout(done, 250)),
                ]);
                """
            _ = await self?.evaluate(script, [:])
            // Re-check after await: a reload after a crash may have drawn it meanwhile.
            guard let self, !self.isDrawn else { return }
            self.isDrawn = true
            self.onDrawn?()
        }
    }

    // MARK: - Find

    /// The rendered text, all text nodes joined; marks of an earlier search are cleared.
    func findText() async -> String? {
        guard isLoaded else { return nil }
        return await evaluate("return drakkar.findText()", [:]) as? String
    }

    /// Marks matches of the rendered text, in UTF-16 ranges of ``findText()``.
    func mark(_ ranges: [NSRange]) async {
        let pairs = ranges.map { [$0.location, $0.length] }
        _ = await evaluate("drakkar.mark(ranges)", ["ranges": pairs])
    }

    /// Lights the match at `index` and scrolls to it.
    func showMatch(_ index: Int) {
        call("drakkar.current(index)", ["index": index])
    }

    func clearFind() {
        guard isLoaded else { return }
        call("drakkar.clearFind()", [:])
    }

    // MARK: - Script

    private func call(_ body: String, _ arguments: [String: Any]) {
        Task { _ = await evaluate(body, arguments) }
    }

    package func evaluate(_ body: String, _ arguments: [String: Any]) async -> Any? {
        // The load replaces the empty page: WebKit answers a script awaiting there only once its garbage is collected.
        guard isLoaded else { return nil }
        do {
            return try await webView.callAsyncJavaScript(
                body,
                arguments: arguments,
                in: nil,
                contentWorld: .defaultClient
            )
        } catch {
            Self.log.error("Preview script failed", error: error)
            return nil
        }
    }

    private func received(_ body: Any) {
        guard let message = body as? [String: Any], let kind = message["kind"] as? String else { return }
        switch kind {
        case "scroll":
            if let line = message["line"] as? Double { owner?.previewScrolled(toLine: line) }
        case "scroller":
            pageScrolled(message)
        case "copy":
            guard let text = message["text"] as? String else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        case "link":
            guard let href = message["href"] as? String else { return }
            owner?.previewOpens(MarkdownLinkTarget.resolve(href, from: directory, options: links))
        case "doubleClick":
            owner?.previewDoubleClicked()
        default:
            break
        }
    }

    /// Shows where the page is on the scroller, for a moment when the user moved it.
    private func pageScrolled(_ message: [String: Any]) {
        guard let proportion = message["proportion"] as? Double, let position = message["position"] as? Double
        else { return }
        scroller.knobProportion = proportion
        scroller.doubleValue = position
        if message["byUser"] as? Bool == true { scroller.noteUserScrolled() }
    }

    // MARK: - Menu

    package func saveFile(_ sender: Any?) {
        owner?.previewWantsSave()
    }

    package func findInFile(_ sender: Any?) {
        owner?.previewWantsFind()
    }

    package func replaceInFile(_ sender: Any?) {}

    package func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        // Replace edits the source: it works in Editor and Split, not over the preview.
        menuItem.action != #selector(replaceInFile(_:))
    }

    fileprivate func key(_ key: PreviewWebView.Key) {
        switch key {
        case .find: owner?.previewWantsFind()
        case .next: owner?.previewWantsFindNext(backwards: false)
        case .previous: owner?.previewWantsFindNext(backwards: true)
        case .cancel: owner?.previewCancelled()
        case .save: owner?.previewWantsSave()
        }
    }
}

/// The web view with the editor's find and save keys.
private final class PreviewWebView: WKWebView {
    /// True when the view around scrolls the page's text, and the page itself only its wide blocks sideways.
    var passesScrollUp = false
    private var gesture = WheelGesture()
    private var eventsBeforeAxis: [NSEvent] = []

    override func scrollWheel(with event: NSEvent) {
        guard passesScrollUp, let outer = enclosingScrollView else { return super.scrollWheel(with: event) }
        eventsBeforeAxis.append(event)
        let axis = gesture.axis(
            of: WheelGesture.Move(
                x: event.scrollingDeltaX,
                y: event.scrollingDeltaY,
                phase: event.phase,
                momentum: event.momentumPhase
            )
        )
        guard let axis else { return }
        let events = eventsBeforeAxis
        eventsBeforeAxis = []
        for event in events {
            switch axis {
            case .horizontal: super.scrollWheel(with: event)
            case .vertical: outer.scrollWheel(with: event)
            }
        }
    }

    enum Key {
        case find, next, previous, cancel, save
    }

    weak var commands: MarkdownPreviewView?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self || (window?.firstResponder as? NSView)?.isDescendant(of: self) == true
        else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch (event.shortcutCharacters?.lowercased() ?? "", flags) {
        case ("f", .command): commands?.key(.find)
        case ("g", .command): commands?.key(.next)
        case ("g", [.command, .shift]): commands?.key(.previous)
        case ("s", .command): commands?.key(.save)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func cancelOperation(_ sender: Any?) {
        commands?.key(.cancel)
    }

    override func keyDown(with event: NSEvent) {
        if Int(event.keyCode) == FilesKeyCode.escape {
            commands?.key(.cancel)
        } else {
            super.keyDown(with: event)
        }
    }
}

/// Passes the script's messages on without the content controller keeping the preview alive.
private final class MessageRelay: NSObject, WKScriptMessageHandler {
    var onMessage: ((Any) -> Void)?

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        onMessage?(message.body)
    }
}

/// Lets the page itself load and nothing else: links go through the script to the app.
private final class NavigationGuard: NSObject, WKNavigationDelegate {
    var onLoaded: (() -> Void)?
    var onCrashed: (() -> Void)?
    var allowsNextLoad = false

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        // Only the page the app loads, never one the document asks for (a form, a refresh).
        if allowsNextLoad, navigationAction.navigationType == .other, navigationAction.targetFrame?.isMainFrame == true
        {
            allowsNextLoad = false
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        onLoaded?()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onCrashed?()
    }
}

/// Serves files of the copy to the page, such as its images; the store refuses any outside it.
private final class CopyFileSchemeHandler: NSObject, WKURLSchemeHandler {
    private let read: @MainActor (String) async -> Data?
    /// Tasks the web view stopped: answering one raises an exception.
    private var stopped: Set<ObjectIdentifier> = []

    init(read: @escaping @MainActor (String) async -> Data?) {
        self.read = read
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else { return }
        let path = String(url.path(percentEncoded: true).drop { $0 == "/" })
        let id = ObjectIdentifier(urlSchemeTask)
        Task { [weak self] in
            let data = await self?.read(path)
            // Re-check after await: the web view may have stopped the task meanwhile.
            guard let self, self.stopped.remove(id) == nil else { return }
            guard let data else {
                urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            urlSchemeTask.didReceive(
                URLResponse(url: url, mimeType: type, expectedContentLength: data.count, textEncodingName: nil)
            )
            urlSchemeTask.didReceive(data)
            urlSchemeTask.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        stopped.insert(ObjectIdentifier(urlSchemeTask))
    }
}

/// Serves the bundled fonts to the page, which cannot see the fonts registered for the app.
private final class FontSchemeHandler: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let name = urlSchemeTask.request.url?.lastPathComponent ?? ""
        guard let url = urlSchemeTask.request.url, let data = BundledFonts.data(named: name) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let type = name.hasSuffix(".otf") ? "font/otf" : "font/ttf"
        urlSchemeTask.didReceive(
            URLResponse(url: url, mimeType: type, expectedContentLength: data.count, textEncodingName: nil)
        )
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}
