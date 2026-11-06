import DrakkarCore
import DrakkarState
import SwiftUI
import os

/// A folder's row in the list of Settings › Connections: chevron, its outline, its name and how many connections it
/// holds; a click shows or hides them, a right click opens its menu, a connection dropped on it moves in.
struct ConnectionFolderRow: View {
    var model: SettingsModel
    var name: String
    var count: Int
    var isExpanded: Bool
    @Environment(\.settingsFonts) private var fonts

    private var state: ConnectionsPageState { model.connectionsPage }
    private var isDropTarget: Bool { state.dropTarget == .folder(name) }

    var body: some View {
        let chevron = isExpanded ? Icon.chevronDown : Icon.chevronRight
        HStack(spacing: 0) {
            SettingsIcon(data: chevron.pathData)
                .icon(
                    size: FlowsSettingsMetrics.chevron,
                    color: Theme.Color.textMuted.color,
                    lineWidth: chevron.strokeWidth
                )
                .frame(width: FlowsSettingsMetrics.chevron)
                .padding(.trailing, FlowsSettingsMetrics.chevronGap)
            SettingsIcon(data: Icon.folder.pathData)
                .icon(size: FilesMetrics.treeIcon, color: Theme.Color.textMuted.color)
                .padding(.trailing, FileIcon.nameGap)
            Text(name)
                .font(fonts.field)
                .foregroundStyle(Theme.Color.textBody.color)
                .lineLimit(1)
                .truncationMode(.tail)
            // The count stands at the row's right edge, as a set's in Settings › Flows.
            Spacer(minLength: DesignTokens.Space.s8)
            Text("\(count)")
                .font(fonts.monoSmall)
                .foregroundStyle(Theme.Color.textMuted.color)
        }
        .padding(.leading, ConnectionsMetrics.rowInsets.leading)
        .padding(.trailing, ConnectionsMetrics.rowInsets.trailing)
        .frame(
            maxWidth: .infinity,
            minHeight: FlowsSettingsMetrics.rowHeight,
            maxHeight: FlowsSettingsMetrics.rowHeight,
            alignment: .leading
        )
        .background {
            RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
                .fill(isDropTarget ? Theme.Color.surfaceSelectedInactive.color : .clear)
        }
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.accent.color)
            }
        }
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .onTapGesture(perform: toggle)
        .overlay {
            GeometryReader { geometry in
                FlowRowMenuArea(label: "Menu for \(name)") { point in
                    let origin = geometry.frame(in: .named(SettingsConnectionsPage.space)).origin
                    state.contextMenu = ConnectionContextMenu(
                        target: .folder(name),
                        point: CGPoint(x: origin.x + point.x, y: origin.y + point.y)
                    )
                    model.openMenu = ConnectionMenu.row
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(isExpanded ? "expanded, \(count)" : "collapsed, \(count)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { toggle() }
        .modifier(FolderRowDrop(model: model, folder: name, key: "folder \(name)"))
    }

    private func toggle() {
        model.openMenu = nil
        state.toggle(folder: name)
    }
}

/// The name of a new or renamed folder, typed in its row of the list.
struct ConnectionFolderNameRow: View {
    var model: SettingsModel
    var naming: ConnectionFolderNaming

    private var state: ConnectionsPageState { model.connectionsPage }

    var body: some View {
        SettingsTreeNameRow(
            name: Binding(get: { state.folderNaming?.name ?? "" }, set: { state.typeFolderName($0) }),
            isNew: naming.folder == nil,
            problem: naming.problem,
            leading: ConnectionsMetrics.rowInsets.leading,
            isFolder: true,
            give: { model.applyConnectionFolderName(naming.id) },
            cancel: { state.folderNaming = nil }
        )
        // Opened again, the field takes the focus again.
        .id(naming.id)
    }
}

/// Takes a connection dropped on a row into the row's folder; a row outside folders leaves it to the list's own drop.
struct FolderRowDrop: ViewModifier {
    var model: SettingsModel
    var folder: String?
    /// Names the drop zone, one per row.
    var key: String

    func body(content: Content) -> some View {
        if let folder {
            content.connectionDrop(model: model, target: .folder(folder), key: key)
        } else {
            content
        }
    }
}

extension View {
    /// Takes connections dropped here to `target`, and says while a drag is over it.
    func connectionDrop(model: SettingsModel, target: ConnectionDropTarget, key: String) -> some View {
        dropDestination(for: String.self) { names, _ in
            model.connectionsPage.endDrop()
            return model.dropConnections(names, on: target)
        } isTargeted: { isOver in
            model.connectionsPage.noteDrop(over: target, key: key, isOver: isOver)
        }
    }
}

extension SettingsModel {
    private static let foldersLog = Logger(subsystem: "dev.drakkar", category: "connections")

    /// Opens the name field of a new folder, which takes `connection` when one is given.
    package func newConnectionFolder(moving connection: String? = nil) {
        connectionsPage.folderNaming = ConnectionFolderNaming(moving: connection)
    }

    /// Gives the folder the name typed; a blank or unchanged name closes the field, one another folder has stays
    /// with the reason.
    func applyConnectionFolderName(_ id: UUID) {
        let state = connectionsPage
        let store = app.connections
        guard let naming = state.folderNaming, naming.id == id else { return }
        guard let name = ConnectionFolder.cleanName(naming.name), name != naming.folder else {
            state.folderNaming = nil
            return
        }
        if let problem = ConnectionsPage.folderNameProblem(
            name,
            renaming: naming.folder,
            folders: store.snapshot.folders
        ) {
            state.folderNaming?.problem = problem
            return
        }
        state.folderNaming = nil
        Task {
            do throws(AutomationActionError) {
                if let old = naming.folder {
                    try await store.renameFolder(old, to: name)
                    if state.collapsedFolders.remove(old) != nil { state.collapsedFolders.insert(name) }
                } else {
                    try await store.addFolder(name, moving: naming.moving)
                }
            } catch {
                // The field comes back with what was typed, as a name refused before the change would.
                state.folderNaming = ConnectionFolderNaming(
                    folder: naming.folder,
                    moving: naming.moving,
                    name: name,
                    problem: error.description
                )
            }
        }
    }

    /// Moves a connection into a folder, or out of folders with `nil`.
    func moveConnection(_ name: String, to folder: String?) {
        let state = connectionsPage
        let store = app.connections
        Task {
            do throws(AutomationActionError) {
                try await store.move(name, to: folder)
                state.changeProblems[name] = nil
            } catch {
                state.changeProblems[name] = error.description
            }
        }
    }

    /// Deletes a folder at once: its connections stay, outside folders, so nothing is lost.
    func deleteConnectionFolder(_ name: String) {
        let state = connectionsPage
        let store = app.connections
        Task {
            do throws(AutomationActionError) {
                try await store.deleteFolder(name)
                state.collapsedFolders.remove(name)
            } catch {
                Self.foldersLog.error("Folder delete failed: \(error.description, privacy: .private)")
            }
        }
    }

    /// Moves the connections dropped on the list to where they were dropped.
    ///
    /// - Parameters:
    ///   - names: What was dropped; text that names no connection is not taken.
    ///   - target: Where it was dropped.
    /// - Returns: Whether anything moves.
    func dropConnections(_ names: [String], on target: ConnectionDropTarget) -> Bool {
        let store = app.connections
        let folder: String? =
            switch target {
            case .topLevel: nil
            case .folder(let name): name
            }
        let moving = names.filter { store.entry(named: $0) != nil && store.snapshot.folder(of: $0) != folder }
        for name in moving { moveConnection(name, to: folder) }
        return !moving.isEmpty
    }
}
