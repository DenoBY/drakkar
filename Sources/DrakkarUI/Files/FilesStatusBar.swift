import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The status bar while a file tab is in front: the copy, the file with its changes and save state, then the caret,
/// language, format, the language server and the corner of background activities on the right.
///
/// In a narrow window the items give way in the order of ``StatusBarFit``; the corner never does.
package final class FilesStatusBar: Surface {
    private let store: FilesStore
    private let project: ProjectStore
    private let copy = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)
    private let path = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)
    private let stat = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)
    private let save = SaveStatus()
    private let caret = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)
    private let language = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)
    private let format = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)
    private let server = ServerStatus()
    /// What the bar says of a file shown other than as text: its size or page, type and bytes.
    private let info = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)
    /// A CSV file's table in Split and Preview: its rows and columns, the rows the filter leaves.
    private let tableSize = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)
    /// The table's malformed rows; a click goes to the next one in the code.
    private let malformed = StatusPress(icon: .warning, color: Theme.Color.statusWaiting)
    /// The table's delimiter; a click picks another.
    private let delimiter = StatusPress(icon: nil, color: Theme.Color.textMuted)
    /// The whole path of the active file; the label may show it cut.
    private var fullPath = ""
    /// False for a file shown other than as text: no caret, language or format.
    private var showsTextFields = true
    /// False for a file that cannot be edited: an image, a PDF, a binary file.
    private var showsSave = true
    private var loop: ObservationLoop?
    /// The server of the place while it does not answer.
    private let offline: () -> OfflineMachine?
    /// The background activities, last on the right.
    private let tasks: ActivityCorner?

    init(store: FilesStore, project: ProjectStore, offline: @escaping () -> OfflineMachine? = { nil }) {
        self.store = store
        self.project = project
        self.offline = offline
        tasks = project.app.map { ActivityCorner(center: $0.activities) }
        super.init(background: Theme.Color.surfaceTitlebar)
        dividers = [.top]
        server.onPress = { [weak self] in self?.explainServer() }
        malformed.onPress = { [weak self] in
            guard let self, let document = self.store.active else { return }
            self.store.goToNextMalformedRow(in: document)
        }
        delimiter.onPress = { [weak self] in self?.showDelimiterMenu() }
        [copy, path, stat, save, caret, language, format, server, info, tableSize, malformed, delimiter]
            .forEach(addSubview)
        if let tasks { addSubview(tasks) }
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // The bar shows only while a file tab is in front: a server installed meanwhile (Install in terminal) is
    // looked for again when Files is shown (⇧⌘E) or its window comes to the front.
    override package func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        guard let newWindow else { return }
        // Selector-based observers are dropped automatically when the view goes away.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(recheckServers),
            name: NSWindow.didBecomeKeyNotification,
            object: newWindow
        )
    }

    override package func viewDidUnhide() {
        super.viewDidUnhide()
        recheckServers()
    }

    @objc private func recheckServers() {
        guard window != nil, !isHiddenOrHasHiddenAncestor else { return }
        store.recheckMissingServers()
    }

    private func render() {
        let font = FilesFonts.monoSmall
        let name = NSMutableAttributedString(
            string: "⎇ ",
            attributes: [.font: font, .foregroundColor: Theme.Color.statusRemote.nsColor]
        )
        let copyPath = store.active?.copy ?? store.copyPath
        name.append(
            NSAttributedString(
                string: store.name(of: copyPath),
                attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
            )
        )
        copy.attributedStringValue = name
        // The title bar shows the main checkout's branch; the bar adds only a different copy.
        copy.isHidden = store.name(of: copyPath) == project.mainName
        let document = store.active
        let shows = document != nil
        [path, save, caret, language, format].forEach { $0.isHidden = !shows }
        info.isHidden = true
        showsTextFields = shows
        showsSave = shows
        if let document {
            fullPath = document.path
            path.toolTip = document.url.path(percentEncoded: false)
            showChanges(document.changes)
            save.show(SaveIndicator(document))
            let position = "Ln \(document.caret.line + 1), Col \(document.caret.column + 1)"
            caret.stringValue =
                document.selectionLength > 0 ? position + " (\(document.selectionLength) chars)" : position
            // A preview has no caret.
            caret.isHidden = store.markdownMode(of: document) == .preview
            language.stringValue =
                document.language?.displayName ?? TableFile.languageName(of: document.path)
                ?? (document.isMarkdown ? "Markdown" : "Plain text")
            format.stringValue = document.format.summary
            server.show(document.languageStatus, project: project.project.name, offline: offline() != nil)
            showInfo(of: document)
            showTable(of: document)
        } else {
            fullPath = ""
            stat.isHidden = true
            [tableSize, malformed, delimiter].forEach { $0.isHidden = true }
            server.show(.none, project: project.project.name, offline: false)
        }
        needsLayout = true
    }

    /// For a file shown other than as text, the size or page, type and bytes in place of the caret,
    /// language and format; one that cannot be edited has no save state either.
    private func showInfo(of document: EditorDocument) {
        let type = UnreadableText.typeName(of: document.path)
        let text: String
        switch document.content {
        case .picture:
            text = StatusFileInfo.text(facts: document.viewerFacts, type: type, bytes: document.fileSize)
            showsSave = false
        case .unreadable:
            // Text in another encoding or too large has no type to name without an extension.
            let named = type ?? (document.isBinary ? "Binary" : nil)
            text = StatusFileInfo.text(facts: nil, type: named, bytes: document.fileSize)
            showsSave = false
        case .text where document.isSVG && store.markdownMode(of: document) == .preview:
            // The picture of the text as typed: saved or not, the bytes are the buffer's.
            text = StatusFileInfo.text(facts: document.viewerFacts, type: type, bytes: document.buffer.utf8.count)
        case .loading where document.pictureKind?.isViewOnly == true:
            showsTextFields = false
            showsSave = false
            return
        case .text, .loading:
            return
        }
        showsTextFields = false
        info.stringValue = text
        info.isHidden = false
    }

    /// For a CSV file in Split or Preview: the size of its table, its malformed rows and its delimiter.
    private func showTable(of document: EditorDocument) {
        let facts = store.markdownMode(of: document) == .editor ? nil : document.tableFacts
        [tableSize, malformed, delimiter].forEach { $0.isHidden = facts == nil }
        guard let facts else { return }
        tableSize.stringValue = TableSize.text(facts)
        malformed.isHidden = facts.malformedRows.isEmpty
        if !facts.malformedRows.isEmpty {
            malformed.text = "\(TableSize.count(facts.malformedRows.count, "row")) malformed"
            let next = facts.malformedLines[document.nextMalformed % facts.malformedLines.count]
            malformed.toolTip = TableSize.malformedHint(facts.malformedRows, nextLine: next)
        }
        delimiter.text = facts.delimiter.name
        delimiter.toolTip =
            facts.isDetected ? "Delimiter, found from the first lines · click to change" : "Delimiter · click to change"
    }

    /// DELIMITER over the delimiter in the bar: the four with a tick at the one shown, and Detect again.
    private func showDelimiterMenu() {
        guard let document = store.active, let facts = document.tableFacts, let window else { return }
        var entries: [MenuEntry] = [.header("DELIMITER")]
        for choice in CSVDelimiter.allCases {
            var item = MenuItem(choice.name, key: choice.glyph) { [store] in
                store.setTableDelimiter(choice, for: document)
            }
            item.tick = choice == facts.delimiter
            entries.append(.item(item))
        }
        var again = MenuItem("Detect again") { [store] in store.setTableDelimiter(nil, for: document) }
        again.tick = false
        again.isEnabled = !facts.isDetected
        entries += [.divider, .item(again)]
        let menu = PopupMenu(entries, width: FilesMetrics.sendMenuWidth)
        delimiter.isOpen = true
        let anchor = delimiter.convert(delimiter.bounds, to: nil)
        menu.show(
            in: window,
            anchor: anchor,
            placement: .aboveLeading,
            onClose: { [weak self] in self?.delimiter.isOpen = false }
        )
    }

    /// `+8 −1` in green and red, `+42 new` for a file git does not know, nothing without changes.
    private func showChanges(_ changes: FileChangeSummary?) {
        guard let changes, changes.additions + changes.deletions > 0 || changes.isNew else {
            stat.isHidden = true
            return
        }
        let font = FilesFonts.monoSmall
        let line = NSMutableAttributedString(
            string: "+\(changes.additions)",
            attributes: [.font: font, .foregroundColor: Theme.Color.statusDone.nsColor]
        )
        let rest = changes.isNew ? " new" : " −\(changes.deletions)"
        let color = changes.isNew ? Theme.Color.textMuted : Theme.Color.statusError
        line.append(NSAttributedString(string: rest, attributes: [.font: font, .foregroundColor: color.nsColor]))
        stat.attributedStringValue = line
        // The bar leaves out the word that says what the numbers count.
        stat.toolTip =
            changes.isNew
            ? "+\(changes.additions) new: the file is not in git yet"
            : "+\(changes.additions) −\(changes.deletions) \(changes.against)"
        stat.isHidden = false
    }

    /// Tells why the language server does not run, a reply to the click on it: the command that installs a
    /// missing one, or why it stopped; a server the pool stopped starts again.
    private func explainServer() {
        guard let document = store.active else { return }
        let server: LanguageServerNotice
        switch document.languageStatus {
        case .notInstalled(let name, let message):
            server = .notInstalled(name: name, message: message)
        case .failed(let name, let reason):
            server = .stopped(name: name, reason: reason)
        case .stoppedByPool, .crashedRepeatedly, .off:
            Task { [store] in await store.startServer(of: document) }
            return
        default:
            return
        }
        NoticeStack.of(window)?.post(.languageServer(server), category: nil, from: project.noticeSource)
    }

    override package func layout() {
        super.layout()
        let height = bounds.height
        let padding = FilesMetrics.panelInset
        // Labels carry 2 points of inset on each side; the gap between their texts is `statusGap`.
        let gap = FilesMetrics.statusGap - DesignTokens.Space.s4
        let start = padding
        let font = FilesFonts.monoSmall
        let measure = { (text: String) in ceil((text as NSString).size(withAttributes: [.font: font]).width) + 4 }
        let shows = !path.isHidden
        let text = shows && showsTextFields
        let saves = shows && showsSave
        if !text { caret.isHidden = true }
        save.isHidden = !saves
        // The corner keeps its place in the narrowest bar; the rest share what is left of it.
        let barRight = bounds.width - padding
        let tasksStart = tasks?.place(atRight: barRight, height: height) ?? barRight
        let tasksRoom = tasksStart < barRight ? barRight - tasksStart + FilesMetrics.statusGap : 0
        let widths = StatusBarWidths(
            available: bounds.width - start - padding - tasksRoom,
            gap: gap,
            copy: copy.isHidden ? 0 : copy.fittingWidth,
            copyMinimum: copy.isHidden ? 0 : measure("⎇ …"),
            stat: stat.isHidden ? 0 : stat.fittingWidth,
            saveDot: saves ? save.dotWidth : 0,
            saveWord: saves ? save.wordWidth : 0,
            saveWordFolds: save.indicator.foldsToDot,
            caret: caret.isHidden ? 0 : caret.fittingWidth,
            language: text ? language.fittingWidth : 0,
            format: text ? format.fittingWidth : 0,
            server: server.isHidden ? 0 : server.fullWidth,
            serverDot: server.dotWidth,
            info: info.isHidden ? 0 : info.fittingWidth,
            table: (tableSize.isHidden ? 0 : tableSize.fittingWidth + gap)
                + [malformed, delimiter].filter { !$0.isHidden }.map { $0.fittingWidth + gap }.reduce(0, +)
        )
        let fit = StatusBarFit.fit(widths, path: shows ? fullPath : "", measure: measure)
        if path.stringValue != fit.path { path.stringValue = fit.path }
        save.showsWord = fit.showsSaveWord
        server.showsName = fit.showsServerName
        format.isHidden = !text || !fit.showsFormat
        language.isHidden = !text || !fit.showsLanguage
        language.toolTip = fit.showsFormat ? nil : format.stringValue

        // A label's frame reaches half its inset past its text.
        var right = tasksRoom > 0 ? tasksStart - FilesMetrics.statusGap + DesignTokens.Space.s2 : barRight
        if !server.isHidden {
            let width = server.fittingWidth
            server.frame = NSRect(x: right - width, y: 0, width: width, height: height)
            right -= width + gap
        }
        let rightItems: [NSView] = [info, format, language, delimiter, caret, tableSize, malformed]
        for item in rightItems where !item.isHidden {
            let width = (item as? TextLabel)?.fittingWidth ?? (item as? StatusPress)?.fittingWidth ?? 0
            if let label = item as? TextLabel {
                place(label, x: right - width, height: height, width: width)
            } else {
                item.frame = NSRect(x: right - width, y: 0, width: width, height: height)
            }
            right -= width + gap
        }
        var x = start
        if !copy.isHidden {
            place(copy, x: x, height: height, width: fit.copyWidth)
            x += fit.copyWidth + gap
        }
        if shows {
            let statWidth = stat.isHidden ? 0 : stat.fittingWidth + gap
            // Narrower than every step of the fit, the file name gives way with a "…" rather than
            // run under Ln, Col.
            let room = right - x - gap - statWidth - (save.isHidden ? 0 : save.fittingWidth)
            let pathWidth = max(0, min(measure(fit.path), room))
            place(path, x: x, height: height, width: pathWidth)
            x += pathWidth + gap
            if !stat.isHidden {
                place(stat, x: x, height: height, width: stat.fittingWidth)
                x += statWidth
            }
            // The dot has no text inset: it starts where the text of a label would.
            save.frame = NSRect(x: x + DesignTokens.Space.s2, y: 0, width: save.fittingWidth, height: height)
        }
    }
}

/// `● Saved` after the file's changes: the dot always, the word while there is room.
private final class SaveStatus: FlippedView {
    private(set) var indicator = SaveIndicator.saved
    var showsWord = true {
        didSet {
            word.isHidden = !showsWord
            needsLayout = true
        }
    }
    private let dot = StatusDotView(.done, diameter: Metrics.dotMedium)
    private let word = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)

    override init(frame: NSRect) {
        super.init(frame: frame)
        [dot, word].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ indicator: SaveIndicator) {
        self.indicator = indicator
        dot.style = indicator.dot
        word.stringValue = indicator.word
        word.color = indicator.color
        // With only the dot left, the tooltip still names the state.
        toolTip = indicator.toolTip
        needsLayout = true
    }

    var dotWidth: CGFloat { Metrics.dotMedium }

    /// The word with the space between it and the dot, less the label's trailing inset.
    var wordWidth: CGFloat {
        DesignTokens.Space.s6 + word.fittingWidth - DesignTokens.Space.s4
    }

    var fittingWidth: CGFloat {
        dotWidth + (showsWord ? wordWidth : 0)
    }

    override package func layout() {
        super.layout()
        let size = Metrics.dotMedium
        dot.frame = NSRect(x: 0, y: ((bounds.height - size) / 2).rounded(), width: size, height: size)
        // The label's leading inset is part of the space after the dot.
        place(word, x: size + DesignTokens.Space.s6 - DesignTokens.Space.s2, height: bounds.height)
    }
}

/// `● pyright` in the status bar; a click explains a missing or crashed server, starts one the
/// pool stopped, or allows the project's servers when they are off.
///
/// In a narrow window only the dot stays and the name moves into the tooltip.
private final class ServerStatus: FlippedView {
    var onPress: (() -> Void)?
    var showsName = true {
        didSet {
            guard showsName != oldValue else { return }
            label.isHidden = !showsName
            updateToolTip()
            needsLayout = true
        }
    }
    private let dot = TextLabel("●", font: FilesFonts.monoSmall, color: Theme.Color.statusDone)
    private let label = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)
    private var hint = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        [dot, label].forEach(addSubview)
        showsPointingHand = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `status`; `project` is the name the tooltip of a server not allowed yet gives.
    ///
    /// On a machine that does not answer, a server that ran says only that: `pyright · no connection`.
    func show(_ status: LanguageStatus, project: String, offline: Bool) {
        isHidden = false
        label.color = Theme.Color.textMuted
        if offline, let name = status.runningServerName {
            dot.color = Theme.Color.textMuted
            label.stringValue = "\(name) · no connection"
            hint = label.stringValue
            updateToolTip()
            needsLayout = true
            return
        }
        switch status {
        case .none:
            isHidden = true
        case .starting(let name):
            dot.color = Theme.Color.textFaint
            label.stringValue = "\(name) · starting"
            hint = "The language server is starting"
        case .indexing(let name):
            dot.color = Theme.Color.statusWorking
            label.stringValue = "\(name) · indexing"
            hint = "Completion and go to definition work once indexing ends"
        case .ready(let name):
            dot.color = Theme.Color.statusDone
            label.stringValue = name
            hint = "Language server: completion ⌃Space, go to definition ⌘-click"
        case .notInstalled(let name, let message):
            dot.color = Theme.Color.statusWaiting
            label.stringValue = "\(name) not installed"
            hint = message + " · click for the command"
        case .failed(let name, let reason):
            dot.color = Theme.Color.statusError
            label.stringValue = "\(name) stopped"
            hint = reason
        case .stoppedByPool(let name):
            dot.color = Theme.Color.textFaint
            label.stringValue = "\(name) · stopped"
            hint = "Stopped to save memory: at most \(FilesStore.maximumServers) servers run. Click to start."
        case .crashedRepeatedly(let name, let reason):
            dot.color = Theme.Color.statusError
            label.color = Theme.Color.statusError
            label.stringValue = "\(name) crashed \(FilesStore.crashLimit) times · Click to restart"
            hint = reason + " · click to start it again"
        case .off(let name):
            dot.color = Theme.Color.textFaint
            label.stringValue = "\(name) · off"
            hint = "Not started for \(project): it can run code from this folder. Click to start."
        }
        updateToolTip()
        needsLayout = true
    }

    private func updateToolTip() {
        toolTip = showsName ? hint : "\(label.stringValue): \(hint)"
    }

    var dotWidth: CGFloat { dot.fittingWidth }

    var fullWidth: CGFloat { dot.fittingWidth + label.fittingWidth }

    var fittingWidth: CGFloat {
        showsName ? fullWidth : dotWidth
    }

    override package func layout() {
        super.layout()
        let width = dot.fittingWidth
        place(dot, x: 0, height: bounds.height, width: width)
        place(label, x: width, height: bounds.height, width: label.fittingWidth)
    }

    override package func mouseDown(with event: NSEvent) {
        onPress?()
    }
}

/// An item of the status bar that acts on a click: an optional icon and a word, brighter under the pointer.
private final class StatusPress: PressControl {
    var text = "" {
        didSet {
            label.stringValue = text
            setAccessibilityLabel(text)
            needsLayout = true
        }
    }
    /// True while the item's menu is open: the word stays bright.
    var isOpen = false {
        didSet { paint() }
    }
    private let label = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)
    private let icon: IconView?
    private let color: RGBA

    init(icon: Icon?, color: RGBA) {
        self.icon = icon.map { IconView($0, size: FilesMetrics.smallIcon, color: color) }
        self.color = color
        super.init(frame: .zero)
        if let icon = self.icon { addSubview(icon) }
        addSubview(label)
        paint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Clicks on the word and the icon are the item's.
    override func hitTest(_ point: NSPoint) -> NSView? {
        !isHidden && frame.contains(point) ? self : nil
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        paint()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        paint()
    }

    /// The word bright while hovered or open; a warning keeps its own colour.
    private func paint() {
        let isLit = hovering || isOpen
        label.color =
            color != Theme.Color.textMuted
            ? color : isOpen ? Theme.Color.textPrimary : isLit ? Theme.Color.textBody : color
    }

    var fittingWidth: CGFloat {
        (icon == nil
            ? 0 : DesignTokens.Space.s2 + FilesMetrics.smallIcon + DesignTokens.Space.s4 - DesignTokens.Space.s2)
            + label.fittingWidth
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        if let icon {
            let size = FilesMetrics.smallIcon
            icon.frame = NSRect(
                x: DesignTokens.Space.s2,
                y: ((bounds.height - size) / 2).rounded(),
                width: size,
                height: size
            )
            // The label's own inset is part of the gap after the icon.
            x = DesignTokens.Space.s2 + size + DesignTokens.Space.s4 - DesignTokens.Space.s2
        }
        place(label, x: x, height: bounds.height, width: label.fittingWidth)
    }
}
