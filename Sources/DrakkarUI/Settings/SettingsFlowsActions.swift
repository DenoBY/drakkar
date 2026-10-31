import AppKit
import DrakkarCore
import DrakkarState
import Observation
import os

/// A menu opened at the pointer by a right click on the tree or a tab.
struct FlowContextMenu: Equatable {
    enum Target: Equatable {
        case line(String)
        case set(String)
        /// A file of a skill folder, `SKILL.md` among them.
        case file(line: String, path: String)
    }

    var target: Target
    /// Where the click was, in the page.
    var point: CGPoint
}

/// A file of a skill being named in its tab: a new one, or one renamed.
struct FlowFileNaming: Equatable {
    var line: String
    /// The file renamed; `nil` for a new one.
    var path: String?
}

/// What Settings › Flows keeps besides ``FlowsPageState``: the menu at the pointer, a name being
/// typed in a tab, Rename's focus; and what its controls do, writes one after another.
@Observable
final class FlowsPageUI {
    var contextMenu: FlowContextMenu?
    /// The tree row whose name Rename puts the focus in, on the right.
    var renaming: FlowSelection?
    var fileNaming: FlowFileNaming?
    /// The set + Add puts a new line in when opened from the set's menu.
    var addTarget: String?
    /// Earlier versions of the open file of a skill, for History.
    var fileHistory: [FlowFileHistoryEntry] = []

    @ObservationIgnored let model: SettingsModel
    @ObservationIgnored private let saves = FlowSaveQueue()
    private static let log = Logger(subsystem: "dev.drakkar", category: "flows")

    init(model: SettingsModel) {
        self.model = model
    }

    var flows: FlowsStore { model.app.flows }
    var state: FlowsPageState { model.flowsPage }

    /// The flow the page shows: the one picked, else the default.
    var shownFlow: Flow? {
        state.flow.flatMap(flows.flow(_:)) ?? flows.defaultFlow
    }

    /// Ends typing in a field or the editor, which saves it before what comes next.
    func endEditing() {
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    // MARK: - Lines

    /// Line `id` of `flow` as it is now: the flow's, or the new line while it is not saved.
    func line(_ id: String, in flow: Flow) -> FlowLine? {
        if let line = flow.line(id) { return line }
        guard let draft = state.draft, draft.flow == flow.slug, id == FlowsPage.draftID || draft.line.id == id
        else { return nil }
        return flow.line(draft.line.id) ?? draft.line
    }

    /// Saves `edit` of line `id` of flow `slug`, applied to the line as it is when its turn comes.
    ///
    /// Only a change of what the line runs allows it to run: a line waiting for Allow stays waiting
    /// when its name, switch, time limit or trigger changes; see `FlowsPage.approves`.
    func change(_ id: String, in slug: String, _ edit: @escaping (inout FlowLine) -> Void) {
        saves.run { [self] in
            guard let flow = flows.flow(slug), let current = line(id, in: flow) else { return }
            var next = current
            edit(&next)
            guard next != current, let saved = state.lineToSave(next, in: flow) else { return }
            let approves = FlowsPage.approves(
                saved,
                replacing: flow.line(saved.id),
                inFlow: slug,
                wasWaiting: flows.isAwaitingApproval(saved.id, in: slug),
                loading: flows.loading
            )
            await perform("save", line: saved.id) { [flows] in
                try await flows.saveLine(saved, in: slug, approvedByUser: approves)
            }
        }
    }

    /// Writes the editor's `text` to `address`, after the writes before it.
    func saveText(_ text: String, at address: FlowEditorAddress, shown: FlowLine) {
        saves.run { [self] in
            await perform("save", line: address.line) { [state, flows] in
                try await state.saveText(text, at: address, shown: shown, flows: flows)
            }
        }
    }

    /// Allows the line the page shows to run, if it still runs what it showed.
    func allow(_ shown: FlowLine, in slug: String) {
        saves.run { [self] in
            await perform("allow", line: shown.id) { [flows] in
                try await flows.approveLine(shown.id, in: slug, as: shown)
            }
        }
    }

    /// Adds a copy of line `id` after the flow's lines and selects it; a line waiting for Allow
    /// copies as waiting.
    func duplicate(_ id: String, in slug: String) {
        saves.run { [self] in
            guard let flow = flows.flow(slug), let original = flow.line(id), !original.isPluginLine else { return }
            let copy = FlowsPage.duplicate(original, in: flow, reserved: flows.reservedNames)
            let approves = !flows.isAwaitingApproval(id, in: slug)
            await perform("duplicate", line: id) { [flows, state] in
                try await flows.saveLine(copy, in: slug, approvedByUser: approves)
                state.show(.line(copy.id), in: slug)
            }
        }
    }

    /// Brings back an earlier version of line `line` from History, never allowing it: it runs only
    /// if that exact text was allowed before.
    func restore(_ version: FlowLine, of line: String, in slug: String) {
        saves.run { [self] in
            guard let flow = flows.flow(slug), flow.line(line) != nil else { return }
            var old = version
            old.id = line
            await perform("save", line: line) { [flows] in
                try await flows.saveLine(old, in: slug, approvedByUser: false)
            }
        }
    }

    /// Brings back an earlier text of the file `path` of skill `line`, as ``restore(_:of:in:)`` does.
    func restore(_ text: String, file path: String, of line: String, in slug: String) {
        saves.run { [self] in
            guard let shown = flows.flow(slug)?.line(line) else { return }
            await perform("save", line: line) { [flows] in
                try await flows.saveSkillFile(path, data: Data(text.utf8), of: shown, in: slug, approvedByUser: false)
            }
        }
    }

    /// Loads History of the open file of line `line`.
    func loadHistory(of line: String, file: String?, in slug: String) {
        state.history = []
        fileHistory = []
        Task { [state, flows] in
            if let file {
                let entries = await flows.history(ofFile: file, line: line, in: slug)
                // Re-check after await: another line or file may be open by now.
                guard state.openLine == line, state.tab == file else { return }
                fileHistory = entries
            } else {
                let entries = await flows.history(of: line, in: slug)
                guard state.openLine == line else { return }
                state.history = entries
            }
        }
    }

    // MARK: - Files

    /// Adds the empty file `name` to skill `line` and opens it.
    func createFile(_ name: String, of line: String, in slug: String) {
        saves.run { [self] in
            await perform("add", line: line) { [state, flows] in
                try await state.createFile(name, of: line, in: slug, flows: flows)
            }
        }
    }

    /// Renames the file `path` of skill `line` to `name`.
    func renameFile(_ path: String, to name: String, of line: String, in slug: String) {
        saves.run { [self] in
            await perform("rename", line: line) { [state, flows] in
                try await state.renameFile(path, to: name, of: line, in: slug, flows: flows)
            }
        }
    }

    // MARK: - Sets

    /// Saves `edit` of set `id` of flow `slug`; a new set gets its id from its name first, and the line
    /// New set… was picked in moves into it.
    func changeSet(_ id: String, in slug: String, _ edit: @escaping (inout FlowSet) -> Void) {
        saves.run { [self] in
            guard let flow = flows.flow(slug) else { return }
            let draft = state.setDraft.flatMap {
                $0.flow == slug && ($0.set.id == id || id == FlowsPage.draftID) ? $0.set : nil
            }
            guard let current = flow.set(id) ?? draft.flatMap({ flow.set($0.id) ?? $0 }) else { return }
            var next = current
            edit(&next)
            guard next != current, let save = state.setToSave(next, in: flow) else { return }
            let moving = save.moving.flatMap(flow.line)
            await perform("save", line: FlowProblem.setLine(save.set.id)) { [flows] in
                try await flows.saveSet(save.set, in: slug)
                if var line = moving {
                    line.set = save.set.id
                    try await flows.saveLine(line, in: slug, approvedByUser: false)
                }
            }
        }
    }

    // MARK: - Delete and Undo

    /// Deletes what `selection` names without asking, offering Undo.
    func delete(_ selection: FlowSelection, in slug: String) {
        endEditing()
        model.openMenu = nil
        saves.run { [self] in
            let id = selection.line ?? selection.key
            await perform("delete", line: id) { [state, flows] in
                try await state.delete(selection, in: slug, flows: flows)
            }
        }
    }

    func undoDeletion() {
        saves.run { [self] in
            let flow = state.lastDeletion?.flow
            do {
                try await state.undoDeletion(flows: flows)
            } catch {
                Self.log.error("Flow undo failed: \(String(describing: error), privacy: .private)")
                guard let flow else { return }
                state.importNote = .init(
                    flow: flow,
                    text: FlowsPage.importProblem(error, action: "undo", dialect: flows.dialect),
                    isProblem: true
                )
            }
        }
    }

    /// Takes down the Undo notice of `deletion` once the writes before it, Undo among them, are done.
    ///
    /// A removed plugin then loses its copy when no flow loads it. An offer that came since stays.
    func dismissDeletion(_ deletion: FlowDeletion?) {
        saves.run { [state, flows] in
            guard let deletion, state.lastDeletion == deletion else { return }
            await state.dismissDeletion(flows: flows)
        }
    }

    // MARK: - Plugins

    /// Allows the plugin the page shows; one with a link out of its copy is copied again and asked about.
    func allowPlugin(_ plugin: ImportedFlowPlugin, line: String, in slug: String) {
        guard plugin.contents == plugin.contents.withoutLinkNotes else {
            model.allowPlugin(plugin, in: slug)
            return
        }
        Task { [self] in
            await perform("allow", line: line) { [flows] in try await flows.allowPlugin(plugin) }
        }
    }

    /// Pulls a git plugin again.
    func updatePlugin(_ slug: String, line id: String) {
        Task { [self] in
            do {
                try await flows.updatePlugin(slug)
                if state.problem?.line == id { state.problem = nil }
            } catch {
                state.problem = FlowProblem(
                    line: id,
                    text: "Couldn’t update: " + FlowsPage.importProblem(error, action: "update", dialect: flows.dialect)
                )
            }
        }
    }

    // MARK: - Around

    /// Opens a tab of the agent about `target`, noted under the page's head.
    func editWithAgent(_ target: FlowEditTarget, in slug: String) {
        endEditing()
        model.openMenu = nil
        model.edit(target, in: slug, with: FlowEditor.agent)
    }

    /// Shows the file or folder of `selection` in Finder.
    func reveal(_ selection: FlowSelection, in flow: Flow) {
        guard let folder = model.flowsFolder?.appending(path: flow.slug) else { return }
        switch selection {
        case .line(let id):
            guard let line = flow.line(id) else { return }
            model.reveal(folder.appending(path: flow.itemPath(of: line)))
        case .file(let id, let path):
            guard let line = flow.line(id) else { return }
            model.reveal(folder.appending(path: flow.itemPath(of: line)).appending(path: path))
        case .set(let id):
            model.reveal(folder.appending(path: id))
        case .plugin, .pluginItem:
            break
        }
    }

    /// Runs a change of line `id` (or `set/<id>`); a failure shows why on the right.
    func perform(_ action: String, line id: String, _ work: @escaping () async throws -> Void) async {
        do {
            try await work()
            if state.problem?.line == id { state.problem = nil }
        } catch {
            Self.log.error("Flow \(action, privacy: .public) failed: \(String(describing: error), privacy: .private)")
            state.problem = FlowsPage.problem(error, action: action, line: id, flowsFolder: model.flowsFolder)
        }
    }
}

extension FlowLine {
    /// Whether the line loads an imported plugin.
    var isPluginLine: Bool {
        if case .plugin = kind { return true }
        return false
    }
}
