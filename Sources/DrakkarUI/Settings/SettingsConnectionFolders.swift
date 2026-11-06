import DrakkarCore
import DrakkarState
import SwiftUI
import os

/// A folder's header in the list of Settings › Connections, as a group of the sidebar: chevron under the rows' dots,
/// the name in capitals where their names start, how many connections it holds at the right; a click shows or hides
/// them, a right click opens its menu, a drag moves it with them.
struct ConnectionFolderRow: View {
    var model: SettingsModel
    var name: String
    var count: Int
    var isExpanded: Bool
    var drag: ConnectionDragHandlers
    @Environment(\.settingsFonts) private var fonts

    private var state: ConnectionsPageState { model.connectionsPage }
    private var isDropTarget: Bool { state.drag?.target == .folder(name) }
    private var isLifted: Bool { state.drag?.item == .folder(name) }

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
                .padding(.trailing, ConnectionsMetrics.headerChevronGap)
            Text(name.uppercased())
                .font(fonts.caps)
                .tracking(DesignTokens.Text.labelCaps.kern)
                .foregroundStyle(Theme.Color.textMuted.color)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: DesignTokens.Space.s8)
            Text("\(count)")
                .font(fonts.font(DesignTokens.Text.caption))
                .foregroundStyle(Theme.Color.textMuted.color)
        }
        .padding(.leading, ConnectionsMetrics.headerChevronLeading)
        .padding(.trailing, ConnectionsMetrics.rowInsets.trailing)
        .frame(
            maxWidth: .infinity,
            minHeight: ConnectionsMetrics.headerHeight,
            maxHeight: ConnectionsMetrics.headerHeight,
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
        .opacity(isLifted ? PaneDragMetrics.fadedAlpha : 1)
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .connectionDragSource(.folder(name), handlers: drag, click: toggle)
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

    /// Moves a connection or a folder to another place in the list, as a drop does.
    func moveInList(_ item: ConnectionListItem, to place: ConnectionListPlace) {
        let state = connectionsPage
        let store = app.connections
        Task {
            do throws(AutomationActionError) {
                try await store.move(item, to: place)
                if case .connection(let name) = item { state.changeProblems[name] = nil }
            } catch {
                if case .connection(let name) = item { state.changeProblems[name] = error.description }
                Self.foldersLog.error("Move in the list failed: \(error.description, privacy: .private)")
            }
        }
    }
}
