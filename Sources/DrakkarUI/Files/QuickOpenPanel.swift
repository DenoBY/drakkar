import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Open file (⇧⌘O): a fuzzy list of files and folders, near the top of the window.
///
/// ↵ opens the file in a file tab, on the line a pasted `path:77` names, or shows the folder in the Files tree;
/// ⌥↵ opens a changed file in Review for its copy; ⇥ switches between this tab's copy and all copies; ⇧⌘O again
/// ticks or clears Include excluded. A query ending with `/` lists folders only. Files and folders git ignores are
/// listed anyway, last, in the ignored colour.
package final class QuickOpenPanel: Surface, NSTextFieldDelegate, OverlayMenu {
    private let store: FilesStore
    private weak var project: ProjectStore?
    private weak var actions: (any FilesActions)?
    private let searchIcon = IconView(.search, size: FilesMetrics.panelIcon, color: Theme.Color.textMuted)
    private let field = PlainField(
        font: DesignTokens.Text.bodyLarge.nsFont,
        placeholder: "File name or path"
    )
    private let includeExcluded: Checkbox
    private let scope = SegmentedControl(
        [
            Segment("This tab's copy"),
            Segment("All copies", hint: "Also your branch and the other workspaces, where a file differs"),
        ],
        selectedIndex: 1,
        size: .small
    )
    private let list = QuickList()
    private let listScroll = ChromeScrollView()
    private let empty = SearchEmptyState()
    private let footer = PanelFooter()
    private let headerLine = Surface(background: Theme.Color.borderDivider)
    private let search = QuickOpenSearch()
    private var matches: [QuickOpenMatch] = []
    private var selected = 0
    private weak var host: OverlayHost?
    private var loop: ObservationLoop?
    private var resultsLoop: ObservationLoop?
    /// Return pressed before the newest query was ranked: open once it is.
    private var pendingOpen: Task<Void, Never>?

    init(store: FilesStore, project: ProjectStore, actions: any FilesActions) {
        self.store = store
        self.project = project
        self.actions = actions
        includeExcluded = Checkbox(
            "Include excluded",
            isOn: store.quickOpenIncludesExcluded,
            font: DesignTokens.Text.small.nsFont
        )
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        field.delegate = self
        scope.onChange = { [weak self] _ in self?.requestMatches() }
        let names = store.excludedFolders.names(4)
        let excluded =
            names.isEmpty ? "No folders are excluded" : "Also excluded folders: " + names.joined(separator: ", ")
        includeExcluded.toolTip = openFileKeys.map { "\(excluded). \($0) again flips it" } ?? excluded
        includeExcluded.onChange = { [weak self] on in self?.setIncludesExcluded(on) }
        // The ignored files were read with the box as it was then: read again with excluded folders.
        if store.quickOpenIncludesExcluded { store.loadIgnoredFiles(in: store.active?.copy ?? store.copyPath) }
        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        let side = DesignTokens.Space.s6 - borderWidth
        listScroll.clipInsets = NSEdgeInsets(top: 0, left: side, bottom: 0, right: side)
        listScroll.documentView = list
        list.onPick = { [weak self] index in
            self?.selected = index
            self?.openSelected(inReview: false)
        }
        footer.onClose = { [weak self] in self?.close() }
        empty.isHidden = true
        [searchIcon, field, includeExcluded, scope, headerLine, listScroll, empty, footer].forEach(addSubview)
        store.loadAllCopies()
        // Ranks again when a copy's files arrive; the results come back to `showMatches`.
        loop = ObservationLoop { [weak self] in self?.requestMatches() }
        resultsLoop = ObservationLoop { [weak self] in self?.showMatches() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(in window: NSWindow) {
        guard let host = OverlayHost.of(window) else { return }
        host.dismissMenus()
        self.host = host
        frame = frameIn(host)
        host.present(self, scrim: false, dismissOnOutsideClick: { [weak self] in self?.close() }, focus: field)
    }

    /// Closes the panel and stops its search.
    package func close() {
        host?.dismiss(self)
        host = nil
        loop?.cancel()
        resultsLoop?.cancel()
        search.cancel()
        pendingOpen?.cancel()
    }

    private func frameIn(_ host: NSView) -> NSRect {
        typealias Dims = FilesMetrics
        let width = min(Dims.quickWidth, host.bounds.width - DesignTokens.Space.s16 * 2)
        let rows = CGFloat(min(max(matches.count, 1), Dims.quickVisibleRows))
        let height = Dims.panelHeader + DesignTokens.Space.s6 * 2 + rows * Dims.panelRow + Dims.panelFooter
        return NSRect(x: (host.bounds.width - width) / 2, y: Dims.panelTop, width: width, height: height)
    }

    // MARK: - Matching

    private var activeCopy: URL {
        store.active?.copy ?? store.copyPath
    }

    /// Starts ranking for the field's text; a ranking still running for older text stops.
    private func requestMatches() {
        let active = activeCopy
        let listing = store.listings[active]
        let current = QuickOpenCandidate.Copy(
            root: active,
            name: store.name(of: active),
            files: listing?.files ?? [],
            marks: listing?.marks ?? [:],
            ignoredFiles: store.ignoredFiles[active] ?? [],
            ignored: store.quickOpenIgnored(in: active),
            includesExcluded: store.quickOpenIncludesExcluded,
            roots: store.nestedRoots(of: active),
            excluded: store.excludedFolders
        )
        let others: [QuickOpenCandidate.Copy] =
            scope.selectedIndex == 0
            ? []
            : store.copies.map(\.path).filter { $0 != active }.compactMap { copy in
                guard let other = store.listings[copy] else { return nil }
                return QuickOpenCandidate.Copy(
                    root: copy,
                    name: store.name(of: copy),
                    files: [],
                    marks: other.marks,
                    includesExcluded: store.quickOpenIncludesExcluded,
                    roots: store.nestedRoots(of: copy),
                    excluded: store.excludedFolders
                )
            }
        search.search(field.stringValue, active: current, others: others, limit: 200)
    }

    private func showMatches() {
        matches = search.matches
        let active = activeCopy
        selected = min(selected, max(0, matches.count - 1))
        list.show(matches, selected: selected, activeCopy: active)
        updatePlaceholder()
        let copies = Set(matches.map(\.candidate.copy)).count
        let place =
            scope.selectedIndex == 0
            ? "in \(store.name(of: active))" : "in " + plural(copies, "copy", "copies")
        footer.show(hints: hints, trailing: QuickOpen.count(of: matches, place: place))
        if let host { frame = frameIn(host) }
        needsLayout = true
    }

    /// Says what to type while the field is empty and there is no file to list.
    ///
    /// No files yet, or their listing still loading. Typed text with no match keeps the empty list.
    private func updatePlaceholder() {
        let typed = !field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
        empty.isHidden = typed || !matches.isEmpty
        if !empty.isHidden { empty.showHint("Type a file name or path") }
    }

    private var hints: [KeyHint] {
        let folder = matches.indices.contains(selected) && matches[selected].candidate.isFolder
        var hints = [KeyHint("↵", folder ? "show in Files" : "open")]
        if matches.indices.contains(selected), matches[selected].candidate.mark?.isChange == true, store.isRepository {
            hints.append(KeyHint("⌥↵", "open in review"))
        }
        hints.append(KeyHint("⇥", "scope"))
        if let openFileKeys { hints.append(KeyHint(openFileKeys, "include excluded")) }
        hints.append(KeyHint("Esc", "close"))
        return hints
    }

    /// The Open file shortcut, ⇧⌘O unless the keymap changed it: pressed here, it flips Include excluded.
    private var openFileKeys: String? {
        Keymap.keys(ofCommand: "openFile", in: project?.windowApp?.settings.keymap ?? [:])
    }

    private func setIncludesExcluded(_ on: Bool) {
        if includeExcluded.isOn != on { includeExcluded.isOn = on }
        store.setQuickOpenIncludesExcluded(on, in: activeCopy)
        requestMatches()
    }

    override package func performKeyEquivalent(with event: NSEvent) -> Bool {
        if Keymap.command("openFile", isPressedBy: event, in: project?.windowApp?.settings.keymap ?? [:]) {
            setIncludesExcluded(!includeExcluded.isOn)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func move(by offset: Int) {
        guard !matches.isEmpty else { return }
        selected = (selected + offset + matches.count) % matches.count
        list.show(matches, selected: selected, activeCopy: activeCopy)
        footer.show(hints: hints, trailing: footer.trailing)
        list.scrollToVisible(list.rowRect(selected))
    }

    private func openSelected(inReview: Bool) {
        guard search.isSettled else {
            pendingOpen?.cancel()
            pendingOpen = Task { [weak self] in
                await self?.search.settle()
                // Re-check after await: Esc may have closed the panel meanwhile.
                guard let self, !Task.isCancelled, self.host != nil, self.search.isSettled else { return }
                self.openSelected(inReview: inReview)
            }
            return
        }
        guard matches.indices.contains(selected) else { return }
        let candidate = matches[selected].candidate
        close()
        if candidate.isFolder {
            store.revealFolder(candidate.path, in: candidate.copy)
            return
        }
        if inReview, candidate.mark?.isChange == true, let project {
            actions?.review(project, candidate.copy, file: candidate.path)
            return
        }
        store.open(candidate.path, in: candidate.copy, at: QuickOpenQuery(field.stringValue).place)
    }

    // MARK: - Field

    package func controlTextDidChange(_ notification: Notification) {
        selected = 0
        // Ranking an empty list again changes nothing the results loop sees.
        updatePlaceholder()
        requestMatches()
    }

    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)):
            move(by: -1)
        case #selector(NSResponder.moveDown(_:)):
            move(by: 1)
        case #selector(NSResponder.insertNewline(_:)):
            openSelected(inReview: NSApp.currentEvent?.modifierFlags.contains(.option) == true)
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            openSelected(inReview: true)
        case #selector(NSResponder.insertTab(_:)):
            scope.selectedIndex = scope.selectedIndex == 0 ? 1 : 0
            requestMatches()
        case #selector(NSResponder.cancelOperation(_:)):
            close()
        default:
            return false
        }
        return true
    }

    override package func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let header = Dims.panelHeader
        searchIcon.frame = NSRect(
            x: Dims.panelInset,
            y: (header - Dims.panelIcon) / 2,
            width: Dims.panelIcon,
            height: Dims.panelIcon
        )
        let scopeSize = scope.fittingSize
        scope.frame = NSRect(
            x: bounds.width - DesignTokens.Space.s8 - 1 - scopeSize.width,
            y: (header - scopeSize.height) / 2,
            width: scopeSize.width,
            height: scopeSize.height
        )
        let boxSize = includeExcluded.fittingSize
        includeExcluded.frame = NSRect(
            x: scope.frame.minX - DesignTokens.Space.s10 - boxSize.width,
            y: (header - boxSize.height) / 2,
            width: boxSize.width,
            height: boxSize.height
        )
        let fieldX = searchIcon.frame.maxX + DesignTokens.Space.s10
        let fieldHeight = field.fittingSize.height
        field.frame = NSRect(
            x: fieldX,
            y: (header - fieldHeight) / 2,
            width: includeExcluded.frame.minX - fieldX - DesignTokens.Space.s10,
            height: fieldHeight
        )
        headerLine.frame = NSRect(x: 0, y: header - 1, width: bounds.width, height: 1)
        let listTop = header + DesignTokens.Space.s6
        let listHeight = bounds.height - listTop - DesignTokens.Space.s6 - Dims.panelFooter
        listScroll.frame = NSRect(
            x: borderWidth,
            y: listTop,
            width: bounds.width - borderWidth * 2,
            height: listHeight
        )
        list.frame = NSRect(
            x: 0,
            y: 0,
            width: listScroll.contentSize.width,
            height: max(list.contentHeight, listHeight)
        )
        footer.frame = NSRect(x: 0, y: bounds.height - Dims.panelFooter, width: bounds.width, height: Dims.panelFooter)
        empty.frame = NSRect(x: 0, y: header, width: bounds.width, height: footer.frame.minY - header)
    }
}

/// The rows of Open file, drawn: icon, name with the matched letters, the folder it is in, copy.
final class QuickList: FlippedView {
    var onPick: ((Int) -> Void)?
    private var matches: [QuickOpenMatch] = []
    private var selected = 0
    private var activeCopy: URL?

    var contentHeight: CGFloat { CGFloat(matches.count) * FilesMetrics.panelRow }

    func show(_ matches: [QuickOpenMatch], selected: Int, activeCopy: URL) {
        self.matches = matches
        self.selected = selected
        self.activeCopy = activeCopy
        frame.size.height = max(contentHeight, superview?.bounds.height ?? 0)
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    func rowRect(_ index: Int) -> NSRect {
        NSRect(x: 0, y: CGFloat(index) * FilesMetrics.panelRow, width: bounds.width, height: FilesMetrics.panelRow)
    }

    override package func draw(_ dirtyRect: NSRect) {
        let row = FilesMetrics.panelRow
        for (index, match) in matches.enumerated() {
            let rect = rowRect(index)
            guard rect.intersects(dirtyRect) else { continue }
            let isSelected = index == selected
            if isSelected {
                Theme.Color.surfaceSelected.nsColor.setFill()
                NSBezierPath(roundedRect: rect, xRadius: DesignTokens.Radius.sm, yRadius: DesignTokens.Radius.sm).fill()
            }
            var x = DesignTokens.Space.s8
            let candidate = match.candidate
            let slot = FileIcon.slot
            FileIcon.draw(
                candidate.isFolder ? .folder : FileIconContent(fileName: candidate.name),
                in: NSRect(x: x, y: rect.minY + (row - slot) / 2, width: slot, height: slot),
                outlineColor: Theme.Color.textMuted
            )
            x += slot + DesignTokens.Space.s8
            let name = Self.name(candidate, matches: match.nameMatches, isSelected: isSelected)
            let nameSize = name.size()
            name.draw(at: NSPoint(x: x, y: rect.minY + (row - nameSize.height) / 2))
            x += nameSize.width + DesignTokens.Space.s8
            var right = rect.maxX - DesignTokens.Space.s8
            if candidate.copy != activeCopy {
                let copy = NSAttributedString(
                    string: candidate.copyName,
                    attributes: [
                        .font: FilesFonts.monoSmall,
                        .foregroundColor: (isSelected ? Theme.Color.textPrimary : Theme.Color.textBody).nsColor,
                    ]
                )
                let size = copy.size()
                copy.draw(at: NSPoint(x: right - size.width, y: rect.minY + (row - size.height) / 2))
                right -= size.width + DesignTokens.Space.s4 + 1
                let branch = FilesMetrics.pickerIcon - 1
                Icon.branch.draw(
                    in: NSRect(x: right - branch, y: rect.minY + (row - branch) / 2, width: branch, height: branch),
                    color: Theme.Color.statusRemote.nsColor,
                    lineWidth: Icon.branch.strokeWidth
                )
                right -= branch + DesignTokens.Space.s8
            }
            if candidate.mark == .ignored {
                let chip = IgnoredChip.draw(rightEdge: right, midY: rect.midY)
                right = chip.minX - DesignTokens.Space.s8
            }
            let folder = NSAttributedString(
                string: candidate.folder,
                attributes: [
                    .font: FilesFonts.monoSmall,
                    .foregroundColor: (isSelected ? Theme.Color.textBody : Theme.Color.textMuted).nsColor,
                ]
            )
            let folderSize = folder.size()
            folder.draw(
                with: NSRect(
                    x: x,
                    y: rect.minY + (row - folderSize.height) / 2,
                    width: max(0, right - x),
                    height: folderSize.height
                ),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
            )
        }
    }

    static func name(_ candidate: QuickOpenCandidate, matches: [Int], isSelected: Bool) -> NSAttributedString {
        let color: RGBA =
            switch candidate.mark {
            case .modified: Theme.Color.statusWorking
            case .added: Theme.Color.statusDone
            case .untracked, .conflicted: Theme.Color.statusError
            case .ignored: Theme.Color.ignored
            case .deleted: Theme.Color.textMuted
            case nil: isSelected ? Theme.Color.textPrimary : Theme.Color.textBody
            }
        let text = NSMutableAttributedString(
            string: candidate.name,
            attributes: [.font: DesignTokens.Text.body.nsFont, .foregroundColor: color.nsColor]
        )
        let length = text.length
        for offset in matches where offset < length {
            text.addAttributes(
                [.backgroundColor: Theme.Color.searchMatch.nsColor, .font: FilesFonts.matchedLetters],
                range: NSRange(location: offset, length: 1)
            )
        }
        return text
    }

    override package func resetCursorRects() {
        addPointingHand(over: NSRect(x: 0, y: 0, width: bounds.width, height: contentHeight))
    }

    override package func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = Int(point.y / FilesMetrics.panelRow)
        if matches.indices.contains(index) { onPick?(index) }
    }
}

/// The footer of a panel: its key hint line, then a count on the right.
///
/// It reads `↵ open · ⇥ scope · Esc close … 6 files in 3 copies`. A click on `Esc close` closes the panel.
package final class PanelFooter: Surface {
    var onClose: (() -> Void)?
    private(set) var trailing = ""
    private let hints = KeyHintLine()
    private let count = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)
    private let spinner = SpinnerView(
        diameter: FilesMetrics.footerSpinner,
        line: FilesMetrics.spinnerLine,
        arc: Theme.Color.textMuted
    )

    init() {
        super.init()
        dividers = [.top]
        count.alignment = .right
        spinner.isHidden = true
        [hints, spinner, count].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the hints and the trailing count; `failed` paints the count red, as `No matches`, and `busy` puts a
    /// spinner before it, as `Searching ignored files…`.
    func show(hints: [KeyHint], trailing: String, failed: Bool = false, busy: Bool = false) {
        self.trailing = trailing
        spinner.isHidden = !busy
        spinner.isSpinning = busy
        count.color = failed ? Theme.Color.statusError : Theme.Color.textMuted
        self.hints.show(hints)
        count.stringValue = trailing
        needsLayout = true
        window?.invalidateCursorRects(for: self)
    }

    override package func layout() {
        super.layout()
        let padding = FilesMetrics.panelInset
        let countWidth = count.fittingWidth
        place(count, x: bounds.width - padding - countWidth, height: bounds.height, width: countWidth)
        let side = FilesMetrics.footerSpinner
        let spinnerX = count.frame.minX - FilesMetrics.footerSpinnerGap - side
        spinner.frame = NSRect(x: spinnerX, y: (bounds.height - side) / 2, width: side, height: side)
        let trailingWidth = countWidth + (spinner.isHidden ? 0 : side + FilesMetrics.footerSpinnerGap)
        let hintsWidth = max(0, bounds.width - padding * 2 - trailingWidth)
        hints.frame = NSRect(x: padding, y: 0, width: hintsWidth, height: bounds.height)
    }

    /// Esc close, the only hint that is also a button, in the footer's coordinates.
    private var closeHintRect: NSRect? {
        hints.span(of: "Esc").map { hints.convert($0, to: self) }
    }

    override package func resetCursorRects() {
        if let closeHintRect { addPointingHand(over: closeHintRect) }
    }

    override package func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let closeHintRect, closeHintRect.contains(point) { onClose?() }
    }
}

/// The `ignored` mark after a result from a file git ignores, in Open file and Find in files.
enum IgnoredChip {
    private static var text: NSAttributedString {
        NSAttributedString(
            string: "ignored",
            attributes: [
                .font: DesignTokens.Text.monoTiny.nsFont,
                .foregroundColor: Theme.Color.textMuted.nsColor,
            ]
        )
    }

    /// Draws the chip ending at `rightEdge`, centred on `midY`.
    ///
    /// - Returns: Where it was drawn.
    @discardableResult
    static func draw(rightEdge: CGFloat, midY: CGFloat) -> NSRect {
        let label = text
        let size = label.size()
        let padding = FilesMetrics.ignoredChipPadding
        let height = FilesMetrics.ignoredChipHeight
        let rect = NSRect(
            x: rightEdge - size.width - padding * 2,
            y: midY - height / 2,
            width: size.width + padding * 2,
            height: height
        )
        let radius = FilesMetrics.ignoredChipRadius
        let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        Theme.Color.borderControl.nsColor.setStroke()
        border.lineWidth = Metrics.borderWidth
        border.stroke()
        label.draw(at: NSPoint(x: rect.minX + padding, y: midY - size.height / 2))
        return rect
    }
}
