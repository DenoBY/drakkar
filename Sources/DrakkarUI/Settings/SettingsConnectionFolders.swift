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

    /// Gives the folder the name typed, made kebab-case.
    ///
    /// A blank or unchanged name closes the field, one that is taken stays with the reason. A rename or a move that
    /// gives plain secrets automations take new env names asks first.
    func applyConnectionFolderName(_ id: UUID) {
        let state = connectionsPage
        let store = app.connections
        guard let naming = state.folderNaming, naming.id == id else { return }
        guard let name = ConnectionFolder.cleanName(naming.name), name != naming.folder else {
            state.folderNaming = nil
            return
        }
        if let problem = ConnectionsPage.folderNameProblem(name, renaming: naming.folder, snapshot: store.snapshot) {
            state.folderNaming?.problem = problem
            return
        }
        if let moving = naming.moving,
            let move = secretMove(of: moving, to: name, makesFolder: true)
        {
            state.folderNaming = nil
            state.dialog = .moveSecret(move)
            return
        }
        if let old = naming.folder {
            let used = automationsTakingSecrets(in: old)
            if !used.isEmpty {
                state.folderNaming = nil
                state.dialog = .renameFolder(folder: old, to: name, used: used)
                return
            }
        }
        state.folderNaming = nil
        Task {
            do throws(AutomationActionError) {
                if let old = naming.folder {
                    try await renameFolder(old, to: name)
                } else {
                    try await store.addFolder(name, moving: naming.moving) { state.follow($0) }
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

    /// Renames a folder, with what the page keeps of it and of its connections.
    func renameFolder(_ old: String, to name: String) async throws(AutomationActionError) {
        let state = connectionsPage
        try await app.connections.renameFolder(old, to: name) { state.follow($0) }
        if state.collapsedFolders.remove(old) != nil { state.collapsedFolders.insert(name) }
    }

    /// The automations that take a plain secret of `folder`, by name, each once.
    func automationsTakingSecrets(in folder: String) -> [String] {
        let store = app.connections
        var seen = Set<String>()
        return store.snapshot.shownConnections
            .filter { $0.kind == .secret && $0.folder == folder }
            .flatMap { store.automations(using: $0.name) }
            .filter { seen.insert($0).inserted }
    }

    /// The question a move of `connection` to `folder` needs: a plain secret automations take gets another env name.
    func secretMove(
        of connection: String,
        to folder: String?,
        place: ConnectionListPlace? = nil,
        makesFolder: Bool = false
    ) -> ConnectionSecretMove? {
        let store = app.connections
        guard store.entry(named: connection)?.shown?.kind == .secret, ConnectionName.folder(of: connection) != folder
        else { return nil }
        let used = store.automations(using: connection)
        guard !used.isEmpty else { return nil }
        return ConnectionSecretMove(
            connection: connection,
            folder: folder,
            place: place,
            makesFolder: makesFolder,
            used: used
        )
    }

    /// Why `connection` can't move to `folder`, as the panel says it; `nil` when it can.
    func moveRefusal(of connection: String, to folder: String?) -> String? {
        let snapshot = app.connections.snapshot
        guard
            let problem = ConnectionName.moveProblem(
                of: connection,
                to: folder,
                connections: snapshot.shownConnections,
                folders: snapshot.folders.map(\.name)
            )
        else { return nil }
        return "\(problem)"
    }

    /// Moves a connection into a folder, or out of folders with `nil`; a plain secret automations take asks first.
    func moveConnection(_ name: String, to folder: String?) {
        let state = connectionsPage
        if let refusal = moveRefusal(of: name, to: folder) {
            state.changeProblems[name] = "Couldn’t move: \(refusal). Rename one of them first."
            return
        }
        if let move = secretMove(of: name, to: folder) {
            state.dialog = .moveSecret(move)
            return
        }
        performMove(ConnectionSecretMove(connection: name, folder: folder, used: []))
    }

    /// Makes a move the user asked for, and said yes to when it asked.
    func performMove(_ move: ConnectionSecretMove) {
        let state = connectionsPage
        let store = app.connections
        let name = move.connection
        Task {
            do throws(AutomationActionError) {
                // At once: while the automations follow, the old name's selection would show and check the first row.
                let follow = { (renames: [ConnectionRename]) in
                    state.changeProblems[name] = nil
                    state.follow(renames)
                }
                if move.makesFolder, let folder = move.folder {
                    try await store.addFolder(folder, moving: name, whenRenamed: follow)
                } else if let place = move.place {
                    try await store.move(.connection(name), to: place, whenRenamed: follow)
                } else {
                    try await store.move(name, to: move.folder, whenRenamed: follow)
                }
            } catch {
                state.changeProblems[name] = error.description
            }
        }
    }

    /// Deletes a folder at once: its connections stay, outside folders, so nothing is lost; one whose name is taken
    /// there keeps the folder, and a notice says why.
    func deleteConnectionFolder(_ name: String) {
        let state = connectionsPage
        let store = app.connections
        let snapshot = store.snapshot
        if let refused = ConnectionName.removalProblem(
            of: name,
            connections: snapshot.shownConnections,
            folders: snapshot.folders.map(\.name)
        ) {
            tellFolderStays(name, why: ConnectionsPage.removalRefusal(refused.name, refused.problem))
            return
        }
        Task {
            do throws(AutomationActionError) {
                try await store.deleteFolder(name) { state.follow($0) }
                state.collapsedFolders.remove(name)
            } catch {
                Self.foldersLog.error("Folder delete failed: \(error.description, privacy: .private)")
                tellFolderStays(name, why: error.description)
            }
        }
    }

    private func tellFolderStays(_ name: String, why: String) {
        app.noticeCenter.post(
            .message(NoticeMessage(.error, title: "Couldn’t delete \(name)", detail: why)),
            category: nil,
            in: .settings
        )
    }

    /// Moves a connection or a folder to another place in the list, as a drop does; a plain secret automations take
    /// asks first.
    func moveInList(_ item: ConnectionListItem, to place: ConnectionListPlace) {
        let state = connectionsPage
        let store = app.connections
        if case .connection(let name) = item, let move = secretMove(of: name, to: place.folder, place: place) {
            state.dialog = .moveSecret(move)
            return
        }
        Task {
            do throws(AutomationActionError) {
                try await store.move(item, to: place) { renames in
                    if case .connection(let name) = item { state.changeProblems[name] = nil }
                    state.follow(renames)
                }
            } catch {
                if case .connection(let name) = item { state.changeProblems[name] = error.description }
                Self.foldersLog.error("Move in the list failed: \(error.description, privacy: .private)")
            }
        }
    }
}
