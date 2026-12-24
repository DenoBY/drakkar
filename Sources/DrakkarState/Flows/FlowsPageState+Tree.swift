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
    /// A file of the skill folder besides `SKILL.md`; `nil` for the line's own text.
    package var file: String?

    package init(flow: String, line: String, file: String? = nil) {
        self.flow = flow
        self.line = line
        self.file = file
    }
}

/// A tree row selected without the tree, which keeps the rows above it expanded.
struct ShownRow: Hashable {
    var flow: String
    /// Its ``FlowSelection/key``.
    var key: String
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

    /// The tree of `flow` as the page shows it: with the new line or set while it is not saved, lines
    /// waiting for Allow and the plugins' statuses from `flows`.
    package func tree(of flow: Flow, flows: FlowsStore) -> [FlowTreeNode] {
        var shown = flow
        if let draft, draft.flow == flow.slug, flow.line(draft.line.id) == nil {
            shown.lines.append(draft.line)
        }
        if let setDraft, setDraft.flow == flow.slug, flow.set(setDraft.set.id) == nil {
            shown.sets.append(setDraft.set)
        }
        let waiting = Set(flows.awaitingApproval.filter { $0.flow == flow.slug }.map(\.line))
        let requests = flow.lines.compactMap { flows.request(about: $0.id, in: flow.slug) }
            .filter { !$0.change.isAddition }
        return FlowsPage.tree(
            of: shown,
            waiting: waiting,
            requests: Dictionary(requests.map { ($0.change.line, $0) }) { first, _ in first },
            plugins: flows.pluginStatuses(of: flow),
            dialect: flows.dialect
        )
    }

    /// Whether `node` of the tree of `flow` shows its rows.
    ///
    /// It is collapsed until the user expands it, or while a row selected without the tree is under it. What is selected
    /// in the tree does not hold it open: the user may collapse a row with its file open.
    ///
    /// A folder of a skill is the other way round: it shows its rows until the user collapses it.
    package func isExpanded(_ node: FlowTreeNode, in flow: String) -> Bool {
        if node.isFolder { return !collapsedFolders.contains(Self.rowKey(node.id, in: flow)) }
        return isExpandedByUser(node, in: flow) || revealed.contains { $0.flow == flow && node.holds($0.key) }
    }

    /// Shows or hides the rows of `node`; what is selected and shown stays, and ``isLit(_:in:)`` moves to `node`.
    package func toggle(_ node: FlowTreeNode, in flow: String) {
        let key = Self.rowKey(node.id, in: flow)
        if node.isFolder {
            collapsedFolders.formSymmetricDifference([key])
            return
        }
        guard isExpanded(node, in: flow) else {
            toggledRows.formSymmetricDifference([key])
            return
        }
        let under = revealed.filter { $0.flow == flow && node.holds($0.key) }
        if !under.isEmpty {
            // The rows above `node` keep showing it, as they showed what was under it.
            revealed.subtract(under)
            revealed.insert(ShownRow(flow: flow, key: node.id))
        }
        toggledRows.remove(key)
    }

    /// Whether `node` is lit in the tree of `flow`: the selected row, or a collapsed row with the selected one under
    /// it.
    package func isLit(_ node: FlowTreeNode, in flow: String) -> Bool {
        if let folderCursor { return node.id == folderCursor }
        guard let selection else { return false }
        return node.selection == selection || (node.holds(selection.key) && !isExpanded(node, in: flow))
    }

    /// The row ⌫ deletes in the tree of `flow`: the one selected, unless a collapsed row above it is lit in its place.
    ///
    /// That row deletes nothing: a folder has no Delete, and a skill, role or set would take more than the row shown;
    /// `Delete` in its menu does it. So does a folder the arrows stand on.
    package func rowToDelete(among tree: [FlowTreeNode], in flow: String) -> FlowSelection? {
        guard let selection, folderCursor == nil else { return nil }
        let isStoodInFor = tree.flatMap(\.flattened).contains { $0.holds(selection.key) && !isExpanded($0, in: flow) }
        return isStoodInFor ? nil : selection
    }

    /// Selects `node` as its menu opens, unless what shows is its own already.
    ///
    /// That is the row selected, or on a skill's row a file of that skill. A folder has nothing to show, so what shows
    /// stays too.
    package func selectForMenu(_ node: FlowTreeNode) {
        if node.id != folderCursor { folderCursor = nil }
        guard let row = node.selection, row != selection else { return }
        if case .line(let line) = row, case .file(line, _) = selection { return }
        select(row)
    }

    /// Goes to `node` as a click does, except that a folder only takes the light: a click there collapses it.
    package func move(to node: FlowTreeNode) {
        if let selection = node.selection {
            select(selection)
        } else {
            folderCursor = node.id
        }
    }

    /// Keeps the selected row in sight wherever it goes in `flow`, as when the Set field moves it into a collapsed set.
    package func keepSelectionInSight(in flow: String) {
        if let selection { revealed.insert(ShownRow(flow: flow, key: selection.key)) }
    }

    /// Shows the rows down to `folder` of skill `line`: the skill's own and each folder on the way.
    ///
    /// - Parameters:
    ///   - folder: The folder's path in the skill; empty for its root.
    ///   - line: The skill.
    ///   - flow: The flow.
    func showRows(downTo folder: String, of line: String, in flow: String) {
        toggledRows.insert(Self.rowKey(FlowSelection.line(line).key, in: flow))
        let way = folder.isEmpty ? [] : [folder] + FolderTreeNode.folders(above: folder)
        for path in way {
            collapsedFolders.remove(Self.rowKey(FlowTreeNode.folderID(line: line, path: path), in: flow))
        }
    }

    private func isExpandedByUser(_ node: FlowTreeNode, in flow: String) -> Bool {
        toggledRows.contains(Self.rowKey(node.id, in: flow))
    }

    private static func rowKey(_ row: String, in flow: String) -> String {
        "\(flow)/\(row)"
    }

    /// Moves what keeps a new line's or set's rows expanded to the id its first save gave it.
    func renameShown(_ old: FlowSelection, to new: FlowSelection, in flow: String) {
        moveExpanded(old, to: new, in: flow)
        guard revealed.remove(ShownRow(flow: flow, key: old.key)) != nil else { return }
        revealed.insert(ShownRow(flow: flow, key: new.key))
    }

    /// Keeps a new line's own row expanded under the id its first save gave it.
    func moveExpanded(_ old: FlowSelection, to new: FlowSelection, in flow: String) {
        guard toggledRows.remove(Self.rowKey(old.key, in: flow)) != nil else { return }
        toggledRows.insert(Self.rowKey(new.key, in: flow))
    }

    /// Shows `flow` with its first row selected, so no collapsed row opens to show it.
    package func showFlow(_ flow: Flow, flows: FlowsStore) {
        show(FlowsPage.tree(of: flow, dialect: flows.dialect).first?.selection, in: flow.slug)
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

    /// Where the editor of the selection writes in `flow`: the selected line's own text, or the skill's file
    /// selected; `nil` when nothing editable is selected.
    package func editorAddress(in flow: Flow) -> FlowEditorAddress? {
        guard let id = selection?.line else { return nil }
        let line = draft.flatMap { $0.flow == flow.slug && $0.line.id == id ? $0.line : nil } ?? flow.line(id)
        guard let line, !line.isPlugin else { return nil }
        if case .skill(let skill) = line.kind, skill.isFolder, tab != FlowFile.skillFileName {
            return FlowEditorAddress(flow: flow.slug, line: id, file: tab)
        }
        return FlowEditorAddress(flow: flow.slug, line: id)
    }

    /// The key of the mode picked in the editor at `address`; `nil` for a new line, as all of them share its id.
    package static func editorModeKey(_ address: FlowEditorAddress) -> String? {
        guard address.line != FlowsPage.draftID else { return nil }
        return "line/\(address.flow)/\(address.line)/\(address.file ?? "")"
    }

    /// The key of the mode picked for the file `path` of an imported plugin, by its line.
    package static func editorModeKey(plugin line: String, path: String) -> String {
        "plugin/\(line)/\(path)"
    }

    /// The identity of the editor at `address` when it has a preview: a new line keeps its editor once saved, and
    /// so the mode picked in it, though its address gets the line's name.
    package func editorID(of address: FlowEditorAddress) -> FlowEditorAddress {
        guard let draft, draft.flow == address.flow, draft.line.id == address.line else { return address }
        return FlowEditorAddress(flow: address.flow, line: FlowsPage.draftID, file: address.file)
    }

    /// Whether a link in the preview of `line` may open the file `path` of it, as a click on its row would.
    ///
    /// Only a file of the same skill's folder, and not while a name is being typed for it.
    package func mayOpenLink(to path: String, in line: FlowLine) -> Bool {
        guard fileNaming?.line != line.id, case .skill(let skill) = line.kind, skill.isFolder else { return false }
        return path == FlowFile.skillFileName || skill.files.contains { $0.path == path }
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
    /// write is allowed by the store only if the skill is still `shown`.
    ///
    /// - Parameters:
    ///   - text: The editor's text.
    ///   - address: Where the editor writes, taken as it opened.
    ///   - shown: The line as the editor opened, for a skill's file.
    ///   - flows: The flows.
    /// - Throws: `FlowStoreError`.
    package func saveText(_ text: String, at address: FlowEditorAddress, shown: FlowLine, flows: FlowsStore)
        async throws(FlowStoreError)
    {
        guard mayWrite(address) else { return }
        if let path = address.file {
            guard case .skill(let skill) = shown.kind else { return }
            let data = Data(text.utf8)
            guard skill.files.first(where: { $0.path == path })?.data != data else { return }
            try await flows.saveSkillFile(path, data: data, of: shown, in: address.flow)
            return
        }
        guard let flow = flows.flow(address.flow), let current = editedLine(at: address, in: flow),
            FlowsPage.editorText(of: current) != text,
            let line = lineToSave(FlowsPage.replacingEditorText(of: current, with: text), in: flow)
        else { return }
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
            $0.flow == flow.slug && (address.line == FlowsPage.draftID || $0.line.id == address.line)
        }
        guard let new else { return nil }
        return flow.line(new.line.id) ?? new.line
    }

    // MARK: - Files

    /// Adds the empty file `path` to skill `line` of flow `slug`, its folders showing, and opens it as a click on its
    /// row does, unless something else was picked meanwhile.
    ///
    /// - Parameters:
    ///   - path: The file's path in the skill.
    ///   - line: The skill.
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
        let before = selection
        try await flows.createSkillFile(path, of: shown, in: slug)
        removedFiles.remove(FlowEditorAddress(flow: slug, line: line, file: path))
        showRows(downTo: FolderTreeNode.folder(of: path), of: line, in: slug)
        // Re-check after await: another row may have been picked.
        if opens, selection == before { select(.file(line: line, path: path)) }
    }

    /// Renames the file `path` of skill `line` of flow `slug`, its folders showing; saves to the old name are dropped,
    /// and an open file stays open under the new one.
    ///
    /// - Throws: `FlowStoreError`; `invalidFilePath`, `fileTaken`.
    package func renameFile(_ path: String, to newPath: String, of line: String, in slug: String, flows: FlowsStore)
        async throws(FlowStoreError)
    {
        guard let shown = flows.flow(slug)?.line(line) else { throw .noSuchLine(flow: slug, line: line) }
        let old = FlowEditorAddress(flow: slug, line: line, file: path)
        let wasOpen = selection == .file(line: line, path: path)
        removedFiles.insert(old)
        do throws(FlowStoreError) {
            try await flows.renameSkillFile(path, to: newPath, of: shown, in: slug)
        } catch {
            removedFiles.remove(old)
            throw error
        }
        removedFiles.remove(FlowEditorAddress(flow: slug, line: line, file: newPath))
        showRows(downTo: FolderTreeNode.folder(of: newPath), of: line, in: slug)
        // Re-check after await: the old name may have gone from the flow already, which shows the skill's settings.
        if wasOpen, selection?.line == line { select(.file(line: line, path: newPath)) }
    }

    /// Shows the file `path` of skill `line` as a click on its row does, unless it shows already.
    package func showFile(_ path: String, of line: String) {
        let row = FlowSelection.file(line: line, path: path)
        if selection != row { select(row) }
    }

    /// Brings back an earlier text of the file `path` of skill `line` of flow `slug` and shows the file.
    ///
    /// It is never allowed by this: it runs only if that exact text was allowed before. A file deleted or renamed from
    /// the page, or gone from the skill, stays as it is.
    ///
    /// - Throws: `FlowStoreError`.
    package func restoreFile(_ text: String, path: String, of line: String, in slug: String, flows: FlowsStore)
        async throws(FlowStoreError)
    {
        guard mayWrite(FlowEditorAddress(flow: slug, line: line, file: path)),
            let shown = flows.flow(slug)?.line(line), case .skill(let skill) = shown.kind,
            skill.files.contains(where: { $0.path == path })
        else { return }
        showFile(path, of: line)
        try await flows.saveSkillFile(path, data: Data(text.utf8), of: shown, in: slug, approvedByUser: false)
    }

    /// Whether the file selected is gone from `flow`, by the page or from outside it.
    package func isOpenFileGone(in flow: Flow) -> Bool {
        guard case .file(let id, let path) = selection, path != FlowFile.skillFileName,
            case .skill(let skill) = flow.line(id)?.kind
        else { return false }
        return !skill.files.contains { $0.path == path }
    }

    /// Shows the settings of the skill when the file selected is gone from `flow`.
    package func closeOpenFileIfGone(in flow: Flow) {
        guard isOpenFileGone(in: flow), let line = selection?.line else { return }
        select(.line(line))
    }

    // MARK: - Naming a file

    /// Opens the name of a file in its row of the tree, which comes into sight.
    ///
    /// - Parameters:
    ///   - line: The skill.
    ///   - flow: The flow.
    ///   - folder: Where a new file goes, by its path in the skill.
    ///   - path: The file renamed, by its path in the skill; `nil` for a new one.
    package func startFileNaming(line: String, in flow: String, folder: String = "", path: String? = nil) {
        let place = path.map(FolderTreeNode.folder(of:)) ?? folder
        showRows(downTo: place, of: line, in: flow)
        fileNaming = FlowFileNaming(
            flow: flow,
            line: line,
            folder: place,
            path: path,
            startedOn: selection,
            name: path.flatMap { $0.split(separator: "/").last.map(String.init) } ?? ""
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

    /// Gives the file of naming `id` the name typed, from the folder it was typed in, in flow `slug`, and closes the
    /// name.
    ///
    /// An empty or unchanged name just closes it. A name the skill can't take keeps it open with the
    /// reason, so it needn't be typed again, unless something else was picked since. A new file opens unless something
    /// else was picked since.
    ///
    /// - Throws: `FlowStoreError`, the name closed, for what the name is not to blame for.
    package func applyFileName(_ id: UUID, in slug: String, flows: FlowsStore) async throws(FlowStoreError) {
        guard let naming = fileNaming, naming.id == id else { return }
        let typed = naming.typedPath
        guard !naming.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, typed != naming.path else {
            fileNaming = nil
            return
        }
        let isStillThere = selection == naming.startedOn
        do throws(FlowStoreError) {
            if let path = naming.path {
                try await renameFile(path, to: typed, of: naming.line, in: slug, flows: flows)
            } else {
                try await createFile(typed, of: naming.line, in: slug, opens: isStillThere, flows: flows)
            }
        } catch {
            // Re-check after await: the name may have been cancelled, or another opened.
            guard fileNaming?.id == id else { throw error }
            if selection == naming.startedOn, let problem = FlowsPage.fileNameProblem(error) {
                fileNaming?.problem = problem
                return
            }
            fileNaming = nil
            throw error
        }
        if fileNaming?.id == id { fileNaming = nil }
    }

    // MARK: - Delete and Undo

    /// Deletes what `selection` names in flow `slug` without asking, offering Undo: a line (a whole
    /// skill), a set leaving its lines, a plugin, a file of a skill folder; nothing for `SKILL.md` or
    /// a plugin's entry.
    ///
    /// Saves its fields and editors make as they close are dropped. Then the flow's first skill is
    /// selected, else its first line; after the file open, the skill's settings show. Its Undo is kept by
    /// ``FlowsStore/deletions``.
    ///
    /// - Throws: `FlowStoreError`; the selection then comes back.
    package func delete(_ selection: FlowSelection, in slug: String, flows: FlowsStore) async throws(FlowStoreError) {
        switch selection {
        case .line(let id) where flows.flow(slug)?.line(id)?.isPlugin == true:
            try await removePlugin(id, in: slug, flows: flows)
        case .line(let id):
            try await deleteLine(id, in: slug, flows: flows)
        case .plugin(let id):
            try await removePlugin(id, in: slug, flows: flows)
        case .set(let id):
            try await deleteSet(id, in: slug, flows: flows)
        case .file(_, FlowFile.skillFileName), .pluginItem:
            return
        case .file(let line, let path):
            try await deleteFile(path, of: line, in: slug, flows: flows)
        }
    }

    private func deleteLine(_ id: String, in slug: String, flows: FlowsStore) async throws(FlowStoreError) {
        let before = selection
        let line = flows.flow(slug)?.line(id)
        remove(id, in: slug)
        guard id != FlowsPage.draftID, let line else {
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

    private func removePlugin(_ id: String, in slug: String, flows: FlowsStore) async throws(FlowStoreError) {
        guard let flow = flows.flow(slug), let line = flow.line(id) else { return }
        let name = flows.pluginStatuses(of: flow)[id]?.plugin?.contents.name ?? line.title
        let before = selection
        switch selection {
        case .plugin(id), .pluginItem(id, _), .line(id): select(nil)
        default: break
        }
        do throws(FlowStoreError) {
            let removal = try await flows.removePlugin(line: id, in: slug)
            selectFirst(in: slug, flows: flows)
            flows.deletions.offer(FlowDeletion(action: .plugin(removal), title: "Removed \(name) from \(flow.name)"))
        } catch {
            if self.selection == nil { select(before) }
            throw error
        }
    }

    private func deleteSet(_ id: String, in slug: String, flows: FlowsStore) async throws(FlowStoreError) {
        let before = selection
        let set = flows.flow(slug)?.set(id)
        removeSet(id, in: slug)
        guard id != FlowsPage.draftID, let set else {
            selectFirst(in: slug, flows: flows)
            return
        }
        do throws(FlowStoreError) {
            let removedSet = try await flows.deleteSet(id, in: slug, keepLines: true)
            selectFirst(in: slug, flows: flows)
            let name = set.name.isEmpty ? "New set" : set.name
            flows.deletions.offer(
                FlowDeletion(action: .set(removedSet), title: "Deleted the set “\(name)”; its lines stay")
            )
        } catch {
            if flows.flow(slug)?.set(id) != nil { removedSets.remove(FlowSetRef(flow: slug, set: id)) }
            if self.selection == nil { select(before) }
            throw error
        }
    }

    private func deleteFile(_ path: String, of line: String, in slug: String, flows: FlowsStore)
        async throws(FlowStoreError)
    {
        guard let shown = flows.flow(slug)?.line(line) else { throw .noSuchLine(flow: slug, line: line) }
        let address = FlowEditorAddress(flow: slug, line: line, file: path)
        let before = selection
        let isOpen = selection == .file(line: line, path: path)
        removedFiles.insert(address)
        if isOpen { select(.line(line)) }
        do throws(FlowStoreError) {
            let trashed = try await flows.deleteSkillFile(path, of: shown, in: slug)
            let name = path.split(separator: "/").last.map(String.init) ?? path
            flows.deletions.offer(
                FlowDeletion(action: .file(trashed), title: "Deleted \(name)", detail: "Moved to the Trash.")
            )
        } catch {
            if case .skill(let skill) = flows.flow(slug)?.line(line)?.kind,
                skill.files.contains(where: { $0.path == path })
            {
                removedFiles.remove(address)
            }
            if isOpen, selection == .line(line) { select(before) }
            throw error
        }
    }

    /// Selects the first skill of flow `slug`, else its first line, when nothing is selected: the
    /// user may have picked something while a deletion was on its way.
    private func selectFirst(in slug: String, flows: FlowsStore) {
        guard selection == nil, let flow = flows.flow(slug) else { return }
        guard let first = FlowsPage.firstSelection(in: FlowsPage.tree(of: flow, dialect: flows.dialect)) else {
            return
        }
        show(first, in: slug)
    }

    /// Takes in an Undo of `deletion` from its notice, whether the page shows or not: what came back is
    /// selected in its flow, that flow shown, and the saves of its fields and editors write again; a
    /// failed one says why under the flow's head.
    package func noteUndo(of deletion: FlowDeletion, failure: FlowStoreError?, dialect: any FlowDialect) {
        if let failure {
            importNote = ImportNote(
                flow: deletion.flow,
                text: FlowsPage.importProblem(failure, action: "undo", dialect: dialect),
                isProblem: true
            )
            return
        }
        switch deletion.action {
        case .line(let line):
            removed.remove(FlowLineRef(flow: line.flow, line: line.id))
            show(.line(line.id), in: line.flow)
        case .set(let set):
            removedSets.remove(FlowSetRef(flow: set.flow, set: set.set.id))
            show(.set(set.set.id), in: set.flow)
        case .file(let file):
            removedFiles.remove(FlowEditorAddress(flow: file.flow, line: file.line, file: file.path))
            show(.file(line: file.line, path: file.path), in: file.flow)
        case .plugin(let removal):
            show(.plugin(removal.line.id), in: removal.line.flow)
        }
    }
}

extension FlowsPage {
    /// What the page selects in `tree` after a deletion: the first skill, else the first line; `nil`
    /// for a tree without lines.
    package static func firstSelection(in tree: [FlowTreeNode]) -> FlowSelection? {
        let lines = tree.flatMap(\.flattened).compactMap { node -> FlowLine? in
            if case .line(let line) = node.item { return line }
            return nil
        }
        let skill = lines.first { line in
            if case .skill = line.kind { return true }
            return false
        }
        return (skill ?? lines.first).map { .line($0.id) }
    }
}

extension FlowsPageState: FlowDeletionsDelegate {
    package func undone(_ deletion: FlowDeletion, failure: FlowStoreError?) {
        noteUndo(of: deletion, failure: failure, dialect: dialect)
    }
}
