import AppKit
import DrakkarModel
import DrakkarState
import Observation

/// A menu opened at the pointer by a right click on the tree.
struct FlowContextMenu: Equatable {
    enum Target: Equatable {
        case line(String)
        case set(String)
        /// A folder of a line's folder.
        case folder(line: String, path: String)
        /// A file of a line's folder, the one with its text among them.
        case file(line: String, path: String)
        /// The earlier versions of a file of a line's folder, opened from its menu.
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

/// What Settings › Flows keeps besides ``FlowsPageState``: the menu at the pointer, Rename's focus; its writes go
/// through ``actions``.
@Observable
final class FlowsPageUI {
    var contextMenu: FlowContextMenu?
    /// The tree row whose name Rename puts the focus in, on the right.
    var renaming: FlowSelection?

    @ObservationIgnored let model: SettingsModel
    /// What the page's controls do, writes one after another.
    @ObservationIgnored let actions: FlowsPageActions

    init(model: SettingsModel) {
        self.model = model
        actions = FlowsPageActions(flows: model.app.flows, state: model.flowsPage) { [weak model] in
            model?.flowsFolder
        }
    }

    var flows: FlowsStore { model.app.flows }
    var state: FlowsPageState { model.flowsPage }

    /// The flow the page shows: the one picked, else the default.
    var shownFlow: Flow? {
        state.flow.flatMap(flows.flow(_:)) ?? flows.defaultFlow
    }

    /// Ends typing in a field or the editor, which saves it before what comes next.
    func endEditing() {
        model.window?.makeFirstResponder(nil)
    }

    // MARK: - History

    /// The items of History: of a line's own text or, for a `file`, of that file.
    func historyItems(file: String? = nil) -> [SettingsMenuItem] {
        let head = SettingsMenuItem(id: "head", label: "Earlier versions", isHeader: true)
        let entries = file == nil ? state.history : actions.fileHistory
        let notes = FlowsPage.historyNotes(entries.map(\.changedBy))
        let rows = entries.enumerated().map { index, entry in
            SettingsMenuItem(id: "\(index)", label: Self.dateText(entry.date), note: notes[index], icon: .history)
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

    /// Restores the version picked in History of the own text of line `line`.
    func restoreVersion(_ id: String, of line: String, in slug: String) {
        actions.restoreVersion(id, of: line, in: slug)
    }

    /// Restores the version picked in History of the file `path` of `line`, which shows; what was typed in the
    /// editor is saved first, as a version of its own.
    func restoreVersion(_ id: String, ofFile path: String, line: String, in slug: String) {
        endEditing()
        actions.restoreVersion(id, ofFile: path, line: line, in: slug)
    }

    // MARK: - Delete

    /// Deletes what `selection` names without asking, offering Undo.
    func delete(_ selection: FlowSelection, in slug: String) {
        endEditing()
        model.openMenu = nil
        actions.delete(selection, in: slug)
    }

    // MARK: - Around

    /// Shows the file or folder of `selection` in Finder.
    func reveal(_ selection: FlowSelection, in flow: Flow) {
        guard let folder = model.flowsFolder?.appending(path: flow.slug) else { return }
        switch selection {
        case .line(let id): model.reveal(folder.appending(path: id))
        case .file(let id, let path): model.reveal(folder.appending(path: id).appending(path: path))
        // Its lines are in the folders of their kinds; what it is stands in flow.json.
        case .set: model.reveal(folder.appending(path: FlowFile.manifestName))
        }
    }
}
