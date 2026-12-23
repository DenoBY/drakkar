import DrakkarModel
import Foundation
import Observation

/// Runs a page's writes one after another, so each builds on what the one before wrote: a name typed and then an
/// About must not undo the name.
package final class FlowSaveQueue {
    private var last: Task<Void, Never>?

    package init() {}

    /// Runs `work` once the writes queued before it are done.
    ///
    /// - Returns: The write, done once `work` is.
    @discardableResult
    package func run(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = last
        let task = Task {
            await previous?.value
            await work()
        }
        last = task
        return task
    }
}

/// What the controls of Settings › Flows do to the flow shown: its lines, sets and the files of its skills, written
/// one after another; a failure shows why on the right.
///
/// Each write returns its work, done once it is written.
@Observable
package final class FlowsPageActions {
    /// Earlier versions of a file of a skill, for History.
    package private(set) var fileHistory: [FlowFileHistoryEntry] = []

    @ObservationIgnored package let flows: FlowsStore
    @ObservationIgnored package let state: FlowsPageState
    /// The `flows/` folder, named by a failure to write in it.
    @ObservationIgnored private let flowsFolder: () -> URL?
    @ObservationIgnored private let saves = FlowSaveQueue()
    private static let log = DrakkarLog(.flows)

    /// - Parameters:
    ///   - flows: The flows.
    ///   - state: What the page shows.
    ///   - flowsFolder: The `flows/` folder, named by a failure to write in it.
    package init(flows: FlowsStore, state: FlowsPageState, flowsFolder: @escaping () -> URL?) {
        self.flows = flows
        self.state = state
        self.flowsFolder = flowsFolder
    }

    // MARK: - Lines

    /// Line `id` of `flow` as it is now: the flow's, or the new line while it is not saved.
    package func line(_ id: String, in flow: Flow) -> FlowLine? {
        if let line = flow.line(id) { return line }
        guard let draft = state.draft, draft.flow == flow.slug, id == FlowsPage.draftID || draft.line.id == id
        else { return nil }
        return flow.line(draft.line.id) ?? draft.line
    }

    /// Saves `edit` of line `id` of flow `slug`, applied to the line as it is when its turn comes.
    ///
    /// Only a change of what the line runs allows it to run: a line waiting for Allow stays waiting
    /// when its name, switch, time limit or trigger changes; see `FlowsPage.approves`.
    @discardableResult
    package func change(
        _ id: String,
        in slug: String,
        _ edit: @escaping (inout FlowLine) -> Void
    ) -> Task<Void, Never> {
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
    @discardableResult
    package func saveText(_ text: String, at address: FlowEditorAddress, shown: FlowLine) -> Task<Void, Never> {
        saves.run { [self] in
            await perform("save", line: address.line) { [state, flows] in
                try await state.saveText(text, at: address, shown: shown, flows: flows)
            }
        }
    }

    /// Allows the line the page shows to run, if it still runs what it showed.
    @discardableResult
    package func allow(_ shown: FlowLine, in slug: String) -> Task<Void, Never> {
        saves.run { [self] in
            await perform("allow", line: shown.id) { [flows] in
                try await flows.approveLine(shown.id, in: slug, as: shown)
            }
        }
    }

    @discardableResult
    package func allow(_ shown: FlowRequest, over line: FlowLine) -> Task<Void, Never> {
        saves.run { [self] in
            await perform("allow", line: line.id) { [flows] in try await flows.allow(shown, over: line) }
        }
    }

    @discardableResult
    package func decline(_ shown: FlowRequest) -> Task<Void, Never> {
        saves.run { [self] in
            await perform("decline", line: shown.change.line) { [flows] in try await flows.decline(shown) }
        }
    }

    /// Adds a copy of line `id` after the flow's lines and selects it; a line waiting for Allow
    /// copies as waiting.
    @discardableResult
    package func duplicate(_ id: String, in slug: String) -> Task<Void, Never> {
        saves.run { [self] in
            guard let flow = flows.flow(slug), let original = flow.line(id), !original.isPluginLine else { return }
            let copy = FlowsPage.duplicate(original, in: flow, reserved: flows.reservedNames)
            let approves = !flows.isAwaitingApproval(id, in: slug)
            let adder = flows.request(about: id, in: slug).flatMap { $0.change.isAddition ? $0.author : nil }
            await perform("duplicate", line: id) { [flows, state] in
                if let adder {
                    try await flows.ask(FlowRequest(by: adder, .init(flow: slug, line: copy.id, kind: .add(copy))))
                } else {
                    try await flows.saveLine(copy, in: slug, approvedByUser: approves)
                }
                state.showNew(copy, in: slug)
            }
        }
    }

    /// Brings back an earlier version of line `line` from History, never allowing it: it runs only
    /// if that exact text was allowed before.
    @discardableResult
    package func restore(_ version: FlowLine, of line: String, in slug: String) -> Task<Void, Never> {
        saves.run { [self] in
            guard let flow = flows.flow(slug), flow.line(line) != nil else { return }
            var old = version
            old.id = line
            await perform("save", line: line) { [flows] in
                try await flows.saveLine(old, in: slug, approvedByUser: false)
            }
        }
    }

    /// Loads History of line `line`, or of its file `file`; what comes after another line or file opened is dropped.
    @discardableResult
    package func loadHistory(of line: String, file: String? = nil, in slug: String) -> Task<Void, Never> {
        state.history = []
        fileHistory = []
        return Task { [state, flows] in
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

    /// The line's own text as the version picked in History had it, by its place in the list.
    package func version(_ id: String) -> FlowLine? {
        guard let index = Int(id), state.history.indices.contains(index) else { return nil }
        return state.history[index].line
    }

    /// Restores the version picked in History of the own text of line `line`.
    package func restoreVersion(_ id: String, of line: String, in slug: String) {
        if let old = version(id) { restore(old, of: line, in: slug) }
    }

    /// Restores the version picked in History of the file `path` of skill `line`, which shows.
    package func restoreVersion(_ id: String, ofFile path: String, line: String, in slug: String) {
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
    @discardableResult
    package func applyFileName(_ id: UUID, in slug: String) -> Task<Void, Never>? {
        guard let naming = state.fileNaming, naming.id == id else { return nil }
        return saves.run { [self] in
            await perform(naming.path == nil ? "add" : "rename", line: naming.line) { [state, flows] in
                try await state.applyFileName(id, in: slug, flows: flows)
            }
        }
    }

    // MARK: - Sets

    /// Saves `edit` of set `id` of flow `slug`; a new set gets its id from its name first, and the line
    /// New set… was picked in moves into it.
    @discardableResult
    package func changeSet(
        _ id: String,
        in slug: String,
        _ edit: @escaping (inout FlowSet) -> Void
    ) -> Task<Void, Never> {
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
    @discardableResult
    package func delete(_ selection: FlowSelection, in slug: String) -> Task<Void, Never> {
        saves.run { [self] in
            let id = selection.line ?? selection.key
            await perform("delete", line: id) { [state, flows] in
                try await state.delete(selection, in: slug, flows: flows)
            }
        }
    }

    // MARK: - Plugins

    /// Allows the plugin the page shows; one with a link out of its copy is copied again and asked about.
    @discardableResult
    package func allowPlugin(_ plugin: ImportedFlowPlugin, line: String, in slug: String) -> Task<Void, Never>? {
        guard plugin.contents == plugin.contents.withoutLinkNotes else {
            let dialogs = FlowDialogActions(flows: flows, state: state, flowsFolder: flowsFolder())
            return dialogs.allowPlugin(plugin, in: slug)
        }
        return Task { [self] in
            await perform("allow", line: line) { [flows] in try await flows.allowPlugin(plugin) }
        }
    }

    /// Pulls a git plugin again.
    @discardableResult
    package func updatePlugin(_ slug: String, line id: String) -> Task<Void, Never> {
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

    /// Runs a change of line `id` (or `set/<id>`); a failure shows why on the right.
    private func perform(_ action: String, line id: String, _ work: @escaping () async throws -> Void) async {
        do {
            try await work()
            if state.problem?.line == id { state.problem = nil }
        } catch {
            Self.log.error("Flow \(action) failed", error: error)
            state.problem = FlowsPage.problem(error, action: action, line: id, flowsFolder: flowsFolder())
        }
    }
}

extension FlowLine {
    /// Whether the line loads an imported plugin.
    package var isPluginLine: Bool {
        if case .plugin = kind { return true }
        return false
    }

    /// Whether the line is a skill with a folder for its files.
    package var isSkillFolder: Bool {
        if case .skill(let skill) = kind { return skill.isFolder }
        return false
    }
}

extension FlowProblem {
    /// The ``line`` of a failed change of set `id`.
    package static func setLine(_ id: String) -> String { "set/" + id }
}
