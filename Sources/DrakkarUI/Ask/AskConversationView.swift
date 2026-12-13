import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// What the Ask panel shows of a conversation: its messages, and how its last answer goes.
struct AskConversationContent: Equatable {
    var sessionID: String
    var agent: AgentKind
    var messages: [AskMessage]
    var answer: AskAnswerState
    /// The file the answer under way reads, from the copy's root.
    var reading: String?
    /// The copy's files and root, which the answers' places in code link in.
    var location: MarkdownLocation
}

/// The messages of a conversation, scrolled as one column: the questions and answers on one page, then the line of
/// an answer under way or what went wrong with it.
///
/// The page is as tall as its text and the column scrolls, not the page; the column stays at its end while the
/// answer grows, unless the user scrolled up.
package final class AskConversationView: FlippedView, MarkdownPreviewOwner {
    /// A place in code of a message was clicked: the reference from the copy's root.
    var onOpen: ((FileReference) -> Void)?
    var onStop: (() -> Void)?
    var onAskAgain: (() -> Void)?
    var onChoose: (() -> Void)?

    private let scroll = ChromeScrollView()
    private let column = FlippedView()
    private let page = MarkdownPreviewView(
        directory: "",
        links: .answerFileLines,
        flush: Theme.Color.surfaceSidebar,
        style: AskPage.css
    ) { _ in nil }
    private let live = AskLiveLine()
    private let failure = GitErrorView(program: AgentKind.defaultAgent.name)
    private let askAgain = ChromeButton("Ask again", style: .link)
    private let notFound = AskNotFoundBox()
    /// Height of the page's text, once the page told it.
    private var pageHeight: CGFloat = 0
    private var shown: AskConversationContent?
    private var html = ""
    /// The text and width the page was last measured at.
    private var measured: (html: String, width: CGFloat)?
    private var measuring: Task<Void, Never>?
    /// Whether the column is to follow the end of the conversation as it grows.
    private var followsEnd = true

    /// How long the page has to load before its height is asked again.
    private static let loadPoll = Duration.milliseconds(30)
    private static let loadPolls = 200

    override init(frame: NSRect) {
        super.init(frame: frame)
        page.owner = self
        page.passScrollUp()
        askAgain.textFont = DesignTokens.Text.small.nsFont
        askAgain.onPress = { [weak self] in self?.onAskAgain?() }
        live.onStop = { [weak self] in self?.onStop?() }
        notFound.onChoose = { [weak self] in self?.onChoose?() }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.tracksContentWidth = true
        scroll.documentView = column
        [page, live, failure, askAgain, notFound].forEach(column.addSubview)
        addSubview(scroll)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrolled),
            name: NSView.boundsDidChangeNotification,
            object: scroll.contentView
        )
        scroll.contentView.postsBoundsChangedNotifications = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `content`; another conversation starts at its end.
    func show(_ content: AskConversationContent) {
        if shown?.sessionID != content.sessionID || shown?.messages.count != content.messages.count {
            followsEnd = true
        }
        let isAnswering = content.answer == .running
        let html = AskPage.html(of: content.messages, answering: isAnswering, location: content.location)
        if html != self.html {
            self.html = html
            page.show(MarkdownPage(html: html, lineCount: 1, isEmpty: false), split: false, line: nil)
            measure()
        }
        live.isHidden = !isAnswering
        live.show(AskPanelText.reading(content.reading))
        switch content.answer {
        case .failed(let reason, let output):
            failure.isHidden = false
            askAgain.isHidden = false
            notFound.isHidden = true
            let lines = output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            failure.show(reason, output: output.isEmpty ? [] : lines)
        case .programNotFound:
            failure.isHidden = true
            askAgain.isHidden = true
            notFound.isHidden = false
            notFound.show(content.agent, choosable: true)
        case .running, .done:
            failure.isHidden = true
            askAgain.isHidden = true
            notFound.isHidden = true
        }
        shown = content
        needsLayout = true
    }

    /// Hides Choose… of a missing program: the copy is on a server, where a program of this Mac does nothing.
    func allowsChoosing(_ allows: Bool) {
        guard let shown, case .programNotFound = shown.answer else { return }
        notFound.show(shown.agent, choosable: allows)
    }

    /// Asks the page for the height of its text; again once that answer is in when the text or width changed since.
    private func measure() {
        guard measuring == nil, bounds.width > 0 else { return }
        measuring = Task { [weak self] in
            guard let self else { return }
            for _ in 0..<Self.loadPolls where !page.isLoaded {
                try? await Task.sleep(for: Self.loadPoll)
                if Task.isCancelled { return }
            }
            // A new width reaches the page with the next layout.
            if page.bounds.width != bounds.width { layoutSubtreeIfNeeded() }
            // The page takes the text and its width on a turn of its own, after the call that gave them.
            try? await Task.sleep(for: Self.loadPoll)
            measured = (html, page.bounds.width)
            // Measured after the fonts: they change where lines wrap. The column scrolls, so the page never does.
            let script = """
                document.documentElement.style.overflow = 'hidden';
                document.body.style.overflow = 'hidden';
                await document.fonts.ready;
                return Math.ceil(document.getElementById('md-root').getBoundingClientRect().bottom);
                """
            let value = await page.evaluate(script, [:]) as? NSNumber
            measuring = nil
            guard !Task.isCancelled else { return }
            if let value, CGFloat(truncating: value) != pageHeight {
                pageHeight = CGFloat(truncating: value)
                needsLayout = true
            }
            // The text or the width changed while the page was asked: ask again.
            if measured?.html != html || measured?.width != bounds.width { measure() }
        }
    }

    override package func setFrameSize(_ newSize: NSSize) {
        let widthChanges = newSize.width != frame.width
        super.setFrameSize(newSize)
        guard widthChanges else { return }
        needsLayout = true
        // Another width wraps the text anew.
        measure()
    }

    @objc private func scrolled() {
        guard !isLaying else { return }
        followsEnd = isAtEnd
    }

    private var isAtEnd: Bool {
        let visible = scroll.contentView.bounds
        return visible.maxY >= column.frame.height - 1
    }

    private var isLaying = false

    override package func layout() {
        super.layout()
        isLaying = true
        defer { isLaying = false }
        scroll.frame = bounds
        let side = AskMetrics.messagesSide
        let width = max(0, bounds.width)
        let inner = max(0, width - side * 2)
        var y = pageHeight
        page.frame = NSRect(x: 0, y: 0, width: width, height: max(1, pageHeight))
        if !live.isHidden {
            y += AskMetrics.liveGap
            live.frame = NSRect(x: side, y: y, width: inner, height: AskMetrics.liveHeight)
            y += AskMetrics.liveHeight
        }
        if !failure.isHidden {
            y += AskMetrics.messageGap
            let height = failure.height(forWidth: inner)
            failure.frame = NSRect(x: side, y: y, width: inner, height: height)
            y += height + AskMetrics.messageGap
            let againWidth = askAgain.intrinsicContentSize.width
            askAgain.frame = NSRect(
                x: side + inner - againWidth,
                y: y,
                width: againWidth,
                height: AskMetrics.liveHeight
            )
            y += AskMetrics.liveHeight
        }
        if !notFound.isHidden {
            y += AskMetrics.messageGap
            let height = notFound.height(forWidth: inner)
            notFound.frame = NSRect(x: side, y: y, width: inner, height: height)
            y += height
        }
        y += AskMetrics.messagesBottom
        // A short conversation stands at the bottom, over the field.
        let height = max(y, bounds.height)
        let shift = height - y
        if shift > 0 {
            for view in column.subviews where !view.isHidden { view.frame.origin.y += shift }
        }
        column.frame = NSRect(x: 0, y: 0, width: width, height: height)
        if followsEnd { column.scroll(NSPoint(x: 0, y: max(0, height - scroll.contentView.bounds.height))) }
    }

    // MARK: - MarkdownPreviewOwner

    func previewScrolled(toLine line: Double) {}

    func previewOpens(_ target: MarkdownLinkTarget) {
        switch target {
        case .fileLine(let reference): onOpen?(reference)
        case .file(let path, _): onOpen?(FileReference(path: path))
        case .external(let url): NSWorkspace.shared.open(url)
        case .anchor, .blocked: break
        }
    }

    func previewWantsFind() {}
    func previewWantsFindNext(backwards: Bool) {}
    func previewWantsSave() {}
    func previewCancelled() {}
}
