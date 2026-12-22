import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The content of the file tab in front, under the project's tab strip: the agent's or the failed save's banner, the
/// question whether the project's language servers may start, the find bar while finding, and the editor.
///
/// One view serves every file tab of the project; the Workspaces area shows it while a file tab is in front. No bar
/// stands over the code: the path, the changes and the save state live in the status bar.
final class FilesWorkArea: FlippedView {
    /// Pause in typing in the file before the open find bar searches it again: each search reads
    /// the whole text.
    static let findAfterEditDelay = Duration.milliseconds(150)

    let store: FilesStore
    private weak var project: ProjectStore?
    private weak var actions: (any FilesActions)?
    /// Writes the copies of servers' videos the players play.
    private let videoCopies: any VideoCopies
    private let banner = ConflictBanner()
    private let failedBanner = SaveFailedBanner()
    /// Over the editor while the place's server does not answer: read-only, Reconnect.
    private let offlineStrip = OfflineStrip()
    /// The place's server while it does not answer.
    private var offline: OfflineMachine?
    private let conflictBar = ConflictFileBar()
    private let permissionBar = ServerPermissionBar()
    let findBar = FindBar()
    private let unreadable = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textMuted)
    private var panes: [UUID: EditorPane] = [:]
    private var viewers: [UUID: PictureViewer] = [:]
    private var players: [UUID: VideoViewer] = [:]
    private var spreadsheets: [UUID: SpreadsheetViewer] = [:]
    private var shown: NSView?
    private var deleteDialog: DialogView?
    /// Rename… or New file… on screen and the form it shows.
    private var nameDialog: (form: FileNameForm, dialog: DialogView)?
    /// Merge… open over the window on a file with conflict markers.
    private var conflictMerge: DialogView?
    /// Merge… open over the window on a file changed on disk under unsaved edits (Show difference).
    private var diskMergeDialog: OpenDiskMerge?
    private var matchTask: Task<Void, Never>?
    /// The search the find bar's matches come from.
    private var matched: FindSearch?
    /// Matches of the find bar in a Markdown preview: the one in focus and how many.
    private var previewMatch: (current: Int?, total: Int) = (nil, 0)
    private var loop: ObservationLoop?

    init(store: FilesStore, project: ProjectStore, actions: any FilesActions, videoCopies: any VideoCopies) {
        self.store = store
        self.project = project
        self.actions = actions
        self.videoCopies = videoCopies
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.Color.surfaceTerminal.nsColor.cgColor
        unreadable.alignment = .center
        offlineStrip.isHidden = true
        offlineStrip.onReconnect = { [weak self] in
            guard let self, let offline = self.offline else { return }
            self.actions?.reconnect(offline.name)
        }
        [offlineStrip, banner, failedBanner, conflictBar, permissionBar, findBar, unreadable].forEach(addSubview)
        wireBars()
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            store.start()
        } else {
            closeDiskMerge()
        }
    }

    private func wireBars() {
        failedBanner.onTryAgain = { [weak self] in
            guard let self, let active = self.store.active else { return }
            Task { await self.store.save(active) }
        }
        banner.onShowDifference = { [weak self] in
            self?.openDiskMerge()
        }
        banner.onTakeTheirs = { [weak self] in
            guard let self, let active = self.store.active else { return }
            self.store.takeDiskVersion(active)
        }
        banner.onClose = { [weak self] in
            guard let self, let active = self.store.active else { return }
            self.store.closeWithoutSaving(active)
        }
        banner.onKeepMine = { [weak self] in
            guard let self, let active = self.store.active else { return }
            Task { await self.store.keepMyVersion(active) }
        }
        conflictBar.onMerge = { [weak self] in self?.openConflictMerge() }
        permissionBar.onStart = { [weak self] in self?.project?.allowLanguageServers() }
        permissionBar.onNotNow = { [weak self] in self?.project?.postponeLanguageServers() }
        findBar.onChange = { [weak self] in self?.updateMatches(moveToNearest: true) }
        findBar.onMove = { [weak self] backwards in self?.paneWantsFindNext(backwards: backwards) }
        findBar.onClose = { [weak self] in self?.closeFindBar() }
        findBar.onReplace = { [weak self] all in self?.replace(all: all) }
    }

    /// Opens Merge… on the active file with conflict markers; Apply resolves it.
    private func openConflictMerge() {
        guard conflictMerge == nil, let active = store.active else { return }
        let store = store
        Task { [weak self] in
            guard let merge = await store.openConflictMerge(active) else { return }
            // Re-check after await: another Merge… may have opened, another tab come forward, or the area left its
            // window.
            guard let self, self.conflictMerge == nil, store.active === active, let window = self.window else { return }
            self.conflictMerge = MergeEditor.show(
                MergeEditorInput(merge),
                in: window,
                onApply: { [weak self] text in
                    self?.conflictMerge = nil
                    Task { await store.applyConflictMerge(merge, text: text) }
                },
                onCancel: { [weak self] in self?.conflictMerge = nil }
            )
        }
    }

    /// Opens Merge… on the active file and the version on disk; Apply puts the result in the tab and writes it.
    private func openDiskMerge() {
        guard diskMergeDialog == nil, let window, let active = store.active, let merge = store.openDiskMerge(active)
        else { return }
        let store = store
        let dialog = MergeEditor.show(
            MergeEditorInput(merge, path: active.path),
            in: window,
            onApply: { [weak self] text in
                self?.diskMergeDialog = nil
                Task { await store.applyDiskMerge(active, merge, text: text) }
            },
            onCancel: { [weak self] in
                self?.diskMergeDialog = nil
                store.cancelDiskMerge(active)
            }
        )
        diskMergeDialog = OpenDiskMerge(dialog: dialog, document: active, merge: merge)
    }

    /// Closes Merge… on the version on disk once its tab is gone or the store closed it: the tab keeps its banner,
    /// and no Apply comes to a tab that is not waiting for it.
    private func closeStaleDiskMerge() {
        guard let open = diskMergeDialog else { return }
        let isOpen = store.tabs.contains { $0 === open.document } && open.document.diskMerge == open.merge
        if !isOpen { closeDiskMerge() }
    }

    private func closeDiskMerge() {
        guard let open = diskMergeDialog else { return }
        diskMergeDialog = nil
        open.dialog.close()
        store.cancelDiskMerge(open.document)
    }

    // MARK: - Render

    /// The shortcuts Settings › Keymap gives Replace and the find options, where they show.
    private func showKeys() {
        let keymap = project?.windowApp?.settings.keymap ?? [:]
        findBar.replaceKeys = Keymap.keys(ofCommand: "replaceInFile", in: keymap)
        findBar.keymap = keymap
    }

    private func render() {
        dropViews(keeping: Set(store.tabs.map(\.id)))
        closeStaleDiskMerge()
        let active = store.active
        showKeys()
        // Merge… over the window answers the banner while it is open.
        let isMerging = active?.diskMerge != nil
        banner.isHidden = active?.conflict == nil || isMerging
        if let active, let conflict = active.conflict, !isMerging { banner.show(conflict) }
        // The agent's banner decides first; a failed write waits behind it.
        if let active, active.conflict == nil, !isMerging, case .failed(let reason) = active.saveState {
            failedBanner.show(name: active.name, reason: reason)
            failedBanner.isHidden = false
        } else {
            failedBanner.isHidden = true
        }
        renderConflictBars(active)
        permissionBar.isHidden = active == nil || !store.languages.asksToStartServers
        if !permissionBar.isHidden, let project { permissionBar.show(project: project.project.name) }
        findBar.isHidden =
            !findBar.isOpen || active == nil || active?.content != .text || showsPreviewOnly(active)
        let view = contentView(for: active)
        // After the editor of the tab is made: it opens read-only too.
        showOffline(project.flatMap { actions?.offline($0) }, active: active)
        let switched = shown !== view
        if switched {
            shown?.isHidden = true
            shown = view
        }
        view?.isHidden = false
        if let active { show(active, inViewer: view) }
        if switched, let keyView = Self.keyView(of: view) { focusEditor(keyView) }
        if switched, findBar.isOpen {
            // The bar stays open over another tab: its matches are found there and go from the others.
            for pane in panes.values where pane !== activePane { clearFind(in: pane) }
            updateMatches(moveToNearest: false)
        }
        if let words = active.flatMap(words(of:)) { unreadable.stringValue = words }
        unreadable.isHidden = view !== unreadable
        presentDeleteDialog()
        presentNameDialog()
        needsLayout = true
    }

    /// The strip over the editor while the place's server does not answer, every editor read-only meanwhile.
    private func showOffline(_ machine: OfflineMachine?, active: EditorDocument?) {
        offline = machine
        offlineStrip.isHidden = machine == nil || active == nil
        for pane in panes.values where pane.codeView.isEditable != (machine == nil) {
            pane.codeView.isEditable = machine == nil
        }
        guard let machine, let active else { return }
        offlineStrip.show(
            lead: "Read-only: no connection to \(machine.name) since \(machine.since).",
            rest: active.isDirty ? "Your unsaved edit stays here and is saved when \(machine.name) is back." : ""
        )
    }

    /// True for an SVG shown as its picture alone, where ⌘F moves to Split, and a table alone, where ⌘F filters its
    /// rows: the find bar has no text there.
    private func showsPreviewOnly(_ document: EditorDocument?) -> Bool {
        guard let document, document.isSVG || document.isTable else { return false }
        return store.markdownMode(of: document) == .preview
    }

    /// Gives the file to its viewer, player or workbook viewer, when `view` is one.
    private func show(_ document: EditorDocument, inViewer view: NSView?) {
        switch view {
        case let viewer as PictureViewer: show(document, in: viewer)
        case let player as VideoViewer: show(document, in: player)
        case let spreadsheet as SpreadsheetViewer: show(document, in: spreadsheet)
        default: break
        }
    }

    /// Gives the viewer the bytes of the file, once read; the viewer decodes each read once.
    private func show(_ document: EditorDocument, in viewer: PictureViewer) {
        guard document.content == .picture, let picture = document.picture else { return }
        viewer.show(picture, name: document.name)
    }

    /// Gives the player the video, from its file or its bytes, or the words for a format macOS does not play.
    private func show(_ document: EditorDocument, in player: VideoViewer) {
        switch document.content {
        case .viewer(.unplayableVideo):
            player.showUnplayable(name: document.name)
        case .viewer(.video):
            let source: VideoViewer.Source = document.picture.map { .bytes($0.data) } ?? .file(document.url)
            player.show(source, version: document.videoVersion, name: document.name)
        default:
            break
        }
    }

    /// Gives the workbook's viewer the bytes of the file, once read; the viewer reads each read once.
    private func show(_ document: EditorDocument, in spreadsheet: SpreadsheetViewer) {
        guard document.content == .viewer(.spreadsheet), let picture = document.picture else { return }
        spreadsheet.show(picture, name: document.name)
    }

    /// Removes the editors, picture viewers, players and workbook viewers of closed tabs.
    private func dropViews(keeping alive: Set<UUID>) {
        for (id, pane) in panes where !alive.contains(id) {
            pane.removeFromSuperview()
            panes[id] = nil
        }
        for (id, viewer) in viewers where !alive.contains(id) {
            viewer.removeFromSuperview()
            viewers[id] = nil
        }
        for id in players.keys where !alive.contains(id) { dropPlayer(of: id) }
        for id in spreadsheets.keys where !alive.contains(id) { dropSpreadsheet(of: id) }
    }

    /// Removes the viewer of a workbook, with its sheets' filters and sorts.
    private func dropSpreadsheet(of id: UUID) {
        spreadsheets.removeValue(forKey: id)?.removeFromSuperview()
    }

    /// Stops the player of a tab and removes it, with the copy of a server's video.
    private func dropPlayer(of id: UUID) {
        guard let player = players.removeValue(forKey: id) else { return }
        player.close()
        player.removeFromSuperview()
    }

    /// The bar over a file with conflict markers while a merge or rebase is stopped; Merge… on the version on disk
    /// goes first.
    private func renderConflictBars(_ active: EditorDocument?) {
        let operation = active.flatMap(store.conflictOperation(of:))
        if let active, let operation, active.content == .text, active.diskMerge == nil, !active.conflictStarts.isEmpty {
            conflictBar.show(operation, conflicts: active.conflictStarts.count)
            conflictBar.isHidden = false
        } else {
            conflictBar.isHidden = true
        }
    }

    /// The view that takes the keyboard as `view` is shown: the code, the picture or the player.
    private static func keyView(of view: NSView?) -> NSView? {
        switch view {
        case let pane as EditorPane: pane.keyView
        case let viewer as PictureViewer: viewer.keyView
        case let player as VideoViewer: player.keyView
        case let spreadsheet as SpreadsheetViewer: spreadsheet.keyView
        default: nil
        }
    }

    /// Puts the keyboard into a tab just shown, its code or its picture, unless the tree or a panel has
    /// the focus: a click in the tree keeps the keyboard there.
    private func focusEditor(_ keyView: NSView) {
        guard let window, !Self.keepsKeyboard(window.firstResponder) else { return }
        window.makeFirstResponder(keyView)
    }

    /// True while `responder` should keep the keyboard over a tab just shown: the tree, or a field of
    /// Open file or Find in files.
    ///
    /// The tab shows a pass after the store opened it; ⇧⌘F pressed meanwhile must keep its field.
    static func keepsKeyboard(_ responder: NSResponder?) -> Bool {
        guard let view = responder as? NSView else { return false }
        if view is NSTableView { return true }
        return sequence(first: view, next: \.superview).contains { $0 is any KeyboardPanel }
    }

    /// Puts the keyboard into the file in front as its tab comes in front, unless the tree or a panel has it.
    func takeKeyboard() {
        guard let window, !Self.keepsKeyboard(window.firstResponder) else { return }
        focusActiveEditor()
    }

    /// Puts the keyboard into the active tab, its code or its picture; a tab not shown yet takes it when
    /// it appears, since the tree no longer holds the keyboard.
    func focusActiveEditor() {
        guard let window else { return }
        if let pane = activePane, shown === pane {
            window.makeFirstResponder(pane.keyView)
        } else if let viewer = shown as? PictureViewer {
            window.makeFirstResponder(viewer.keyView)
        } else if let player = shown as? VideoViewer {
            window.makeFirstResponder(player.keyView)
        } else if let spreadsheet = shown as? SpreadsheetViewer {
            window.makeFirstResponder(spreadsheet.keyView)
        } else {
            window.makeFirstResponder(nil)
        }
    }

    /// The words shown in place of the file: why it cannot be shown; none over a workbook, or over a video while it
    /// loads; `nil` for a file the editor or a viewer shows.
    private func words(of document: EditorDocument) -> String? {
        switch document.content {
        case .unreadable(let message): message
        case .viewer: ""
        case .loading where document.viewerKind != nil: ""
        case .loading, .text, .picture: nil
        }
    }

    private func contentView(for document: EditorDocument?) -> NSView? {
        guard let document else { return nil }
        switch document.content {
        case .loading:
            if let kind = document.pictureKind, kind.isViewOnly { return viewer(for: document, kind: kind) }
            if document.viewerKind != nil { return unreadable }
            return pane(for: document)
        case .unreadable:
            // A video gone from disk is not played on; a workbook gone or too large keeps no sheets.
            dropPlayer(of: document.id)
            dropSpreadsheet(of: document.id)
            return unreadable
        case .viewer(let kind):
            // A file renamed to a workbook's or a video's name had its code or its picture shown.
            panes[document.id]?.removeFromSuperview()
            panes[document.id] = nil
            viewers[document.id]?.removeFromSuperview()
            viewers[document.id] = nil
            switch kind {
            case .video, .unplayableVideo:
                dropSpreadsheet(of: document.id)
                return player(for: document)
            case .spreadsheet:
                dropPlayer(of: document.id)
                return spreadsheet(for: document)
            }
        case .picture:
            // A file renamed to an image name had its code shown: the viewer takes its place.
            panes[document.id]?.removeFromSuperview()
            panes[document.id] = nil
            dropPlayer(of: document.id)
            dropSpreadsheet(of: document.id)
            return viewer(for: document, kind: document.pictureKind ?? .raster)
        case .text:
            viewers[document.id]?.removeFromSuperview()
            viewers[document.id] = nil
            dropPlayer(of: document.id)
            dropSpreadsheet(of: document.id)
            return pane(for: document)
        }
    }

    /// The player of a video, for a format macOS plays or not.
    private func player(for document: EditorDocument) -> VideoViewer {
        if let player = players[document.id] { return player }
        let player = VideoViewer(copies: videoCopies)
        player.onFacts = { [weak self, weak document] facts in
            guard let self, let document else { return }
            self.store.videoShowed(facts, in: document)
        }
        player.isHidden = true
        addSubview(player, positioned: .below, relativeTo: offlineStrip)
        players[document.id] = player
        needsLayout = true
        return player
    }

    /// The viewer of a workbook.
    private func spreadsheet(for document: EditorDocument) -> SpreadsheetViewer {
        if let spreadsheet = spreadsheets[document.id] { return spreadsheet }
        let spreadsheet = SpreadsheetViewer()
        spreadsheet.onFacts = { [weak self, weak document] facts in
            guard let self, let document else { return }
            self.store.spreadsheetShowed(facts, in: document)
        }
        spreadsheet.isHidden = true
        addSubview(spreadsheet, positioned: .below, relativeTo: offlineStrip)
        spreadsheets[document.id] = spreadsheet
        needsLayout = true
        return spreadsheet
    }

    private func pane(for document: EditorDocument) -> EditorPane {
        if let pane = panes[document.id] { return pane }
        let pane = EditorPane(document: document, store: store, project: project)
        pane.owner = self
        pane.language = EditorLanguageController(pane: pane)
        pane.isHidden = true
        addSubview(pane, positioned: .below, relativeTo: offlineStrip)
        panes[document.id] = pane
        return pane
    }

    /// The viewer of an image or a PDF; a file renamed to another kind gets a new one.
    private func viewer(for document: EditorDocument, kind: PictureKind) -> PictureViewer {
        if let viewer = viewers[document.id], viewer.kind == kind { return viewer }
        viewers[document.id]?.removeFromSuperview()
        let viewer = PictureViewer(kind: kind)
        viewer.keymap = { [weak self] in self?.project?.windowApp?.settings.keymap ?? [:] }
        viewer.onFacts = { [weak self, weak document] facts in
            guard let self, let document else { return }
            self.store.viewerShowed(facts, in: document)
        }
        viewer.isHidden = true
        addSubview(viewer, positioned: .below, relativeTo: offlineStrip)
        viewers[document.id] = viewer
        needsLayout = true
        return viewer
    }

    /// The editor of the active tab; an image, a PDF, a workbook or a video has none, so Save and Find stay off.
    var activePane: EditorPane? {
        store.active.flatMap { $0.content.isViewed ? nil : panes[$0.id] }
    }

    /// The viewer of the active tab's workbook, while it is shown; ⌘F filters its sheet.
    var activeSpreadsheet: SpreadsheetViewer? {
        guard let active = store.active, active.content == .viewer(.spreadsheet) else { return nil }
        return spreadsheets[active.id].flatMap { $0 === shown ? $0 : nil }
    }

    private func presentDeleteDialog() {
        guard let request = store.deleteRequest else {
            deleteDialog?.close()
            deleteDialog = nil
            return
        }
        guard deleteDialog == nil, let window else { return }
        let answer: (Bool) -> Void = { [weak self] confirmed in
            guard let self else { return }
            self.deleteDialog?.close()
            self.deleteDialog = nil
            Task { await self.store.answerDelete(confirmed) }
        }
        let path = store.absolutePath(request.path, in: request.copy)
        let dialog = TrashDialog.make(request, absolutePath: path, answer: answer)
        deleteDialog = dialog
        dialog.show(in: window)
    }

    /// Shows the store's Rename… or New file…; a new form gets a new dialog, and none closes it.
    private func presentNameDialog() {
        let form = store.fileNameForm
        guard form !== nameDialog?.form else { return }
        let closed = nameDialog?.form
        nameDialog?.dialog.close()
        nameDialog = nil
        // Closing gives the tree the keyboard back, and the tree would keep it over the tab of the file just made.
        if let closed, closed.isBusy, closed.kind == .new { window?.makeFirstResponder(nil) }
        guard let form, let window else { return }
        let (dialog, focus) = FileNameDialog.make(form)
        nameDialog = (form, dialog)
        dialog.show(in: window, focus: focus)
    }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        let width = bounds.width
        if !offlineStrip.isHidden {
            let height = offlineStrip.height(forWidth: width)
            offlineStrip.frame = NSRect(x: 0, y: y, width: width, height: height)
            y += height
        }
        for bar in [banner, failedBanner, conflictBar, permissionBar] as [NSView]
        where !bar.isHidden {
            bar.frame = NSRect(x: 0, y: y, width: width, height: FilesMetrics.bannerHeight)
            y += FilesMetrics.bannerHeight
        }
        if !findBar.isHidden {
            let height = findBar.height
            findBar.frame = NSRect(x: 0, y: y, width: width, height: height)
            y += height
        }
        let content = NSRect(x: 0, y: y, width: width, height: max(0, bounds.height - y))
        for pane in panes.values { pane.frame = content }
        for viewer in viewers.values { viewer.frame = content }
        for player in players.values { player.frame = content }
        for spreadsheet in spreadsheets.values { spreadsheet.frame = content }
        let labelHeight = FilesMetrics.emptyTitleHeight
        unreadable.frame = NSRect(x: 0, y: content.midY - labelHeight / 2, width: width, height: labelHeight)
    }

    // MARK: - Find in file

    private func clearFind(in pane: EditorPane) {
        pane.codeView.matches = []
        pane.markCurrentMatch(nil)
        pane.preview?.clearFind()
    }

    private func updateMatches(moveToNearest: Bool, after delay: Duration = .zero) {
        guard let pane = activePane else { return }
        guard findBar.isOpen else {
            clearFind(in: pane)
            return
        }
        findBar.allowsReplace = !pane.searchesPreview
        if pane.searchesPreview {
            pane.codeView.matches = []
            pane.markCurrentMatch(nil)
            updatePreviewMatches(in: pane)
            return
        }
        pane.preview?.clearFind()
        let query = findBar.query
        matchTask?.cancel()
        // A user's regular expression runs off the main actor and gives up after a second.
        matchTask = Task { [weak self, weak pane] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let text = pane?.codeView.string else { return }
            let outcome = await query.search(in: text)
            // Re-check after await: the query, the tab or the text may have changed meanwhile.
            guard !Task.isCancelled, let self, let pane, pane === self.activePane, self.findBar.query == query,
                pane.codeView.string == text
            else { return }
            self.show(outcome, in: pane, text: text, moveToNearest: moveToNearest)
        }
    }

    /// Searches the rendered text of a Markdown preview with the same query as the code.
    private func updatePreviewMatches(in pane: EditorPane) {
        let query = findBar.query
        matchTask?.cancel()
        matchTask = Task { [weak self, weak pane] in
            guard let text = await pane?.preview?.findText() else { return }
            let outcome = await query.search(in: text)
            // Re-check after await: the query, the tab or its mode may have changed meanwhile.
            guard !Task.isCancelled, let self, let pane, pane === self.activePane, pane.searchesPreview,
                self.findBar.query == query, let preview = pane.preview
            else { return }
            let matches = self.matches(of: outcome)
            await preview.mark(matches)
            guard !Task.isCancelled, pane === self.activePane else { return }
            self.previewMatch = (matches.isEmpty ? nil : 0, matches.count)
            if !matches.isEmpty { preview.showMatch(0) }
            self.findBar.showCount(current: self.previewMatch.current, total: matches.count)
        }
    }

    /// The matches of a search; the find bar learns why there are none.
    private func matches(of outcome: TextQuery.Outcome) -> [NSRange] {
        findBar.problem = findBar.query.problem(of: outcome)
        if case .found(let found) = outcome { return found }
        return []
    }

    private func show(_ outcome: TextQuery.Outcome, in pane: EditorPane, text: String, moveToNearest: Bool) {
        let matches = matches(of: outcome)
        matched = FindSearch(pane: ObjectIdentifier(pane), query: findBar.query, text: text)
        pane.codeView.matches = matches
        let selection = pane.codeView.selectedRange()
        var current = pane.codeView.currentMatch.flatMap { matches.firstIndex(of: $0) }
        if moveToNearest || current == nil {
            current = FindCaret.nearest(in: matches, selection: selection, current: pane.codeView.currentMatch)
        }
        let match = current.map { matches[$0] }
        pane.markCurrentMatch(match)
        if let caret = FindCaret.selection(selection, over: matches, current: match) {
            pane.codeView.setSelectedRange(caret)
        }
        findBar.showCount(current: current, total: matches.count)
        if let current {
            pane.scrollToCenter(matches[current])
        }
    }

    private func closeFindBar() {
        findBar.isOpen = false
        if let pane = activePane {
            if !pane.searchesPreview, let current = pane.codeView.currentMatch {
                pane.codeView.setSelectedRange(current)
                pane.codeView.scrollRangeToVisible(current)
            }
            pane.codeView.matches = []
            pane.markCurrentMatch(nil)
            pane.preview?.clearFind()
            window?.makeFirstResponder(pane.searchesPreview ? pane.preview?.focusView : pane.codeView)
        }
        render()
    }

    private func replace(all: Bool) {
        guard let pane = activePane, !pane.searchesPreview, let storage = pane.codeView.textStorage else { return }
        let query = findBar.query
        let template = findBar.replacement
        let text = pane.codeView.string
        // The matches on screen are for this very query and text; while a newer search runs, nothing
        // is replaced.
        guard matched == FindSearch(pane: ObjectIdentifier(pane), query: query, text: text)
        else { return }
        if all {
            let matches = pane.codeView.matches
            guard !matches.isEmpty else { return }
            let whole = NSRange(location: 0, length: storage.length)
            let result = NSMutableString(string: text)
            for match in matches.reversed() {
                result.replaceCharacters(in: match, with: query.replacement(for: match, in: text, with: template))
            }
            // One undo step for the whole file.
            if pane.codeView.shouldChangeText(in: whole, replacementString: result as String) {
                storage.replaceCharacters(in: whole, with: result as String)
                pane.codeView.didChangeText()
            }
            updateMatches(moveToNearest: true)
            return
        }
        guard let current = pane.codeView.currentMatch, pane.codeView.matches.contains(current),
            NSMaxRange(current) <= storage.length
        else { return }
        let replacement = query.replacement(for: current, in: text, with: template)
        if pane.codeView.shouldChangeText(in: current, replacementString: replacement) {
            storage.replaceCharacters(in: current, with: replacement)
            pane.codeView.didChangeText()
        }
        pane.codeView.setSelectedRange(
            NSRange(location: current.location + (replacement as NSString).length, length: 0)
        )
        pane.markCurrentMatch(nil)
        updateMatches(moveToNearest: true)
    }
}

extension FilesWorkArea: EditorPaneOwner {
    func paneWantsFind(replace: Bool) {
        guard let pane = activePane else { return }
        if !replace, pane.takeFindIntoTable() { return }
        pane.revealCodeForFind()
        findBar.allowsReplace = !pane.searchesPreview
        let selection = pane.codeView.selectedRange()
        // The editor keeps its selection while the bar has focus; only a live editor selection seeds the query.
        let editorFocused = window?.firstResponder === pane.codeView
        if editorFocused, !pane.searchesPreview, selection.length > 0, selection.length < 200 {
            let selected = (pane.codeView.string as NSString).substring(with: selection)
            if !selected.contains("\n") { findBar.setText(selected) }
        }
        findBar.isOpen = true
        findBar.showsReplace = replace
        render()
        layoutSubtreeIfNeeded()
        findBar.focus(replace: findBar.showsReplace)
        updateMatches(moveToNearest: true)
    }

    func paneWantsFindNext(backwards: Bool) {
        guard let pane = activePane, findBar.isOpen else { return }
        if pane.searchesPreview {
            let total = previewMatch.total
            guard let next = FindBar.step(from: previewMatch.current, count: total, backwards: backwards) else {
                return
            }
            previewMatch.current = next
            pane.preview?.showMatch(next)
            findBar.showCount(current: next, total: total)
            return
        }
        // Typing searches again only after a pause: until then the ranges on screen are for the text
        // before the edit, so the text is searched now and the match nearest the caret shown.
        guard matched == FindSearch(pane: ObjectIdentifier(pane), query: findBar.query, text: pane.codeView.string)
        else {
            updateMatches(moveToNearest: true)
            return
        }
        let matches = pane.codeView.matches
        let index = pane.codeView.currentMatch.flatMap { matches.firstIndex(of: $0) }
        guard let next = FindBar.step(from: index, count: matches.count, backwards: backwards) else { return }
        pane.markCurrentMatch(matches[next])
        pane.codeView.setSelectedRange(FindCaret.caret(after: matches[next]))
        findBar.showCount(current: next, total: matches.count)
        pane.scrollToCenter(matches[next])
    }

    func paneCancelled() -> Bool {
        guard findBar.isOpen else { return false }
        closeFindBar()
        return true
    }

    func paneTextChanged() {
        if findBar.isOpen { updateMatches(moveToNearest: false, after: Self.findAfterEditDelay) }
    }

    func paneWantsReview(of copy: URL, file: String) {
        guard let project else { return }
        actions?.review(project, copy, file: file)
    }
}

/// A find bar search: the pane, the query and the text its matches were found in.
private struct FindSearch: Equatable {
    var pane: ObjectIdentifier
    var query: TextQuery
    var text: String
}

/// Virtual key codes the editor reads directly.
enum FilesKeyCode {
    static let escape = 53
    static let enter = 36
}

/// Edit › Find… and Replace… while the find bar's fields hold focus: the fields are not the
/// editor, so without this the menu actions find no target and ⌘F / ⌘R do nothing there.
extension FilesWorkArea: EditorMenuCommands, NSMenuItemValidation {
    func saveFile(_ sender: Any?) {
        guard let pane = activePane else { return }
        pane.codeViewSave()
    }

    func findInFile(_ sender: Any?) {
        if let spreadsheet = activeSpreadsheet {
            spreadsheet.focusFilter()
            return
        }
        paneWantsFind(replace: false)
    }

    func replaceInFile(_ sender: Any?) {
        paneWantsFind(replace: true)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(replaceInFile(_:)) { return findBar.allowsReplace }
        if menuItem.action == #selector(findInFile(_:)), let spreadsheet = activeSpreadsheet {
            return spreadsheet.canFilter
        }
        return activePane != nil
    }
}

/// A panel over the editor whose field holds the keyboard while it is open: a tab shown meanwhile
/// does not take it.
protocol KeyboardPanel: NSView {}

extension QuickOpenPanel: KeyboardPanel {}

extension FindInFilesPanel: KeyboardPanel {}

/// Merge… open on a file changed on disk, the tab it was opened on and the versions it opened with.
private struct OpenDiskMerge {
    let dialog: DialogView
    let document: EditorDocument
    let merge: DiskMerge
}
