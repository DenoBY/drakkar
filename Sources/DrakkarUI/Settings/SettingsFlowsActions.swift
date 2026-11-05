import AppKit
import DrakkarCore
import DrakkarState
import Observation
import os

/// A menu opened at the pointer by a right click on the tree.
struct FlowContextMenu: Equatable {
    enum Target: Equatable {
        case line(String)
        case set(String)
        /// A folder of a skill folder.
        case folder(line: String, path: String)
        /// A file of a skill folder, `SKILL.md` among them.
        case file(line: String, path: String)
        /// The earlier versions of a file of a skill folder, opened from its menu.
        case history(line: String, path: String)
    }

    var target: Target
    /// Where the click was, in the page.
    var point: CGPoint

    /// The row's selection in the tree; `nil` for a folder, which has none, and for a file's versions.
    var selection: FlowSelection? {
        switch target {
        case .line(let id): .line(id)
        case .set(let id): .set(id)
        case .file(let line, let path): .file(line: line, path: path)
        case .folder, .history: nil
        }
    }
}

/// What Settings › Flows keeps besides ``FlowsPageState``: the menu at the pointer, Rename's focus;
/// and what its controls do, writes one after another.
@Observable
final class FlowsPageUI {
    var contextMenu: FlowContextMenu?
    /// The tree row whose name Rename puts the focus in, on the right.
    var renaming: FlowSelection?
    /// The set + Add puts a new line in when opened from the set's menu.
    var addTarget: String?
    /// Earlier versions of a file of a skill, for History.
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
                state.showNew(copy, in: slug)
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

    /// Loads History of line `line`, or of its file `file`.
    func loadHistory(of line: String, file: String? = nil, in slug: String) {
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

    /// The items of History: of a line's own text or, for a `file`, of that file.
    func historyItems(file: String? = nil) -> [SettingsMenuItem] {
        let head = SettingsMenuItem(id: "head", label: "Earlier versions", isHeader: true)
        let rows: [SettingsMenuItem]
        if file != nil {
            let notes = FlowsPage.historyNotes(fileHistory.map(\.changedBy))
            rows = fileHistory.enumerated().map { index, entry in
                SettingsMenuItem(
                    id: "\(index)",
                    label: Self.dateText(entry.date),
                    note: notes[index],
                    icon: FlowIcon.history
                )
            }
        } else {
            let notes = FlowsPage.historyNotes(state.history.map(\.changedBy))
            rows = state.history.enumerated().map { index, entry in
                SettingsMenuItem(
                    id: "\(index)",
                    label: Self.dateText(entry.date),
                    note: entry.line == nil ? "no longer reads" : notes[index],
                    isEnabled: entry.line != nil,
                    icon: FlowIcon.history
                )
            }
        }
        guard !rows.isEmpty else {
            return [head, SettingsMenuItem(id: "none", label: "No earlier versions", isEnabled: false)]
        }
        return [head] + rows
    }

    private static func dateText(_ date: Date?) -> String {
        guard let date else { return "An earlier version" }
        return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    /// The line's own text as the version picked in History had it.
    private func version(_ id: String) -> FlowLine? {
        guard let index = Int(id), state.history.indices.contains(index) else { return nil }
        return state.history[index].line
    }

    /// Restores the version picked in History of the own text of line `line`.
    func restoreVersion(_ id: String, of line: String, in slug: String) {
        if let old = version(id) { restore(old, of: line, in: slug) }
    }

    /// Restores the version picked in History of the file `path` of skill `line`, which shows; what was typed in the
    /// editor is saved first, as a version of its own.
    func restoreVersion(_ id: String, ofFile path: String, line: String, in slug: String) {
        endEditing()
        guard path != FlowFile.skillFileName else {
            // Taken first: showing the file drops what History read.
            guard let old = version(id) else { return }
            state.showFile(path, of: line)
            restore(old, of: line, in: slug)
            return
        }
        guard let index = Int(id), fileHistory.indices.contains(index) else { return }
        let text = fileHistory[index].text
        saves.run { [self] in
            await perform("save", line: line) { [state, flows] in
                try await state.restoreFile(text, path: path, of: line, in: slug, flows: flows)
            }
        }
    }

    // MARK: - Files

    /// Gives the file of naming `id` the name typed, after the writes before it; a new empty file opens.
    func applyFileName(_ id: UUID, in slug: String) {
        guard let naming = state.fileNaming, naming.id == id else { return }
        saves.run { [self] in
            await perform(naming.path == nil ? "add" : "rename", line: naming.line) { [state, flows] in
                try await state.applyFileName(id, in: slug, flows: flows)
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

    // MARK: - Delete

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

    /// Whether the line is a skill with a folder for its files.
    var isSkillFolder: Bool {
        if case .skill(let skill) = kind { return skill.isFolder }
        return false
    }
}
