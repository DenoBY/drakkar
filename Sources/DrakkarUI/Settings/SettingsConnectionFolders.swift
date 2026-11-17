import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI
import os

/// A folder's header in the list of Settings › Connections, as a group of the sidebar: chevron under the rows' dots,
/// the name in capitals where their names start, who it is bound to after it, how many connections it holds at the
/// right; a click shows or hides its connections and shows its panel, a right click opens its menu, a drag moves it
/// with them.
struct ConnectionFolderRow: View {
    var model: SettingsModel
    var name: String
    var count: Int
    /// Who it is bound to, as `Primrose, Shop`; empty for nobody.
    var bound: String
    var isSelected = false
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
                .layoutPriority(1)
            Text("· \(bound.isEmpty ? "not bound" : bound)")
                .font(fonts.font(DesignTokens.Text.caption))
                .foregroundStyle((bound.isEmpty ? Theme.Color.textMuted : Theme.Color.textBody).color)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.leading, DesignTokens.Space.s8)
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
                .fill(
                    isDropTarget
                        ? Theme.Color.surfaceSelectedInactive.color
                        : isSelected ? Theme.Color.surfaceSelected.color : .clear
                )
        }
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: DesignTokens.Radius.sm).strokeBorder(Theme.Color.accent.color)
            }
        }
        .opacity(isLifted ? PaneDragMetrics.fadedAlpha : 1)
        .contentShape(Rectangle())
        .pointerStyle(.link)
        .connectionDragSource(.folder(name), handlers: drag, click: pick)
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
            (isExpanded ? "expanded, \(count)" : "collapsed, \(count)") + ", " + (bound.isEmpty ? "not bound" : bound)
        )
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { pick() }
    }

    private func toggle() {
        model.openMenu = nil
        state.toggle(folder: name)
    }

    /// Shows or hides its connections, as before, and shows its panel.
    private func pick() {
        toggle()
        state.selectFolder(name)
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
    /// A blank or unchanged name closes the field, one that is taken stays with the reason.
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

    /// Moves a connection into a folder, or out of folders with `nil`; one that stops automations asks first.
    func moveConnection(_ name: String, to folder: String?) {
        let state = connectionsPage
        if let refusal = moveRefusal(of: name, to: folder) {
            state.changeProblems[name] = "Couldn’t move: \(refusal). Rename one of them first."
            return
        }
        askOrMove(ConnectionMove(connection: name, folder: folder))
    }

    /// Asks what `move` needs asked, in turn, then makes it.
    ///
    /// - Parameters:
    ///   - move: The move.
    ///   - stopping: The automations of other projects the user already let it stop, by name; `nil` before asking.
    func askOrMove(_ move: ConnectionMove, stopping: [String]? = nil) {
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
                            ConnectionBindQuestion.User(
                                name: automation.name,
                                project: automation.projectPath.map(store.projectName(at:)) ?? "No project"
                            )
                        }
                    )
                )
                return
            }
        }
        var move = move
        move.stopping = stopping ?? []
        performMove(move)
    }

    /// Makes a move the user asked for, and said yes to when it asked; one that stops automations tells so, with Undo.
    func performMove(_ move: ConnectionMove) {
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

    /// The projects BOUND TO offers: every project Drakkar knows, those of groups too, and those `binding` holds that it
    /// no longer knows; the open ones first in the order of their tabs, then the rest A–Z.
    func bindingProjects(holding binding: ConnectionBinding) -> [ConnectionFolderProject] {
        Self.bindingProjects(
            open: openBindingProjects(),
            known: app.knownProjects.compactMap(Self.folderProject),
            bound: Array(binding.projects),
            name: app.connections.projectName(at:)
        )
    }

    /// The projects a folder's row menu offers under BOUND TO: the open ones in the order of their tabs, then those
    /// `binding` holds that are closed.
    func rowMenuBindingProjects(holding binding: ConnectionBinding) -> [ConnectionFolderProject] {
        var projects = openBindingProjects()
        let store = app.connections
        for path in binding.projects.compactMap(ConnectionReach.key).sorted()
        where !projects.contains(where: { $0.path == path }) {
            projects.append(ConnectionFolderProject(path: path, name: store.projectName(at: path)))
        }
        return projects
    }

    /// The projects open in tabs, in their order.
    private func openBindingProjects() -> [ConnectionFolderProject] {
        var projects: [ConnectionFolderProject] = []
        for store in app.projects {
            guard let project = Self.folderProject(store.project),
                !projects.contains(where: { $0.path == project.path })
            else { continue }
            projects.append(project)
        }
        return projects
    }

    /// `project` as bindings keep it.
    private static func folderProject(_ project: Project) -> ConnectionFolderProject? {
        ConnectionReach.key(AutomationsPage.projectPath(of: project.root)).map {
            ConnectionFolderProject(path: $0, name: project.name)
        }
    }

    /// The projects of BOUND TO: `open` first as they come, then the rest of `known` and of `bound` A–Z, each once.
    ///
    /// - Parameters:
    ///   - open: The projects open in tabs, in their order.
    ///   - known: Every project Drakkar knows, as the Welcome list has them.
    ///   - bound: The projects the binding holds, as it keeps them.
    ///   - name: The name of a bound project Drakkar no longer knows.
    /// - Returns: The projects in the menu's order.
    static func bindingProjects(
        open: [ConnectionFolderProject],
        known: [ConnectionFolderProject],
        bound: [String],
        name: (String) -> String
    ) -> [ConnectionFolderProject] {
        var seen = Set(open.map(\.path))
        var rest: [ConnectionFolderProject] = []
        for project in known where seen.insert(project.path).inserted {
            rest.append(project)
        }
        for path in bound.compactMap(ConnectionReach.key) where seen.insert(path).inserted {
            rest.append(ConnectionFolderProject(path: path, name: name(path)))
        }
        return open + rest.sorted { AutomationsPage.natural($0.name, $1.name) }
    }

    /// Turns the agents of `agent` in or out of the binding of `target`; when that stops automations, it asks first.
    func toggleBinding(_ agent: ConnectionTarget, of target: ConnectionBindingChange.Target) {
        let was = app.connections.binding(of: target)
        bind(target, to: was.setting(agent, to: !was.includes(agent, by: ConnectionReach.key)))
    }

    /// Binds a folder or a connection as `binding` says; when that stops automations, it asks first.
    func bind(_ target: ConnectionBindingChange.Target, to binding: ConnectionBinding) {
        let store = app.connections
        guard binding != store.binding(of: target) else { return }
        let users = store.automations(stoppedBy: binding, of: target)
        guard !users.isEmpty else {
            performBind(target, to: binding)
            return
        }
        // The menu stays under a dialog otherwise.
        connectionsPage.contextMenu = nil
        openMenu = nil
        if let window, let host = OverlayHost.of(window) { host.dismissMenus() }
        var count = 1
        if case .folder(let folder) = target {
            count = store.snapshot.folders.first { $0.name == folder }?.connections.count ?? 0
        }
        connectionsPage.dialog = .bind(
            ConnectionBindQuestion(
                target: target,
                binding: binding,
                names: store.bindingNames(of: binding),
                count: count,
                users: users.map { automation in
                    ConnectionBindQuestion.User(
                        name: automation.name,
                        project: automation.projectPath.map(store.projectName(at:)) ?? "No project"
                    )
                }
            )
        )
    }

    /// Binds a folder or a connection as the user chose, and said yes to when it asked.
    func performBind(_ target: ConnectionBindingChange.Target, to binding: ConnectionBinding) {
        let store = app.connections
        Task {
            do throws(AutomationActionError) {
                switch target {
                case .folder(let name): try await store.bind(folder: name, to: binding)
                case .connection(let name): try await store.bind(connection: name, to: binding)
                }
            } catch {
                Self.foldersLog.error("Binding failed: \(error.description, privacy: .private)")
                let name: String
                switch target {
                case .folder(let folder): name = folder
                case .connection(let connection): name = ConnectionName.shown(connection)
                }
                app.noticeCenter.post(
                    .message(NoticeMessage(.error, title: "Couldn’t bind \(name)", detail: error.description)),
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
            askOrMove(ConnectionMove(connection: name, folder: place.folder, place: place))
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
