import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// The file an editor of Settings › Flows writes, fixed when the editor opens: a later selection never redirects its
/// save.
package struct FlowEditorAddress: Sendable, Hashable {
    package var flow: String
    /// The line, ``FlowsPage/draftID`` for a new one not saved yet.
    package var line: String
    /// A file of its folder besides the one with its text; `nil` for the line's own text.
    package var file: String?

    package init(flow: String, line: String, file: String? = nil) {
        self.flow = flow
        self.line = line
        self.file = file
    }
}

extension FlowsPageState {
    /// The widths the tree can be dragged to, in points.
    package static let treeWidths: ClosedRange<Double> = 220...460
    static let defaultTreeWidth: Double = 300

    /// Sets the tree's width, kept within ``treeWidths``.
    package func resizeTree(to width: Double) {
        treeWidth = min(max(width, Self.treeWidths.lowerBound), Self.treeWidths.upperBound)
    }

    // MARK: - Tree

    /// The tree of `flow` as the page shows it: with the new line or group while it is not saved, lines waiting for
    /// Allow from `flows`, and only Shared and the section of the agent it is filtered by.
    package func tree(of flow: Flow, flows: FlowsStore) -> [FlowTreeSection] {
        var shown = flow
        if let draft, draft.flow == flow.slug, flow.line(draft.line.id) == nil {
            shown.lines.append(draft.line)
        }
        if let groupDraft, groupDraft.flow == flow.slug, flow.group(groupDraft.group.id) == nil {
            shown.groups.append(groupDraft.group)
        }
        let waiting = Set(flows.awaitingApproval.filter { $0.flow == flow.slug }.map(\.line))
        let requests = flow.lines.compactMap { flows.request(about: $0.id, in: flow.slug) }
            .filter { !$0.change.isAddition }
        let sections = FlowsPage.tree(
            of: shown,
            agents: flows.sectionAgents(of: flow),
            waiting: waiting,
            requests: Dictionary(requests.map { ($0.change.line, $0) }) { first, _ in first },
            refused: Set(flow.lines.map(\.id).filter { flows.refusal(of: $0, in: flow.slug) != nil })
        )
        return sections.filter { $0.agent == nil || agentFilter == nil || $0.agent == agentFilter }
    }

    /// Whether the group `node` of the tree of `flow` shows its lines: until the user collapses it, and again while a
    /// line of it is selected without the tree.
    package func isExpanded(_ node: FlowTreeNode, in flow: String) -> Bool {
        !collapsedGroups.contains(Self.rowKey(node.id, in: flow)) || holdsRevealed(node, in: flow)
    }

    /// Shows or hides the lines of the group `node`; what is selected and shown stays, and ``isLit(_:in:)`` moves to
    /// `node`.
    package func toggle(_ node: FlowTreeNode, in flow: String) {
        let key = Self.rowKey(node.id, in: flow)
        if isExpanded(node, in: flow) {
            collapsedGroups.insert(key)
            if holdsRevealed(node, in: flow) { revealed = nil }
        } else {
            collapsedGroups.remove(key)
        }
    }

    private func holdsRevealed(_ node: FlowTreeNode, in flow: String) -> Bool {
        node.children.contains { Self.rowKey($0.id, in: flow) == revealed }
    }

    /// Whether `node` is lit in the tree of `flow`: the selected row, or a collapsed group with the selected one under
    /// it.
    package func isLit(_ node: FlowTreeNode, in flow: String) -> Bool {
        guard let selection else { return false }
        return node.selection == selection || (node.holds(selection.key) && !isExpanded(node, in: flow))
    }

    /// The row ⌫ deletes in the tree of `flow`: the one selected, unless a collapsed group is lit in its place, which
    /// would take more than the row shown.
    package func rowToDelete(among tree: [FlowTreeSection], in flow: String) -> FlowSelection? {
        guard let selection else { return nil }
        let isStoodInFor = tree.flatMap(\.rows).contains { $0.holds(selection.key) && !isExpanded($0, in: flow) }
        return isStoodInFor ? nil : selection
    }

    package func selectForMenu(_ node: FlowTreeNode) {
        if node.selection != selection { select(node.selection) }
    }

    /// Keeps the selected row in sight wherever it goes in `flow`, as when it moves into a collapsed group.
    package func keepSelectionInSight(in flow: String) {
        revealed = selection.map { Self.rowKey($0.key, in: flow) }
    }

    private static func rowKey(_ row: String, in flow: String) -> String {
        "\(flow)/\(row)"
    }

    package func showFlow(_ flow: Flow, flows: FlowsStore) {
        self.flow = flow.slug
        select(tree(of: flow, flows: flows).lazy.flatMap(\.flattened).first?.selection)
    }

    /// Creates a flow under an unused `New flow` name and shows it, asking nothing.
    ///
    /// - Throws: `FlowStoreError`.
    package func createFlow(flows: FlowsStore) async throws(FlowStoreError) {
        let slug = try await flows.createFlow(named: FlowsPage.unusedName("New flow", among: flows.flows))
        if let created = flows.flow(slug) {
            showFlow(created, flows: flows)
        } else {
            show(nil, in: slug)
        }
    }

    // MARK: - Editor

    /// The file of `line` that shows, by its path in the line's folder: the one picked in the tabs while the line has
    /// it, else the first.
    package func shownFile(of line: FlowLine) -> String {
        let files = FlowsPage.files(of: line)
        guard openLine == line.id, let openFile, files.contains(openFile) else { return files[0] }
        return openFile
    }

    /// Where the editor of the selected line writes in `flow`: its own text or the file of it that shows; `nil` when no
    /// line is selected.
    package func editorAddress(in flow: Flow) -> FlowEditorAddress? {
        guard let id = openLine,
            let line = draft.flatMap({ $0.flow == flow.slug && $0.line.id == id ? $0.line : nil }) ?? flow.line(id)
        else { return nil }
        let file = shownFile(of: line)
        return FlowEditorAddress(flow: flow.slug, line: id, file: file == line.place.mainFileName ? nil : file)
    }

    /// The key of the mode picked in the editor at `address`; `nil` for a new line, as all of them share its id.
    package static func editorModeKey(_ address: FlowEditorAddress) -> String? {
        guard !FlowsPage.isDraft(address.line) else { return nil }
        return "line/\(address.flow)/\(address.line)/\(address.file ?? "")"
    }

    /// The identity of the editor at `address` when it has a preview: a new line keeps its editor once saved, and
    /// so the mode picked in it, though its address gets the line's name.
    package func editorID(of address: FlowEditorAddress) -> FlowEditorAddress {
        guard let draft, draft.flow == address.flow, draft.line.id == address.line else { return address }
        return FlowEditorAddress(flow: address.flow, line: FlowsPage.draftID, file: address.file)
    }

    /// Whether a link in the preview of `line` may open the file `path` of it, as a click on its row would.
    ///
    /// Only a file of the same line's folder, and not while a name is being typed for it.
    package func mayOpenLink(to path: String, in line: FlowLine) -> Bool {
        guard fileNaming?.line != line.id, line.isFolder else { return false }
        return path == line.place.mainFileName || line.file(path) != nil
    }

    /// Whether a save to `address` may be written: not when its line or file was deleted, or the
    /// file renamed, from the page.
    package func mayWrite(_ address: FlowEditorAddress) -> Bool {
        guard !removed.contains(FlowLineRef(flow: address.flow, line: address.line)) else { return false }
        return address.file == nil || !removedFiles.contains(address)
    }

    /// Writes the editor's `text` to `address`, the user's save as the editor loses focus, the
    /// selection changes, or the page goes; nothing when the text is as it was.
    ///
    /// A save to a line or file deleted since is dropped, and so is one to a line gone from the
    /// flow, so a late save never brings it back. A line's own text replaces that of the line as it
    /// is now, allowed as ``FlowsPage/approves(_:replacing:inFlow:wasWaiting:loading:)`` says; a file's
    /// write is allowed by the store only if the line is still `shown`.
    ///
    /// - Parameters:
    ///   - text: The editor's text.
    ///   - address: Where the editor writes, taken as it opened.
    ///   - shown: The line as the editor opened, for a file of its folder.
    ///   - flows: The flows.
    /// - Throws: `FlowStoreError`.
    package func saveText(_ text: String, at address: FlowEditorAddress, shown: FlowLine, flows: FlowsStore)
        async throws(FlowStoreError)
    {
        guard mayWrite(address) else { return }
        if let path = address.file {
            let data = Data(text.utf8)
            guard shown.file(path)?.data != data else { return }
            try await flows.saveFile(path, data: data, of: shown, in: address.flow)
            return
        }
        guard let flow = flows.flow(address.flow), var edited = editedLine(at: address, in: flow), edited.text != text
        else { return }
        edited.text = text
        guard let line = lineToSave(edited, in: flow) else { return }
        let approves = FlowsPage.approves(
            line,
            replacing: flow.line(line.id),
            inFlow: flow.slug,
            wasWaiting: flows.isAwaitingApproval(line.id, in: flow.slug),
            loading: flows.loading
        )
        try await flows.saveLine(line, in: flow.slug, approvedByUser: approves)
    }

    /// The line the editor at `address` changes, as it is now: the flow's, or the new line while it
    /// is not saved; `nil` when it is gone.
    private func editedLine(at address: FlowEditorAddress, in flow: Flow) -> FlowLine? {
        if let line = flow.line(address.line) { return line }
        let new = [draft, closedDraft].compactMap(\.self).first {
            $0.flow == flow.slug && (FlowsPage.isDraft(address.line) || $0.line.id == address.line)
        }
        guard let new else { return nil }
        return flow.line(new.line.id) ?? new.line
    }

    // MARK: - Files

    /// Adds the empty file `path` to `line` of flow `slug` and opens it, unless something else was picked meanwhile.
    ///
    /// - Parameters:
    ///   - path: The file's path in the line's folder.
    ///   - line: The line.
    ///   - slug: The flow.
    ///   - opens: Whether it opens at all.
    ///   - flows: The flows.
    /// - Throws: `FlowStoreError`; `invalidFilePath`, `fileTaken`.
    package func createFile(
        _ path: String,
        of line: String,
        in slug: String,
        opens: Bool = true,
        flows: FlowsStore
    ) async throws(FlowStoreError) {
        guard let shown = flows.flow(slug)?.line(line) else { throw .noSuchLine(flow: slug, line: line) }
        let before = (selection, openFile)
        try await flows.createFile(path, of: shown, in: slug)
        removedFiles.remove(FlowEditorAddress(flow: slug, line: line, file: path))
        // Re-check after await: another row or file may have been picked.
        if opens, openLine == line, (selection, openFile) == before { open(file: path) }
    }

    /// Renames the file `path` of `line` of flow `slug`; saves to the old name are dropped, and an open file stays open
    /// under the new one.
    ///
    /// - Throws: `FlowStoreError`; `invalidFilePath`, `fileTaken`.
    package func renameFile(_ path: String, to newPath: String, of line: String, in slug: String, flows: FlowsStore)
        async throws(FlowStoreError)
    {
        guard let shown = flows.flow(slug)?.line(line) else { throw .noSuchLine(flow: slug, line: line) }
        let old = FlowEditorAddress(flow: slug, line: line, file: path)
        let wasOpen = openLine == line && shownFile(of: shown) == path
        removedFiles.insert(old)
        do throws(FlowStoreError) {
            try await flows.renameFile(path, to: newPath, of: shown, in: slug)
        } catch {
            removedFiles.remove(old)
            throw error
        }
        removedFiles.remove(FlowEditorAddress(flow: slug, line: line, file: newPath))
        // Re-check after await: another line or file may have been picked.
        if wasOpen, openLine == line, openFile == nil || openFile == path { open(file: newPath) }
    }

    /// Brings back an earlier text of the file `path` of `line` of flow `slug` and shows the file.
    ///
    /// It is never allowed by this: it runs only if that exact text was allowed before. A file deleted or renamed from
    /// the page, or gone from the line, stays as it is.
    ///
    /// - Throws: `FlowStoreError`.
    package func restoreFile(_ text: String, path: String, of line: String, in slug: String, flows: FlowsStore)
        async throws(FlowStoreError)
    {
        guard mayWrite(FlowEditorAddress(flow: slug, line: line, file: path)),
            let shown = flows.flow(slug)?.line(line), shown.file(path) != nil
        else { return }
        try await flows.saveFile(path, data: Data(text.utf8), of: shown, in: slug, approvedByUser: false)
    }

    // MARK: - Naming a file

    /// Opens the name of a file of `line` over its text.
    ///
    /// - Parameters:
    ///   - line: The line, which gets selected.
    ///   - flow: The flow.
    ///   - folder: Where a new file goes, by its path in the line's folder.
    ///   - path: The file renamed, by its path in the line's folder; `nil` for a new one.
    package func startFileNaming(line: String, in flow: String, folder: String = "", path: String? = nil) {
        if openLine != line { select(.line(line)) }
        if let path { open(file: path) }
        fileNaming = FlowFileNaming(
            flow: flow,
            line: line,
            folder: path.map(FolderTreeNode.folder(of:)) ?? folder,
            path: path,
            startedOn: openFile,
            name: path?.split(separator: "/").last.map(String.init) ?? ""
        )
    }

    /// Takes the name as typed so far; what was wrong with the name before goes.
    ///
    /// The field passes its text again as it ends editing: the same text keeps the reason.
    package func typeFileName(_ name: String) {
        guard fileNaming?.name != name else { return }
        fileNaming?.name = name
        fileNaming?.problem = nil
    }

    /// Closes the name without a change.
    package func cancelFileNaming() {
        fileNaming = nil
    }

    /// Gives the file of naming `id` the name typed, in flow `slug`, and closes the name.
    ///
    /// An empty or unchanged name just closes it. A name the folder can't take keeps it
    /// open with the reason, so it needn't be typed again, unless something else was picked since. A new file opens
    /// unless something else was picked since.
    ///
    /// - Throws: `FlowStoreError`, the name closed, for what the name is not to blame for.
    package func applyFileName(_ id: UUID, in slug: String, flows: FlowsStore) async throws(FlowStoreError) {
        guard let naming = fileNaming, naming.id == id else { return }
        let typed = naming.typedPath
        guard !naming.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, typed != naming.path else {
            fileNaming = nil
            return
        }
        let isStillThere = openLine == naming.line && openFile == naming.startedOn
        do throws(FlowStoreError) {
            if let path = naming.path {
                try await renameFile(path, to: typed, of: naming.line, in: slug, flows: flows)
            } else {
                try await createFile(typed, of: naming.line, in: slug, opens: isStillThere, flows: flows)
            }
        } catch {
            // Re-check after await: the name may have been cancelled, or another opened.
            guard fileNaming?.id == id else { throw error }
            if openLine == naming.line, openFile == naming.startedOn, let problem = FlowsPage.fileNameProblem(error) {
                fileNaming?.problem = problem
                return
            }
            fileNaming = nil
            throw error
        }
        if fileNaming?.id == id { fileNaming = nil }
    }

    // MARK: - Delete and Undo

    /// Deletes what `selection` names in flow `slug` without asking, offering Undo: a line with
    /// its files, a group leaving its lines.
    ///
    /// Saves its fields and editors make as they close are dropped. Then the flow's first line is selected. Its Undo is
    /// kept by ``FlowsStore/deletions``.
    ///
    /// - Throws: `FlowStoreError`; the selection then comes back.
    package func delete(_ selection: FlowSelection, in slug: String, flows: FlowsStore) async throws(FlowStoreError) {
        switch selection {
        case .line(let id):
            try await deleteLine(id, in: slug, flows: flows)
        case .group(let id, _):
            try await ungroup(id, in: slug, flows: flows)
        }
    }

    private func deleteLine(_ id: String, in slug: String, flows: FlowsStore) async throws(FlowStoreError) {
        let before = selection
        let line = flows.flow(slug)?.line(id)
        remove(id, in: slug)
        guard !FlowsPage.isDraft(id), let line else {
            selectFirst(in: slug, flows: flows)
            return
        }
        do throws(FlowStoreError) {
            let removedLine = try await flows.deleteLine(id, in: slug)
            selectFirst(in: slug, flows: flows)
            let name = line.title.isEmpty ? "Untitled" : line.title
            flows.deletions.offer(FlowDeletion(action: .line(removedLine), title: "Deleted “\(name)”"))
        } catch {
            // Another deletion of it may have won meanwhile: its late saves stay dropped then.
            if flows.flow(slug)?.line(id) != nil { removed.remove(FlowLineRef(flow: slug, line: id)) }
            if self.selection == nil { select(before) }
            throw error
        }
    }

    private func ungroup(_ id: String, in slug: String, flows: FlowsStore) async throws(FlowStoreError) {
        let before = selection
        let group = flows.flow(slug)?.group(id)
        removeGroup(id, in: slug)
        guard id != FlowsPage.draftID, let group else {
            selectFirst(in: slug, flows: flows)
            return
        }
        do throws(FlowStoreError) {
            let removedGroup = try await flows.deleteGroup(id, in: slug, keepLines: true)
            selectFirst(in: slug, flows: flows)
            let name = group.name.isEmpty ? "New group" : group.name
            flows.deletions.offer(
                FlowDeletion(action: .group(removedGroup), title: "Ungrouped “\(name)”; its lines stay")
            )
        } catch {
            if flows.flow(slug)?.group(id) != nil { removedGroups.remove(FlowGroupRef(flow: slug, group: id)) }
            if self.selection == nil { select(before) }
            throw error
        }
    }

    /// Moves the file `path` of `line` in flow `slug` to the Trash without asking, offering Undo; nothing for the file
    /// with the line's text.
    ///
    /// - Throws: `FlowStoreError`; the file then opens again.
    package func deleteFile(_ path: String, of line: String, in slug: String, flows: FlowsStore)
        async throws(FlowStoreError)
    {
        guard !FlowsPage.isMainFile(path, of: line) else { return }
        guard let shown = flows.flow(slug)?.line(line) else { throw .noSuchLine(flow: slug, line: line) }
        let address = FlowEditorAddress(flow: slug, line: line, file: path)
        let wasOpen = openLine == line && shownFile(of: shown) == path
        removedFiles.insert(address)
        if wasOpen { open(file: shown.place.mainFileName) }
        do throws(FlowStoreError) {
            let trashed = try await flows.deleteFile(path, of: shown, in: slug)
            let name = path.split(separator: "/").last.map(String.init) ?? path
            flows.deletions.offer(
                FlowDeletion(action: .file(trashed), title: "Deleted \(name)", detail: "Moved to the Trash.")
            )
        } catch {
            if flows.flow(slug)?.line(line)?.file(path) != nil { removedFiles.remove(address) }
            if wasOpen, openLine == line, openFile == shown.place.mainFileName { open(file: path) }
            throw error
        }
    }

    /// Selects the first row of flow `slug` when nothing is selected: the user may have picked something while a
    /// deletion was on its way.
    private func selectFirst(in slug: String, flows: FlowsStore) {
        guard selection == nil, let flow = flows.flow(slug) else { return }
        showFlow(flow, flows: flows)
    }

    /// Takes in an Undo of `deletion` from its notice, whether the page shows or not: what came back is
    /// selected in its flow, that flow shown, and the saves of its fields and editors write again; a
    /// failed one says why under the flow's head.
    package func noteUndo(of deletion: FlowDeletion, failure: FlowStoreError?) {
        if let failure {
            flowNote = FlowNote(
                flow: deletion.flow,
                text: FlowsPage.failure(failure, action: "undo"),
                isProblem: true
            )
            return
        }
        switch deletion.action {
        case .line(let line):
            removed.remove(FlowLineRef(flow: line.flow, line: line.id))
            show(.line(line.id), in: line.flow)
        case .group(let group):
            removedGroups.remove(FlowGroupRef(flow: group.flow, group: group.group.id))
            let agent = group.members.first.flatMap { FlowSelection.line($0.id).agent }
            show(.group(group.group.id, in: agent), in: group.flow)
        case .file(let file):
            removedFiles.remove(FlowEditorAddress(flow: file.flow, line: file.line, file: file.path))
            show(.line(file.line), in: file.flow)
            open(file: file.path)
        }
    }
}

extension FlowsPageState: FlowDeletionsDelegate {
    package func undone(_ deletion: FlowDeletion, failure: FlowStoreError?) {
        noteUndo(of: deletion, failure: failure)
    }
}
