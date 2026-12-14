import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Find in files (⇧⌘F): the query and how it matches, where to look, one row per match and a
/// preview of the selected one; centred near the top of the window, without a scrim.
package final class FindInFilesPanel: Surface, NSTextFieldDelegate, NSOpenSavePanelDelegate, OverlayMenu {
    private let store: FilesStore
    private let search: FileSearch
    private let searchIcon = IconView(.search, size: FilesMetrics.panelIcon, color: Theme.Color.textMuted)
    private let field = FindQueryField(font: FilesFonts.findPanelField, placeholder: "Text to find")
    private let matchCase = OptionToggle("Aa", hint: "Match case", fontSize: FilesMetrics.findPanelOptionFont)
    private let words = OptionToggle("W", hint: "Whole words", fontSize: FilesMetrics.findPanelOptionFont)
    private let regex = OptionToggle(
        ".*",
        hint: "Regex: the query is a regular expression",
        fontSize: FilesMetrics.findPanelOptionFont
    )
    private let queryLine = Surface(background: Theme.Color.borderDivider)
    private let scope = SegmentedControl(
        [
            Segment("In project"),
            Segment("Directory"),
        ],
        selectedIndex: 0,
        size: .compact
    )
    private let folderBox = FieldSurface()
    private let folderIcon = ChromeButton(icon: .folder, style: .statusIcon)
    private let folderField = PlainField(font: FilesFonts.pathCaption, placeholder: "folder/")
    private let copyIcon = IconView(.branch, size: FilesMetrics.smallIcon, color: Theme.Color.statusRemote)
    private let copyLabel = TextLabel("", font: FilesFonts.monoSmall, color: Theme.Color.textMuted)
    private let includeExcluded = Checkbox("Include excluded", isOn: false, font: DesignTokens.Text.small.nsFont)
    private let mask = ChromeButton("Files", style: .secondary)
    private let scopeLine = Surface(background: Theme.Color.borderDivider)
    private let results = HitList()
    private let resultsScroll = ChromeScrollView()
    private let resultsLine = Surface(background: Theme.Color.borderDivider)
    private let preview = HitPreview()
    private let empty = SearchEmptyState()
    private let footer = PanelFooter()
    private var selected = 0
    private weak var host: OverlayHost?
    private var loop: ObservationLoop?
    /// The ``FileSearch/appendedCount`` whose added rows the list last lit.
    private var flashedCount: Int
    private var previewTask: Task<Void, Never>?
    /// The hit the preview shows or is reading; typing that leaves it selected reads nothing.
    private var previewedHit: SearchHit?

    init(store: FilesStore) {
        self.store = store
        search = store.search
        flashedCount = store.search.appendedCount
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderControl,
            cornerRadius: DesignTokens.Radius.lg
        )
        field.delegate = self
        folderField.delegate = self
        folderBox.input = folderField
        field.stringValue = search.query.text
        matchCase.isOn = search.query.matchCase
        words.isOn = search.query.wholeWords
        regex.isOn = search.query.isRegex
        for toggle in [matchCase, words, regex] {
            toggle.onToggle = { [weak self] _ in self?.queryChanged() }
        }
        field.toggles = [.matchCase: matchCase, .wholeWords: words, .regex: regex]
        if case .folder(let folder) = search.scope {
            scope.selectedIndex = 1
            folderField.stringValue = folder + "/"
        }
        folderBox.isHidden = scope.selectedIndex == 0
        scope.onChange = { [weak self] index in self?.scopePicked(index) }
        folderIcon.iconSize = FilesMetrics.smallIcon
        folderIcon.toolTip = "Choose folder…"
        folderIcon.onPress = { [weak self] in self?.chooseFolder() }
        includeExcluded.onChange = { [weak self] on in
            self?.search.includesExcluded = on
            self?.queryChanged()
        }
        mask.textFont = DesignTokens.Text.small.nsFont
        mask.textColor = Theme.Color.textPrimary
        mask.toolTip = "File mask: search only files whose names match"
        mask.onPress = { [weak self] in self?.showMasks() }
        resultsScroll.drawsBackground = false
        resultsScroll.hasVerticalScroller = true
        let side = DesignTokens.Space.s6 - borderWidth
        resultsScroll.clipInsets = NSEdgeInsets(top: 0, left: side, bottom: 0, right: side)
        resultsScroll.documentView = results
        results.onPick = { [weak self] index, open in
            self?.select(index)
            if open { self?.openSelected(newTab: false) }
        }
        empty.onWiden = { [weak self] in self?.widen() }
        footer.onClose = { [weak self] in self?.close() }
        [folderIcon, folderField].forEach(folderBox.addSubview)
        [
            searchIcon, field, matchCase, words, regex, queryLine, scope, folderBox, copyIcon, copyLabel,
            includeExcluded, mask, scopeLine,
            resultsScroll, resultsLine, preview, empty, footer,
        ].forEach(addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
        if !search.query.text.isEmpty { search.schedule() }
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
        host.present(
            self,
            scrim: false,
            dismissOnOutsideClick: { [weak self] in self?.close() },
            focus: field,
            isPanel: true
        )
        field.currentEditor()?.selectAll(nil)
    }

    /// Closes the panel and stops its search and preview.
    package func close() {
        previewTask?.cancel()
        search.cancel()
        host?.dismiss(self)
        host = nil
        loop?.cancel()
    }

    private func frameIn(_ host: NSView) -> NSRect {
        typealias Dims = FilesMetrics
        let width = min(Dims.findWidth, host.bounds.width - DesignTokens.Space.s16 * 2)
        let height = Dims.panelHeader + Dims.findScopeRow + Dims.findEmpty + Dims.panelFooter
        return NSRect(x: (host.bounds.width - width) / 2, y: Dims.panelTop, width: width, height: height)
    }

    // MARK: - State

    private func queryChanged() {
        search.query = TextQuery(
            field.stringValue,
            matchCase: matchCase.isOn,
            wholeWords: words.isOn,
            isRegex: regex.isOn
        )
        let folder = folderField.stringValue.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        search.scope = scope.selectedIndex == 1 && !folder.isEmpty ? .folder(folder) : .project
        // Directory with no folder typed yet searches the project, as In project does: nothing observed
        // changes, so the box follows the segment here and not in `render()`.
        folderBox.isHidden = scope.selectedIndex == 0
        selected = 0
        search.schedule()
        needsLayout = true
    }

    // MARK: - Choose folder

    /// The copy the open panel chooses in, while it is shown.
    private var choosingIn: URL?

    /// The folder on this Mac the chooser picks in: the searched copy, or for a server's place this Mac's checkout of
    /// the project, whose folders stand for the server's; `nil` when this Mac has none.
    private var chooserRoot: URL? {
        guard let copy = search.searchedCopy, let project = store.project else { return nil }
        guard project.isServerPlace else { return copy }
        let mac = project.tabStore
        return mac.isServerPlace ? nil : mac.main.path
    }

    /// Opens the folder chooser in the folder typed, else in the nearest folder above it inside the copy; the chosen
    /// folder becomes the scope.
    private func chooseFolder() {
        guard let window, let root = chooserRoot else { return }
        let typed = folderField.stringValue.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let start = typed.isEmpty ? root : root.appending(path: typed, directoryHint: .isDirectory)
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FinderPaths.panelStart(start)
        panel.prompt = "Choose"
        panel.delegate = self
        choosingIn = root
        panel.beginSheetModal(for: window) { [weak self] response in
            let url = panel.url
            Task { @MainActor in
                guard let self else { return }
                self.choosingIn = nil
                guard response == .OK, let url, let folder = Self.folder(url, in: root) else { return }
                self.useFolder(folder)
            }
        }
    }

    private func useFolder(_ folder: String) {
        folderField.stringValue = folder.isEmpty ? "" : folder + "/"
        if folder.isEmpty { scope.selectedIndex = 0 }
        queryChanged()
        focusAtEnd(folder.isEmpty ? field : folderField)
    }

    /// Searches where the segment says and puts the keyboard where the next thing is typed: the folder for
    /// Directory, the query for In project.
    private func scopePicked(_ index: Int) {
        queryChanged()
        focusAtEnd(index == 0 ? field : folderField)
    }

    private func focusAtEnd(_ target: NSTextField) {
        window?.makeFirstResponder(target)
        // Focus selects the whole field; the caret goes after the text instead.
        let end = (target.stringValue as NSString).length
        target.currentEditor()?.selectedRange = NSRange(location: end, length: 0)
    }

    /// The folder `url` names relative to `root`, without a trailing `/`: empty for the root itself, `nil` outside it.
    static func folder(_ url: URL, in root: URL) -> String? {
        let base = root.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let path = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        guard path.count >= base.count, Array(path.prefix(base.count)) == base else { return nil }
        return path.dropFirst(base.count).joined(separator: "/")
    }

    package func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        guard let root = choosingIn else { return true }
        return Self.folder(url, in: root) != nil
    }

    package func panel(_ sender: Any, validate url: URL) throws {
        guard let root = choosingIn, Self.folder(url, in: root) == nil else { return }
        let reason = "Choose a folder inside \(root.lastPathComponent)."
        throw CocoaError(.fileReadNoPermission, userInfo: [NSLocalizedDescriptionKey: reason])
    }

    private func render() {
        field.keymap = store.project?.app?.settings.keymap ?? [:]
        let hits = search.hits
        let copy = search.searchedCopy.map(store.name(of:)) ?? ""
        copyLabel.stringValue = copy
        // A server's folders are not on this Mac: without a checkout here, the folder is only typed.
        let choosable = chooserRoot != nil
        if folderIcon.isHidden == choosable {
            folderIcon.isHidden = !choosable
            needsLayout = true
        }
        let maskText = search.mask ?? "all"
        mask.title = "Files"
        mask.detail = maskText + " ▾"
        // A Directory scope inside an excluded folder searches it with the box ticked.
        let searchesExcluded = search.searchesExcluded
        if includeExcluded.isOn != searchesExcluded { includeExcluded.isOn = searchesExcluded }
        selected = min(selected, max(0, hits.count - 1))
        results.show(hits, selected: selected, query: search.query, otherFilesStart: search.otherFilesStart)
        if search.appendedCount != flashedCount {
            flashedCount = search.appendedCount
            if let start = search.appendedStart { results.flash(from: start) }
        }
        let typed = search.query
        // An emptied field shows the placeholder at once, not the last hits until the search clears them.
        let hasHits = !hits.isEmpty && !typed.text.isEmpty
        resultsScroll.isHidden = !hasHits
        resultsLine.isHidden = !hasHits
        preview.isHidden = !hasHits
        // The results trail the typed query by the pause before a search and the search itself.
        // Until they are its own, the empty state names the text it searched, and nothing is said
        // about the typed text yet.
        let isCurrent = search.searchedQuery == typed
        let searched = search.searchedQuery ?? TextQuery()
        // While a search of the typed text runs without hits, only the middle says so; once hits show, the footer.
        let isBusy = search.isSearching || !isCurrent
        let words = search.pass == .ignored ? "Searching ignored files…" : "Searching…"
        if typed.text.isEmpty {
            empty.isHidden = false
            empty.showHint("Type to search in \(copy)", note: Self.optionsNote)
        } else if hasHits {
            empty.isHidden = true
        } else if isBusy {
            empty.isHidden = false
            empty.showLoading(search.showsLoading ? words : nil)
        } else {
            empty.isHidden = searched.text.isEmpty
            if !empty.isHidden { showEmpty(copy: copy, query: searched) }
        }
        let searchesIgnored = hasHits && isCurrent && search.pass == .ignored
        let count = searchesIgnored ? words : footerCount(hasHits: hasHits, isBusy: isBusy)
        footer.show(
            hints: hasHits
                ? [
                    KeyHint("↑↓", "select"), KeyHint("↵", "open in editor"), KeyHint("⌘↵", "open in new tab"),
                    KeyHint("Esc", "close"),
                ]
                : [KeyHint("Esc", "close")],
            trailing: count,
            failed: !hasHits && isCurrent && !search.isSearching && !typed.text.isEmpty,
            busy: searchesIgnored
        )
        updatePreview()
        needsLayout = true
    }

    /// The footer's count: the hits found, nothing while the typed text is searched without hits, else why none.
    private func footerCount(hasHits: Bool, isBusy: Bool) -> String {
        if search.query.text.isEmpty || (!hasHits && isBusy) { return "" }
        guard hasHits else { return search.problem?.label ?? SearchCounter.none }
        return SearchCounter.summary(
            matches: search.hits.count,
            files: search.fileCount,
            isTruncated: search.isTruncated,
            ignoredFiles: search.ignoredFileCount
        )
    }

    /// The placeholder's note: the query options and their toggles in the header.
    static let optionsNote = "Aa match case · W words · .* regex"

    private func showEmpty(copy: String, query: TextQuery) {
        let folder: String? = if case .folder(let path) = search.scope { path } else { nil }
        let narrowed = folder != nil || search.mask != nil
        let filtered = query.matchCase || query.wholeWords
        var place = (folder.map { "\($0)/ of " } ?? "") + copy
        if let mask = search.mask { place += ", \(mask) files" }
        if let problem = search.problem {
            empty.show(
                lead: "\(problem.label): “",
                query: query.text,
                tail: "”",
                note: problem.explanation(on: .theseFiles)
            )
            return
        }
        let note: String
        if let error = search.error {
            note = error
        } else if narrowed || filtered {
            var parts: [String] = []
            if narrowed {
                parts.append(
                    "to " + (folder.map { "\($0)/" } ?? "the project") + (search.mask.map { " and \($0) files" } ?? "")
                )
            }
            if filtered {
                let flags = [query.matchCase ? "Match case" : nil, query.wholeWords ? "Words" : nil]
                    .compactMap(\.self)
                parts.append((narrowed ? "" : "by ") + flags.joined(separator: " and ") + " on")
            }
            note = "The search is narrowed " + parts.joined(separator: ", ") + "."
        } else if search.searchesExcluded {
            note =
                "Searched every file of \(copy), excluded folders too. "
                + "Your branch and the other workspaces are searched from their own tabs."
        } else {
            note =
                "Searched the files of \(copy), ignored ones too\(Self.skippedFolders(search.excludedFolders)). "
                + "Your branch and the other workspaces are searched from their own tabs."
        }
        let widen: String? = narrowed ? "Search the whole project" : (filtered ? "Turn off Match case and Words" : nil)
        empty.show(
            lead: "No matches for “",
            query: query.text,
            tail: "” in \(place)",
            note: note,
            widen: search.error == nil ? widen : nil,
            icon: .search
        )
    }

    private func widen() {
        if case .folder = search.scope {
            scope.selectedIndex = 0
            search.mask = nil
        } else if search.mask != nil {
            search.mask = nil
        } else {
            matchCase.isOn = false
            words.isOn = false
        }
        queryChanged()
    }

    private func showMasks() {
        guard let window else { return }
        let extensions =
            store.listings[search.searchedCopy ?? store.copyPath]?.files
            .compactMap { path -> String? in
                let ext = (path as NSString).pathExtension
                return ext.isEmpty ? nil : ext
            } ?? []
        var counts: [String: Int] = [:]
        for ext in extensions { counts[ext, default: 0] += 1 }
        let common = counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(6).map(\.key)
        var entries: [MenuEntry] = []
        var all = MenuItem("All files") { [weak self] in self?.setMask(nil) }
        Self.markCurrent(&all, isCurrent: search.mask == nil)
        entries.append(.item(all))
        for ext in common {
            let pattern = "*.\(ext)"
            var item = MenuItem(Self.typeName(ext)) { [weak self] in
                self?.setMask(pattern)
            }
            item.note = pattern
            Self.markCurrent(&item, isCurrent: search.mask == pattern)
            entries.append(.item(item))
        }
        let menu = PopupMenu(entries, width: FilesMetrics.maskMenuWidth)
        menu.show(in: window, anchor: mask.convert(mask.bounds, to: nil), placement: .belowTrailing)
    }

    /// Marks the current choice with a ✓, leaving the fill to the hovered row.
    ///
    /// Other rows get a blank glyph so the titles stay aligned.
    /// What the empty search's note says of the folders it skipped: `; excluded folders like node_modules/ are
    /// skipped`, with the first one in force; nothing when none is.
    private static func skippedFolders(_ excluded: ExcludedFolders) -> String {
        excluded.names(1).first.map { "; excluded folders like \($0)/ are skipped" } ?? ""
    }

    private static func markCurrent(_ item: inout MenuItem, isCurrent: Bool) {
        if isCurrent {
            item.icon = .check
        } else {
            item.glyph = " "
        }
    }

    /// Display names of the file types in the mask menu; unknown extensions are shown in capitals.
    private static let typeNames: [String: String] = [
        "php": "PHP", "md": "Markdown", "js": "JavaScript", "jsx": "JavaScript (JSX)", "ts": "TypeScript",
        "tsx": "TypeScript (TSX)", "py": "Python", "rb": "Ruby", "rs": "Rust", "go": "Go", "swift": "Swift",
        "java": "Java", "kt": "Kotlin", "c": "C", "h": "C header", "cpp": "C++", "cs": "C#", "sh": "Shell",
        "lua": "Lua", "sql": "SQL", "json": "JSON", "yml": "YAML", "yaml": "YAML", "toml": "TOML",
        "html": "HTML", "css": "CSS", "scss": "SCSS", "xml": "XML", "vue": "Vue", "txt": "Text",
        "conf": "Config", "ini": "INI", "lock": "Lock file", "svg": "SVG",
    ]

    private static func typeName(_ ext: String) -> String {
        typeNames[ext.lowercased()] ?? ext.uppercased()
    }

    private func setMask(_ pattern: String?) {
        search.mask = pattern
        queryChanged()
    }

    private func select(_ index: Int) {
        guard search.hits.indices.contains(index) else { return }
        selected = index
        results.show(search.hits, selected: selected, query: search.query, otherFilesStart: search.otherFilesStart)
        results.scrollToVisible(results.rowRect(index))
        updatePreview()
    }

    private func updatePreview() {
        guard search.hits.indices.contains(selected) else { return }
        let hit = search.hits[selected]
        guard hit != previewedHit else { return }
        previewedHit = hit
        previewTask?.cancel()
        let query = search.query
        previewTask = Task { [weak self] in
            guard let self else { return }
            let file = await self.search.preview(of: hit)
            // The lines in sight first, as the file above them colours them; the rest of the file after it shows,
            // for scrolling.
            let reach = FilesMetrics.findPreviewLines
            let near = max(1, hit.line - reach)...(hit.line + reach)
            let colours = await FileSearch.colours(of: file, lines: near, path: hit.path)
            let matches = await FileSearch.matches(in: file, lines: near, query: query)
            guard !Task.isCancelled else { return }
            self.preview.show(hit, file, colours: colours, matches: matches)
            let whole = file.first...(file.first + file.lines.count - 1)
            guard whole != near.clamped(to: whole) else { return }
            let allColours = await FileSearch.colours(of: file, lines: whole, path: hit.path)
            let allMatches = await FileSearch.matches(in: file, lines: whole, query: query)
            guard !Task.isCancelled else { return }
            self.preview.colour(allColours, matches: allMatches)
        }
    }

    private func openSelected(newTab: Bool) {
        guard search.hits.indices.contains(selected) else { return }
        let hit = search.hits[selected]
        close()
        search.open(hit, newTab: newTab)
    }

    // MARK: - Fields

    package func controlTextDidChange(_ notification: Notification) {
        queryChanged()
    }

    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)):
            select(max(0, selected - 1))
        case #selector(NSResponder.moveDown(_:)):
            select(min(search.hits.count - 1, selected + 1))
        case #selector(NSResponder.insertNewline(_:)):
            openSelected(newTab: NSApp.currentEvent?.modifierFlags.contains(.command) == true)
        case #selector(NSResponder.cancelOperation(_:)):
            close()
        default:
            return false
        }
        return true
    }

    override package func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, Int(event.keyCode) == FilesKeyCode.enter {
            openSelected(newTab: true)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: - Layout

    override package func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let header = Dims.panelHeader
        let width = bounds.width
        searchIcon.frame = NSRect(
            x: Dims.panelInset,
            y: (header - Dims.panelIcon) / 2,
            width: Dims.panelIcon,
            height: Dims.panelIcon
        )
        var right = width - DesignTokens.Space.s8 - 1
        for toggle in [regex, words, matchCase] {
            toggle.frame = NSRect(
                x: right - Dims.findOption,
                y: (header - Dims.findOptionHeight) / 2,
                width: Dims.findOption,
                height: Dims.findOptionHeight
            )
            right -= Dims.findOption + DesignTokens.Space.s2
        }
        let fieldX = searchIcon.frame.maxX + DesignTokens.Space.s10
        let fieldHeight = field.fittingSize.height
        field.frame = NSRect(
            x: fieldX,
            y: (header - fieldHeight) / 2,
            width: right - fieldX - DesignTokens.Space.s8,
            height: fieldHeight
        )
        queryLine.frame = NSRect(x: 0, y: header - 1, width: width, height: 1)

        let scopeTop = header
        let row = Dims.findScopeRow
        let scopeSize = scope.fittingSize
        var x = FilesMetrics.panelInset
        scope.frame = NSRect(
            x: x,
            y: scopeTop + (row - scopeSize.height) / 2,
            width: scopeSize.width,
            height: scopeSize.height
        )
        x += scopeSize.width + DesignTokens.Space.s10
        if !folderBox.isHidden {
            let boxWidth = Dims.findFolderWidth
            folderBox.frame = NSRect(
                x: x,
                y: scopeTop + (row - Dims.maskHeight) / 2,
                width: boxWidth,
                height: Dims.maskHeight
            )
            // The button's square reaches a little round the icon, which stays where a plain icon would be.
            let reach = DesignTokens.Space.s2
            let iconSquare = Dims.smallIcon + reach * 2
            folderIcon.frame = NSRect(
                x: DesignTokens.Space.s8 - reach,
                y: (Dims.maskHeight - iconSquare) / 2,
                width: iconSquare,
                height: iconSquare
            )
            let folderHeight = folderField.fittingSize.height
            let fieldX =
                folderIcon.isHidden ? DesignTokens.Space.s10 : folderIcon.frame.maxX - reach + DesignTokens.Space.s6
            folderField.frame = NSRect(
                x: fieldX,
                y: (Dims.maskHeight - folderHeight) / 2,
                width: boxWidth - fieldX - DesignTokens.Space.s4,
                height: folderHeight
            )
            x += boxWidth + DesignTokens.Space.s10
        }
        copyIcon.frame = NSRect(
            x: x,
            y: scopeTop + (row - Dims.smallIcon) / 2,
            width: Dims.smallIcon,
            height: Dims.smallIcon
        )
        x += Dims.smallIcon + DesignTokens.Space.s4 + 1
        place(copyLabel, x: x, top: scopeTop, height: row, width: copyLabel.fittingWidth)
        let maskWidth = mask.intrinsicContentSize.width
        mask.frame = NSRect(
            x: width - DesignTokens.Space.s8 - 1 - maskWidth,
            y: scopeTop + (row - Dims.maskHeight) / 2,
            width: maskWidth,
            height: Dims.maskHeight
        )
        let boxSize = includeExcluded.fittingSize
        includeExcluded.frame = NSRect(
            x: mask.frame.minX - DesignTokens.Space.s12 - boxSize.width,
            y: scopeTop + (row - boxSize.height) / 2,
            width: boxSize.width,
            height: boxSize.height
        )
        scopeLine.frame = NSRect(x: 0, y: scopeTop + row - 1, width: width, height: 1)

        let bodyTop = scopeTop + row
        let footerTop = bounds.height - Dims.panelFooter
        footer.frame = NSRect(x: 0, y: footerTop, width: width, height: Dims.panelFooter)
        empty.frame = NSRect(x: 0, y: bodyTop, width: width, height: footerTop - bodyTop)
        let pad = DesignTokens.Space.s6
        resultsScroll.frame = NSRect(
            x: borderWidth,
            y: bodyTop + pad,
            width: width - borderWidth * 2,
            height: Dims.findList - pad * 2
        )
        results.frame = NSRect(
            x: 0,
            y: 0,
            width: resultsScroll.contentSize.width,
            height: max(results.contentHeight, resultsScroll.contentSize.height)
        )
        resultsLine.frame = NSRect(x: 0, y: bodyTop + Dims.findList - 1, width: width, height: 1)
        preview.frame = NSRect(
            x: 1,
            y: bodyTop + Dims.findList,
            width: width - 2,
            height: footerTop - bodyTop - Dims.findList
        )
    }
}

/// One row per match: the line with the match lit, the file and line number on the right; before the matches in
/// generated and service files, a heading "Other files".
///
/// The rows are drawn, not views: to VoiceOver each is a ``DrawnRowElement``, which a press selects as
/// a click does, Return then opens it; the heading is text, which a click passes by.
final class HitList: FlippedView {
    var onPick: ((Int, Bool) -> Void)?
    private var hits: [SearchHit] = []
    private var selected = 0
    private var query = TextQuery()
    /// The index of the first hit under the heading; `nil` for no heading.
    private var otherFilesStart: Int?

    static let otherFiles = "Other files"
    private static var headingHeight: CGFloat { Metrics.menuHeaderHeight }

    var contentHeight: CGFloat {
        CGFloat(hits.count) * FilesMetrics.panelRow + (otherFilesStart == nil ? 0 : Self.headingHeight)
    }

    func show(_ hits: [SearchHit], selected: Int, query: TextQuery, otherFilesStart: Int? = nil) {
        if hits != self.hits || otherFilesStart != self.otherFilesStart {
            self.hits = hits
            self.otherFilesStart = otherFilesStart
            // Elements of the old hits would name and press other rows now: VoiceOver reads the list again.
            rowElements = nil
            NSAccessibility.post(element: self, notification: .layoutChanged)
            // Rows are coloured when first drawn and kept until the hits change: a broad search
            // finds thousands, and colouring them all at once holds up typing.
            rendered = [:]
            selectedRow = nil
        }
        if selectedRow?.index != selected, hits.indices.contains(selected) {
            let hit = hits[selected]
            selectedRow = SelectedRow(
                index: selected,
                line: Self.line(hit, current: true),
                file: Self.file(hit, isSelected: true)
            )
        }
        if selected != self.selected, let rowElements {
            if rowElements.indices.contains(self.selected) {
                rowElements[self.selected].setAccessibilitySelected(false)
            }
            if rowElements.indices.contains(selected) { rowElements[selected].setAccessibilitySelected(true) }
        }
        self.selected = selected
        self.query = query
        frame.size.height = max(contentHeight, superview?.bounds.height ?? 0)
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    private var rendered: [Int: (line: NSAttributedString, file: NSAttributedString)] = [:]
    /// The rows to VoiceOver, kept while the hits stay the same; `nil` until asked for.
    private var rowElements: [DrawnRowElement]?
    private var selectedRow: SelectedRow?

    /// The selected hit drawn with its match lit as the current one.
    private struct SelectedRow {
        var index: Int
        var line: NSAttributedString
        var file: NSAttributedString
    }

    private static func line(_ hit: SearchHit, current: Bool) -> NSAttributedString {
        HitText.attributed(
            hit.text,
            match: hit.range,
            current: current,
            language: hit.isIgnored ? nil : SyntaxLanguage.forPath(hit.path),
            trimLeading: true,
            isDimmed: hit.isIgnored
        )
    }

    static func file(_ hit: SearchHit, isSelected: Bool) -> NSAttributedString {
        let color =
            hit.isIgnored ? Theme.Color.ignored : isSelected ? Theme.Color.textBody : Theme.Color.textMuted
        return NSAttributedString(
            string: "\((hit.path as NSString).lastPathComponent) \(hit.line)",
            attributes: [.font: FilesFonts.monoSmall, .foregroundColor: color.nsColor]
        )
    }

    /// Lights the rows from `start` to the end a moment, fading out: the matches the ignored files added under the
    /// others, which leaves the rows above where they were.
    func flash(from start: Int) {
        guard hits.indices.contains(start), !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let top = rowRect(start).minY
        let light = RowLight(background: Theme.Color.borderDivider, cornerRadius: DesignTokens.Radius.sm)
        light.frame = NSRect(x: 0, y: top, width: bounds.width, height: rowRect(hits.count - 1).maxY - top)
        addSubview(light)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.flashDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            light.animator().alphaValue = 0
        } completionHandler: {
            Task { @MainActor in light.removeFromSuperview() }
        }
    }

    /// How long the rows the ignored files added stay lit.
    private static let flashDuration: TimeInterval = 0.6

    func rowRect(_ index: Int) -> NSRect {
        let below = otherFilesStart.map { index >= $0 } ?? false
        return NSRect(
            x: 0,
            y: CGFloat(index) * FilesMetrics.panelRow + (below ? Self.headingHeight : 0),
            width: bounds.width,
            height: FilesMetrics.panelRow
        )
    }

    /// The rect of the heading "Other files"; `nil` without one.
    private var headingRect: NSRect? {
        otherFilesStart.map {
            NSRect(x: 0, y: CGFloat($0) * FilesMetrics.panelRow, width: bounds.width, height: Self.headingHeight)
        }
    }

    /// The row at `y`; over the heading, the first row under it when `nearest`, else `nil`.
    private func index(at y: CGFloat, nearest: Bool) -> Int? {
        let row = FilesMetrics.panelRow
        guard let start = otherFilesStart, y >= CGFloat(start) * row else { return Int(max(0, y) / row) }
        let below = y - CGFloat(start) * row - Self.headingHeight
        guard below >= 0 else { return nearest ? start : nil }
        return start + Int(below / row)
    }

    private func row(_ index: Int) -> (line: NSAttributedString, file: NSAttributedString) {
        if let row = rendered[index] { return row }
        let row = (line: Self.line(hits[index], current: false), file: Self.file(hits[index], isSelected: false))
        rendered[index] = row
        return row
    }

    override package func draw(_ dirtyRect: NSRect) {
        let row = FilesMetrics.panelRow
        guard !hits.isEmpty else { return }
        if let heading = headingRect, heading.intersects(dirtyRect) { drawHeading(in: heading) }
        let first = max(0, index(at: dirtyRect.minY, nearest: true) ?? 0)
        let last = min(hits.count - 1, index(at: dirtyRect.maxY, nearest: true) ?? 0)
        guard first <= last else { return }
        for index in first...last {
            let rect = rowRect(index)
            let isSelected = index == selected
            if isSelected {
                Theme.Color.surfaceSelected.nsColor.setFill()
                NSBezierPath(roundedRect: rect, xRadius: DesignTokens.Radius.sm, yRadius: DesignTokens.Radius.sm).fill()
            }
            let chosen = isSelected && selectedRow?.index == index ? selectedRow : nil
            let plain = chosen == nil ? self.row(index) : nil
            let file = chosen?.file ?? plain?.file ?? NSAttributedString()
            let fileSize = file.size()
            var fileX = rect.maxX - DesignTokens.Space.s8 - fileSize.width
            file.draw(at: NSPoint(x: fileX, y: rect.minY + (row - fileSize.height) / 2))
            if hits[index].isIgnored {
                fileX = IgnoredChip.draw(rightEdge: fileX - DesignTokens.Space.s8, midY: rect.midY).minX
            }
            let line = chosen?.line ?? plain?.line ?? NSAttributedString()
            let size = line.size()
            line.draw(
                with: NSRect(
                    x: rect.minX + DesignTokens.Space.s8,
                    y: rect.minY + (row - size.height) / 2,
                    width: max(0, fileX - DesignTokens.Space.s16 - DesignTokens.Space.s8),
                    height: size.height
                ),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
            )
        }
    }

    /// The heading in the style of a menu's: caps, muted.
    private func drawHeading(in rect: NSRect) {
        let style = DesignTokens.Text.labelCaps
        let text = NSAttributedString(
            string: Self.otherFiles.uppercased(),
            attributes: [.font: style.nsFont, .foregroundColor: Theme.Color.textMuted.nsColor, .kern: style.kern]
        )
        let size = text.size()
        text.draw(at: NSPoint(x: rect.minX + DesignTokens.Space.s8, y: rect.midY - size.height / 2))
    }

    override package func resetCursorRects() {
        addPointingHand(over: NSRect(x: 0, y: 0, width: bounds.width, height: contentHeight))
    }

    override package func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let index = index(at: point.y, nearest: false), hits.indices.contains(index) {
            onPick?(index, event.clickCount > 1)
        }
    }

    override package func isAccessibilityElement() -> Bool { true }

    override package func accessibilityRole() -> NSAccessibility.Role? { .list }

    override package func accessibilityLabel() -> String? { "Matches" }

    override package func accessibilityChildren() -> [Any]? {
        if let rowElements { return withHeading(rowElements) }
        // Made once per list of hits, when VoiceOver first asks: a broad search finds thousands.
        let made = hits.indices.map { index in
            let id = hits[index].id
            return DrawnRowElement(
                label: Self.spokenName(of: hits[index]),
                frame: rowRect(index),
                parent: self,
                isSelected: index == selected
            ) { [weak self] in self?.pick(id) ?? false }
        }
        rowElements = made
        return withHeading(made)
    }

    /// The rows with the heading "Other files" as text before the first row under it.
    private func withHeading(_ rows: [DrawnRowElement]) -> [Any] {
        guard let start = otherFilesStart, let rect = headingRect, start <= rows.count else { return rows }
        let heading = NSAccessibilityElement()
        heading.setAccessibilityRole(.staticText)
        heading.setAccessibilityLabel(Self.otherFiles)
        heading.setAccessibilityParent(self)
        heading.setAccessibilityFrameInParentSpace(rect)
        var children: [Any] = rows
        children.insert(heading, at: start)
        return children
    }

    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard let rowElements else { return }
        for (index, element) in rowElements.enumerated() { element.setAccessibilityFrameInParentSpace(rowRect(index)) }
    }

    /// Selects the match `id` as a click does; false when the hits no longer hold it.
    private func pick(_ id: SearchHit.ID) -> Bool {
        guard let index = hits.firstIndex(where: { $0.id == id }) else { return false }
        onPick?(index, false)
        return true
    }

    /// The file, the line number and the line, as VoiceOver reads a row: `src/cart.py:3 · fee = 5`.
    static func spokenName(of hit: SearchHit) -> String {
        "\(hit.path):\(hit.line) · \(hit.text.trimmingCharacters(in: .whitespaces))"
    }
}

/// Coloured code text with search matches lit.
enum HitText {
    /// UTF-16 units of a line drawn at most: a row or a preview line shows far fewer, and a minified line of a
    /// megabyte took a parse and a layout of its own each time it came into sight.
    static let drawnLength = 2000

    /// The start of `text` that can be seen, cut between whole characters.
    static func clipped(_ text: String) -> String {
        let string = text as NSString
        guard string.length > drawnLength else { return text }
        let end = string.rangeOfComposedCharacterSequence(at: drawnLength).location
        return string.substring(to: end)
    }

    static func attributed(
        _ text: String,
        match: NSRange?,
        current: Bool,
        language: SyntaxLanguage?,
        tokens: [SyntaxToken]? = nil,
        trimLeading: Bool,
        others: [NSRange] = [],
        isDimmed: Bool = false
    ) -> NSAttributedString {
        var text = text
        var match = match
        var others = others
        if trimLeading {
            let lead = text.prefix { $0 == " " || $0 == "\t" }.utf16.count
            text = String(text.dropFirst(text.prefix { $0 == " " || $0 == "\t" }.count))
            match = match.map { NSRange(location: max(0, $0.location - lead), length: $0.length) }
            others = others.map { NSRange(location: max(0, $0.location - lead), length: $0.length) }
        }
        text = clipped(text)
        let result = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: FilesFonts.codeSmall,
                .foregroundColor: (isDimmed ? Theme.Color.textMuted : Theme.Color.textTerminal).nsColor,
            ]
        )
        let length = result.length
        // Without the file's colours the line is coloured on its own, as a piece cut out of the file.
        if let tokens = tokens ?? language.map({ SyntaxHighlighter.tokens(inFragment: text, language: $0) }) {
            for token in tokens where token.range.upperBound <= length {
                let range = NSRange(location: token.range.lowerBound, length: token.range.count)
                SyntaxAttributes.add(token, to: result, range: range)
            }
        }
        // A match only gets a fill: the text on it keeps its syntax (or muted) colour.
        for range in others where NSMaxRange(range) <= length {
            result.addAttribute(.backgroundColor, value: Theme.Color.searchMatch.nsColor, range: range)
        }
        if let match, NSMaxRange(match) <= length {
            let fill = current ? Theme.Color.searchMatchCurrent : Theme.Color.searchMatch
            result.addAttribute(.backgroundColor, value: fill.nsColor, range: match)
        }
        return result
    }
}

/// The light over the rows the ignored files added: a click goes through to the row under it.
private final class RowLight: Surface {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The empty results area of a search panel: "No matches for “…” in …" with what narrowed the search and
/// a way to widen it, the regex problem with what to do about it, what to type while the field is empty, or a
/// spinner and `Searching…` while a search runs without hits.
package final class SearchEmptyState: FlippedView {
    var onWiden: (() -> Void)?
    private let icon = IconView(.search, size: Metrics.emptyStateIcon, color: Theme.Color.borderControl)
    private let title = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textPrimary).wraps()
    private let note = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let widen = ChromeButton("", style: .link)
    private let spinner = SpinnerView(
        diameter: FilesMetrics.findLoadingSpinner,
        line: FilesMetrics.spinnerLine,
        arc: Theme.Color.textMuted
    )
    private let loading = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textMuted)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.Color.surfaceTerminal.nsColor.cgColor
        title.alignment = .center
        note.alignment = .center
        widen.textFont = DesignTokens.Text.small.nsFont
        widen.onPress = { [weak self] in self?.onWiden?() }
        spinner.isHidden = true
        loading.isHidden = true
        icon.isHidden = true
        [icon, title, note, widen, spinner, loading].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the title, with the query in code type between `lead` and `tail`, and the note under it, none
    /// when `text` is empty; `icon` over the title, as on the empty Inbox.
    func show(
        lead: String,
        query: String,
        tail: String,
        note text: String,
        widen label: String? = nil,
        icon shown: Icon? = nil
    ) {
        let line = Self.titleLine(lead: lead, query: query, tail: tail, color: Theme.Color.textPrimary)
        show(line, note: text, noteColor: Theme.Color.textMuted, widen: label)
        if let shown { icon.icon = shown }
        icon.isHidden = shown == nil
    }

    /// Shows what to type while the field is empty, dimmer than a result: `text` as a hint, `note` under it.
    func showHint(_ text: String, note: String = "") {
        let line = Self.titleLine(lead: text, query: "", tail: "", color: Theme.Color.textMuted)
        show(line, note: note, noteColor: Theme.Color.textFaint, widen: nil)
    }

    /// Shows a spinner and `text`, such as `Searching…`, on one line in the middle; nothing at all for `nil`, as in
    /// the first moments of a search.
    func showLoading(_ text: String?) {
        show(NSAttributedString(), note: "", noteColor: Theme.Color.textMuted, widen: nil)
        loading.stringValue = text ?? ""
        loading.isHidden = text == nil
        spinner.isHidden = text == nil
        spinner.isSpinning = text != nil
    }

    private func show(_ line: NSAttributedString, note text: String, noteColor: RGBA, widen label: String?) {
        icon.isHidden = true
        spinner.isHidden = true
        spinner.isSpinning = false
        loading.isHidden = true
        title.attributedStringValue = line
        note.stringValue = text
        note.color = noteColor
        note.isHidden = text.isEmpty
        widen.title = label ?? ""
        widen.isHidden = label == nil
        needsLayout = true
    }

    /// The title: the query in code type between `lead` and `tail`, centred, all in `color`.
    private static func titleLine(lead: String, query: String, tail: String, color: RGBA) -> NSAttributedString {
        let font = DesignTokens.Text.body.nsFont
        // An attributed string carries its own paragraph style, so the label's `alignment` is ignored.
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        let line = NSMutableAttributedString()
        for (text, pieceFont) in [(lead, font), (query, FilesFonts.findPanelField), (tail, font)] {
            line.append(
                NSAttributedString(
                    string: text,
                    attributes: [.font: pieceFont, .foregroundColor: color.nsColor, .paragraphStyle: paragraph]
                )
            )
        }
        return line
    }

    override package func layout() {
        super.layout()
        let width = min(FilesMetrics.findEmptyTextWidth, bounds.width - DesignTokens.Space.s24 * 2)
        let noteHeight = note.isHidden ? 0 : note.fittingHeight(width: width)
        let titleLine = DesignTokens.Text.body.lineHeight + DesignTokens.Space.s2
        let titleHeight = max(titleLine, title.fittingHeight(width: width))
        let linkHeight: CGFloat = widen.isHidden ? 0 : DesignTokens.Text.small.lineHeight + DesignTokens.Space.s4
        let iconHeight = icon.isHidden ? 0 : Metrics.emptyStateIcon + Metrics.emptyStateIconGap
        let total =
            iconHeight + titleHeight + (note.isHidden ? 0 : DesignTokens.Space.s6 + noteHeight)
            + (widen.isHidden ? 0 : DesignTokens.Space.s6 + linkHeight)
        var y = ((bounds.height - total) / 2).rounded()
        let side = Metrics.emptyStateIcon
        icon.frame = NSRect(x: ((bounds.width - side) / 2).rounded(), y: y, width: side, height: side)
        y += iconHeight
        title.frame = NSRect(x: (bounds.width - width) / 2, y: y, width: width, height: titleHeight)
        y += titleHeight
        if !note.isHidden {
            y += DesignTokens.Space.s6
            note.frame = NSRect(x: (bounds.width - width) / 2, y: y, width: width, height: noteHeight)
            y += noteHeight
        }
        y += DesignTokens.Space.s6
        let linkWidth = widen.intrinsicContentSize.width
        widen.frame = NSRect(x: (bounds.width - linkWidth) / 2, y: y, width: linkWidth, height: linkHeight)
        let spinnerSide = FilesMetrics.findLoadingSpinner
        let wordsWidth = loading.fittingWidth
        let left = (bounds.width - spinnerSide - FilesMetrics.findLoadingGap - wordsWidth) / 2
        spinner.frame = NSRect(
            x: left,
            y: (bounds.height - spinnerSide) / 2,
            width: spinnerSide,
            height: spinnerSide
        )
        place(loading, x: left + spinnerSide + FilesMetrics.findLoadingGap, height: bounds.height, width: wordsWidth)
    }
}
