import AppKit
import DrakkarModel
import DrakkarState
import Observation

/// A menu opened at the pointer by a right click on the tree or on a file's tab.
struct FlowContextMenu: Equatable {
    enum Target: Equatable {
        case line(String)
        case group(String)
        /// A file of a line's folder, the one with its text among them.
        case file(line: String, path: String)

        /// The ``FlowSelection/key`` of the line it is about; `nil` for a group or a file, which ⌫ leaves to its menu.
        var row: String? {
            if case .line(let id) = self { FlowSelection.line(id).key } else { nil }
        }

        var menu: String {
            switch self {
            case .line: FlowMenu.lineContext
            case .group: FlowMenu.groupContext
            case .file: FlowMenu.fileContext
            }
        }
    }

    var target: Target
    /// Where the click was, in the page.
    var point: CGPoint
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

    var historyItems: [SettingsMenuItem] {
        let head = SettingsMenuItem(id: "head", label: "Earlier versions", isHeader: true)
        let entries = state.history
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

    /// Restores the version picked in History of the file of `line` that shows; what was typed in the editor is saved
    /// first, as a version of its own.
    func restoreVersion(_ id: String, of line: FlowLine, in slug: String) {
        endEditing()
        actions.restoreVersion(id, of: line, in: slug)
    }

    // MARK: - Menu at the pointer

    func openMenu(of target: FlowContextMenu.Target, at point: CGPoint) {
        endEditing()
        contextMenu = FlowContextMenu(target: target, point: point)
        model.openMenu = target.menu
    }

    // MARK: - Ask

    /// Opens a new session of the agent in the Scratch window with the line named in its prompt: the user says what to
    /// change and sends it.
    func askAgent(toChange line: FlowLine, in flow: Flow) {
        endEditing()
        model.app.scratch.ask(FlowsPage.question(about: line, in: flow))
    }

    // MARK: - Delete

    /// Deletes what `selection` names without asking, offering Undo.
    func delete(_ selection: FlowSelection, in slug: String) {
        endEditing()
        model.openMenu = nil
        actions.delete(selection, in: slug)
    }

    func deleteFile(_ path: String, of line: String, in slug: String) {
        endEditing()
        actions.deleteFile(path, of: line, in: slug)
    }

    // MARK: - Around

    func reveal(file path: String, of line: String, in flow: Flow) {
        guard let folder = model.flowsFolder?.appending(path: flow.slug) else { return }
        model.reveal(folder.appending(path: line).appending(path: path))
    }

    /// Shows the file or folder of `selection` in Finder.
    func reveal(_ selection: FlowSelection, in flow: Flow) {
        guard let folder = model.flowsFolder?.appending(path: flow.slug) else { return }
        switch selection {
        case .line(let id): model.reveal(folder.appending(path: id))
        // Its lines are in the folders of their kinds; what it is stands in flow.json.
        case .group: model.reveal(folder.appending(path: FlowFile.manifestName))
        }
    }

    // MARK: - Export and Import

    func exportFlow(_ flow: Flow) {
        let panel = Self.folderPanel(prompt: "Export", message: "The folder of “\(flow.name)” goes here")
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        model.flowDialogs.exportFlow(flow.slug, into: folder) { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    }

    func importFlow() {
        let panel = Self.folderPanel(prompt: "Import", message: "The folder of a flow, as Export made it")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        model.flowDialogs.importFlow(from: folder, shown: shownFlow?.slug)
    }

    private static func folderPanel(prompt: String, message: String) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = prompt
        panel.message = message
        panel.directoryURL = FinderPaths.panelStart(nil)
        return panel
    }
}
