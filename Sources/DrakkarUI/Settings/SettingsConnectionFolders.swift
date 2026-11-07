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
    /// The name of the project it is bound to, `nil` for a folder every project shares.
    var project: String?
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
            if let project {
                ConnectionProjectChip(name: project).padding(.trailing, DesignTokens.Space.s8)
            }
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
        .accessibilityValue(
            (isExpanded ? "expanded, \(count)" : "collapsed, \(count)") + (project.map { ", \($0) only" } ?? "")
        )
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { toggle() }
    }

    private func toggle() {
        model.openMenu = nil
        state.toggle(folder: name)
    }
}

/// The project a folder is bound to, in its header: a quiet caption in a border, no fill, so it doesn't vie with the
/// rows' statuses.
struct ConnectionProjectChip: View {
    var name: String
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Text(name)
            .font(fonts.font(DesignTokens.Text.caption))
            .foregroundStyle(Theme.Color.textMuted.color)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, ConnectionsMetrics.chipInset)
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.xs)
                    .strokeBorder(Theme.Color.borderControl.color)
            )
    }
}

/// A project a folder's menu offers to bind it to.
struct ConnectionFolderProject: Equatable {
    /// The project's folder, as bindings keep it.
    var path: String
    var name: String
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

    /// Moves a connection into a folder, or out of folders with `nil`; one into a folder bound to a project that
    /// automations of others use, and a plain secret automations take, ask first.
    func moveConnection(_ name: String, to folder: String?) {
        let state = connectionsPage
        if let refusal = moveRefusal(of: name, to: folder) {
            state.changeProblems[name] = "Couldn’t move: \(refusal). Rename one of them first."
            return
        }
        askOrMove(ConnectionSecretMove(connection: name, folder: folder, used: []))
    }

    /// Asks what `move` needs asked, in turn, then makes it.
    ///
    /// - Parameters:
    ///   - move: The move, its `used` still empty.
    ///   - stopping: The automations of other projects the user already let it stop, by name; `nil` before asking.
    func askOrMove(_ move: ConnectionSecretMove, stopping: [String]? = nil) {
        let state = connectionsPage
        let store = app.connections
        let name = move.connection
        if stopping == nil, ConnectionName.folder(of: name) != move.folder {
            let losing = store.automations(losing: name, movingTo: move.folder)
            if !losing.isEmpty {
                state.dialog = .moveIntoBound(
                    ConnectionBoundMoveQuestion(
                        move: move,
                        users: losing.map { automation in
                            ConnectionFolderBindQuestion.User(
                                name: automation.name,
                                project: automation.projectPath.map(store.projectName(at:)) ?? "No project"
                            )
                        }
                    )
                )
                return
            }
        }
        if var secret = secretMove(of: name, to: move.folder, place: move.place, makesFolder: move.makesFolder) {
            secret.stopping = stopping ?? []
            state.dialog = .moveSecret(secret)
            return
        }
        var move = move
        move.stopping = stopping ?? []
        performMove(move)
    }

    /// Makes a move the user asked for, and said yes to when it asked; one that stops automations tells so, with Undo.
    func performMove(_ move: ConnectionSecretMove) {
        let state = connectionsPage
        let store = app.connections
        let name = move.connection
        let back = store.snapshot.layout.place(of: .connection(name))
        Task {
            do throws(AutomationActionError) {
                // At once: while the automations follow, the old name's selection would show and check the first row.
                let follow = { (renames: [ConnectionRename]) in
                    state.changeProblems[name] = nil
                    state.follow(renames)
                }
                let renames: [ConnectionRename]
                if move.makesFolder, let folder = move.folder {
                    renames = try await store.addFolder(folder, moving: name, whenRenamed: follow)
                } else if let place = move.place {
                    renames = try await store.move(.connection(name), to: place, whenRenamed: follow)
                } else {
                    renames = try await store.move(name, to: move.folder, whenRenamed: follow)
                }
                guard !move.stopping.isEmpty, let folder = move.folder, let back,
                    let moved = renames.first(where: { $0.from == name })?.to
                else { return }
                let told = ConnectionBoundMove(connection: moved, folder: folder, back: back, stopped: move.stopping)
                app.noticeCenter.post(.automation(.movedIntoBound(told)), category: nil, in: .settings)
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

    /// The projects the menu of `folder` can bind it to: the open ones in the order of their tabs, then the one it is
    /// bound to when that one is closed.
    func folderProjects(of folder: String) -> [ConnectionFolderProject] {
        var projects: [ConnectionFolderProject] = []
        for store in app.projects {
            let project = store.project
            guard let path = ConnectionReach.key(AutomationsPage.projectPath(of: project.root)),
                !projects.contains(where: { $0.path == path })
            else { continue }
            projects.append(ConnectionFolderProject(path: path, name: project.name))
        }
        let store = app.connections
        if let bound = store.snapshot.project(ofFolder: folder), !projects.contains(where: { $0.path == bound }) {
            projects.append(ConnectionFolderProject(path: bound, name: store.projectName(at: bound)))
        }
        return projects
    }

    /// Binds a folder to a project, or with `nil` shares it with every project; when that stops automations of other
    /// projects it asks first.
    func bindConnectionFolder(_ folder: String, to project: String?) {
        let store = app.connections
        // Both files must say it: a choice the page already shows writes them again when they differ.
        let bound = Set(store.snapshot.bindings(ofFolder: folder).compactMap(ConnectionReach.key))
        guard bound != Set([project].compactMap { $0.flatMap(ConnectionReach.key) }) else { return }
        let users = store.automations(losing: folder, boundTo: project)
        guard let project, !users.isEmpty else {
            performBind(folder, to: project)
            return
        }
        connectionsPage.dialog = .bindFolder(
            ConnectionFolderBindQuestion(
                folder: folder,
                project: project,
                projectName: store.projectName(at: project),
                count: store.snapshot.folders.first { $0.name == folder }?.connections.count ?? 0,
                users: users.map { automation in
                    ConnectionFolderBindQuestion.User(
                        name: automation.name,
                        project: automation.projectPath.map(store.projectName(at:)) ?? "No project"
                    )
                }
            )
        )
    }

    /// Binds a folder as the user chose, and said yes to when it asked.
    func performBind(_ folder: String, to project: String?) {
        let store = app.connections
        Task {
            do throws(AutomationActionError) {
                try await store.bind(folder: folder, to: project)
            } catch {
                Self.foldersLog.error("Folder binding failed: \(error.description, privacy: .private)")
                app.noticeCenter.post(
                    .message(NoticeMessage(.error, title: "Couldn’t bind \(folder)", detail: error.description)),
                    category: nil,
                    in: .settings
                )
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
        if case .connection(let name) = item, ConnectionName.folder(of: name) != place.folder {
            askOrMove(ConnectionSecretMove(connection: name, folder: place.folder, place: place, used: []))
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
