import DrakkarCore
import DrakkarServices
import Foundation

/// The last deletion on Settings › Flows, offered with Undo until another one replaces it or its
/// notice goes.
package struct FlowDeletion: Sendable, Hashable {
    package enum Action: Sendable, Hashable {
        /// A line, a whole skill among them.
        case line(FlowRemovedLine)
        /// A set deleted with its lines left in the flow.
        case set(FlowRemovedSet)
        /// A file of a skill folder moved to the Trash.
        case file(FlowTrashedFile)
        /// A plugin line; the plugin's copy stays until the deletion is no longer offered.
        case plugin(FlowPluginRemoval)
    }

    package var action: Action
    /// The notice's title: `Deleted “Run swift test”`, `Deleted collect.sh`.
    package var title: String
    /// What happened to it, before Undo: `Moved to the Trash.` for a file; `nil` for the rest, which
    /// stays in the flow's history.
    package var detail: String?

    /// The flow it was deleted from, by slug.
    package var flow: String {
        switch action {
        case .line(let line): line.flow
        case .set(let set): set.flow
        case .file(let file): file.flow
        case .plugin(let removal): removal.line.flow
        }
    }
}

/// The file an editor of Settings › Flows writes, fixed when the editor opens: a later selection or
/// tab never redirects its save.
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
        return FlowsPage.tree(
            of: shown,
            waiting: waiting,
            plugins: flows.pluginStatuses(of: flow),
            dialect: flows.dialect
        )
    }

    /// Whether `node` of the tree of `flow` shows its rows: collapsed until the user expands it;
    /// always while the selected row, or a row selected without the tree, is under it.
    package func isExpanded(_ node: FlowTreeNode, in flow: String) -> Bool {
        isExpandedByUser(node, in: flow) || selection.map { node.holds($0.key) } == true
            || revealed.contains { $0.flow == flow && node.holds($0.key) }
    }

    /// Shows or hides the rows of `node`; hiding the selected row selects `node` instead.
    package func toggle(_ node: FlowTreeNode, in flow: String) {
        let key = Self.rowKey(node.id, in: flow)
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
        if isExpandedByUser(node, in: flow) { toggledRows.formSymmetricDifference([key]) }
        if let selection, node.holds(selection.key) { select(node.selection) }
    }

    private func isExpandedByUser(_ node: FlowTreeNode, in flow: String) -> Bool {
        toggledRows.contains(Self.rowKey(node.id, in: flow))
    }

    private static func rowKey(_ row: String, in flow: String) -> String {
        "\(flow)/\(row)"
    }

    /// Moves what keeps a new line's or set's rows expanded to the id its first save gave it.
    func renameShown(_ old: FlowSelection, to new: FlowSelection, in flow: String) {
        guard revealed.remove(ShownRow(flow: flow, key: old.key)) != nil else { return }
        revealed.insert(ShownRow(flow: flow, key: new.key))
    }

    /// Shows `flow` with its first row selected, so no collapsed row opens to show it.
    package func showFlow(_ flow: Flow, flows: FlowsStore) {
        show(FlowsPage.tree(of: flow, dialect: flows.dialect).first?.selection, in: flow.slug)
    }

    // MARK: - Editor

    /// Where the editor of the selection writes in `flow`: the selected line's own text, or the
    /// skill's file open in its tab; `nil` when nothing editable is selected.
    package func editorAddress(in flow: Flow) -> FlowEditorAddress? {
        guard let id = selection?.line else { return nil }
        let line = draft.flatMap { $0.flow == flow.slug && $0.line.id == id ? $0.line : nil } ?? flow.line(id)
        guard let line, !line.isPlugin else { return nil }
        if case .skill(let skill) = line.kind, skill.isFolder, tab != FlowFile.skillFileName {
            return FlowEditorAddress(flow: flow.slug, line: id, file: tab)
        }
        return FlowEditorAddress(flow: flow.slug, line: id)
    }

    /// Whether a save to `address` may be written: not when its line or file was deleted, or the
    /// file renamed, from the page.
    package func mayWrite(_ address: FlowEditorAddress) -> Bool {
        guard !removed.contains(FlowLineRef(flow: address.flow, line: address.line)) else { return false }
        return address.file == nil || !removedFiles.contains(address)
    }

    /// Writes the editor's `text` to `address`, the user's save as the editor loses focus, the
    /// selection or tab changes, or the page goes; nothing when the text is as it was.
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

    /// Adds the empty file `path` to skill `line` of flow `slug` and opens it when the skill is
    /// selected.
    ///
    /// - Throws: `FlowStoreError`; `invalidFilePath`, `fileTaken`.
    package func createFile(_ path: String, of line: String, in slug: String, flows: FlowsStore)
        async throws(FlowStoreError)
    {
        guard let shown = flows.flow(slug)?.line(line) else { throw .noSuchLine(flow: slug, line: line) }
        try await flows.createSkillFile(path, of: shown, in: slug)
        removedFiles.remove(FlowEditorAddress(flow: slug, line: line, file: path))
        if selection?.line == line { selectTab(path) }
    }

    /// Renames the file `path` of skill `line` of flow `slug`; saves to the old name are dropped, and
    /// the file stays open under the new one.
    ///
    /// - Throws: `FlowStoreError`; `invalidFilePath`, `fileTaken`.
    package func renameFile(_ path: String, to newPath: String, of line: String, in slug: String, flows: FlowsStore)
        async throws(FlowStoreError)
    {
        guard let shown = flows.flow(slug)?.line(line) else { throw .noSuchLine(flow: slug, line: line) }
        let old = FlowEditorAddress(flow: slug, line: line, file: path)
        removedFiles.insert(old)
        do throws(FlowStoreError) {
            try await flows.renameSkillFile(path, to: newPath, of: shown, in: slug)
        } catch {
            removedFiles.remove(old)
            throw error
        }
        removedFiles.remove(FlowEditorAddress(flow: slug, line: line, file: newPath))
        if selection?.line == line, tab == path { selectTab(newPath) }
    }

    // MARK: - Delete and Undo

    /// Deletes what `selection` names in flow `slug` without asking, offering Undo: a line (a whole
    /// skill), a set leaving its lines, a plugin, a file of a skill folder; nothing for `SKILL.md` or
    /// a plugin's entry.
    ///
    /// Saves its fields and editors make as they close are dropped. Then the flow's first skill is
    /// selected, else its first line; after a file, the skill's `SKILL.md`. A plugin deleted before
    /// and no longer offered loses its copy.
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
            await offer(FlowDeletion(action: .line(removedLine), title: "Deleted “\(name)”"), flows: flows)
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
            await offer(
                FlowDeletion(action: .plugin(removal), title: "Removed \(name) from \(flow.name)"),
                flows: flows
            )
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
            await offer(
                FlowDeletion(action: .set(removedSet), title: "Deleted the set “\(name)”; its lines stay"),
                flows: flows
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
        let beforeTab = tab
        let main = FlowSelection.file(line: line, path: FlowFile.skillFileName)
        removedFiles.insert(address)
        if selection?.line == line { select(main) }
        do throws(FlowStoreError) {
            let trashed = try await flows.deleteSkillFile(path, of: shown, in: slug)
            let name = path.split(separator: "/").last.map(String.init) ?? path
            await offer(
                FlowDeletion(action: .file(trashed), title: "Deleted \(name)", detail: "Moved to the Trash."),
                flows: flows
            )
        } catch {
            if case .skill(let skill) = flows.flow(slug)?.line(line)?.kind,
                skill.files.contains(where: { $0.path == path })
            {
                removedFiles.remove(address)
            }
            if self.selection == main {
                select(before)
                selectTab(beforeTab)
            }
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

    /// Offers Undo of `deletion` in place of the one before; a plugin no longer offered loses its copy,
    /// unless `deletion` removes the same plugin from another flow: its own Undo still needs the copy.
    private func offer(_ deletion: FlowDeletion, flows: FlowsStore) async {
        let replaced = lastDeletion
        lastDeletion = deletion
        guard case .plugin(let removal) = replaced?.action else { return }
        if case .plugin(let next) = deletion.action, next.plugin == removal.plugin { return }
        await flows.finishRemoval(removal)
    }

    /// Takes the Undo offer down, as its notice is closed or goes; a removed plugin then loses its
    /// copy when no flow loads it.
    package func dismissDeletion(flows: FlowsStore) async {
        guard let deletion = lastDeletion else { return }
        lastDeletion = nil
        if case .plugin(let removal) = deletion.action { await flows.finishRemoval(removal) }
    }

    /// Brings the last deletion back and selects it in its flow, showing that flow.
    ///
    /// A line comes back at its place (a skill with its folder) allowed as Revert allows, a set with
    /// the lines it left, a file from the Trash, a plugin with its record and copy.
    ///
    /// - Throws: `FlowStoreError`; `changedSince` when its id is taken again or the Trash no longer
    ///   holds the file. The offer is gone either way.
    package func undoDeletion(flows: FlowsStore) async throws(FlowStoreError) {
        guard let deletion = lastDeletion else { return }
        lastDeletion = nil
        switch deletion.action {
        case .line(let line):
            try await flows.restoreLine(line)
            removed.remove(FlowLineRef(flow: line.flow, line: line.id))
            show(.line(line.id), in: line.flow)
        case .set(let set):
            try await flows.restoreSet(set)
            removedSets.remove(FlowSetRef(flow: set.flow, set: set.set.id))
            show(.set(set.set.id), in: set.flow)
        case .file(let file):
            guard let shown = flows.flow(file.flow)?.line(file.line) else {
                throw .noSuchLine(flow: file.flow, line: file.line)
            }
            try await flows.restoreSkillFile(file, of: shown)
            removedFiles.remove(FlowEditorAddress(flow: file.flow, line: file.line, file: file.path))
            show(.file(line: file.line, path: file.path), in: file.flow)
        case .plugin(let removal):
            do throws(FlowStoreError) {
                try await flows.undoRemoval(removal)
            } catch {
                await flows.finishRemoval(removal)
                throw error
            }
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
