import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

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
    private var pointer: ConnectionsPagePointer { model.connectionsPointer }
    private var isDropTarget: Bool { pointer.drag?.target == .folder(name) }
    private var isLifted: Bool { pointer.drag?.item == .folder(name) }

    var body: some View {
        let chevron = isExpanded ? Icon.chevronDown : Icon.chevronRight
        HStack(spacing: 0) {
            SettingsIcon(chevron)
                .icon(
                    size: FlowsSettingsMetrics.chevron,
                    color: Theme.Color.textMuted.color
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
            Text("\(count)")
                .font(fonts.font(DesignTokens.Text.caption))
                .foregroundStyle(Theme.Color.textMuted.color)
                .fixedSize()
                .padding(.leading, DesignTokens.Space.s6)
                .layoutPriority(1)
            // In the column of the rows' bindings: what the whole folder reaches, which its rows don't repeat.
            Spacer(minLength: DesignTokens.Space.s16)
            if !bound.isEmpty {
                Text(bound)
                    .font(fonts.font(DesignTokens.Text.caption))
                    .foregroundStyle(Theme.Color.textMuted.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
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
        .clickablePointer()
        .connectionDragSource(.folder(name), handlers: drag, click: pick)
        .overlay {
            GeometryReader { geometry in
                FlowRowMenuArea(label: "Menu for \(name)") { point in
                    let origin = geometry.frame(in: .named(SettingsConnectionsPage.space)).origin
                    pointer.contextMenu = ConnectionContextMenu(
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
            (isExpanded ? "expanded, \(count)" : "collapsed, \(count)") + (bound.isEmpty ? "" : ", \(bound)")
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

/// A project BOUND TO offers to bind a folder or a connection to.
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
    /// What the page does to folders, moves and bindings, its problems and renames kept in ``connectionsPage``.
    var connectionActions: ConnectionActions {
        let state = connectionsPage
        return ConnectionActions(
            store: app.connections,
            notices: app.noticeCenter,
            follow: { state.follow($0) },
            tell: { problem, name in state.changeProblems[name] = problem }
        )
    }

    /// Opens the name field of a new folder, which takes `connection` when one is given.
    package func newConnectionFolder(moving connection: String? = nil) {
        connectionsPage.folderNaming = ConnectionFolderNaming(moving: connection)
    }

    /// Gives the folder the name typed, made kebab-case.
    ///
    /// A blank or unchanged name closes the field, one that is taken stays with the reason.
    func applyConnectionFolderName(_ id: UUID) {
        let state = connectionsPage
        let actions = connectionActions
        guard let naming = state.folderNaming, naming.id == id else { return }
        let name: String
        switch actions.folderName(naming.name, renaming: naming.folder) {
        case .closes:
            state.folderNaming = nil
            return
        case .refused(let problem):
            state.folderNaming?.problem = problem
            return
        case .gives(let given):
            name = given
        }
        state.folderNaming = nil
        Task {
            do throws(AutomationActionError) {
                try await actions.nameFolder(name, renaming: naming.folder, moving: naming.moving)
                if let old = naming.folder, state.collapsedFolders.remove(old) != nil {
                    state.collapsedFolders.insert(name)
                }
            } catch {
                // The field comes back with what was typed, as a name refused before the change would.
                state.folderNaming = ConnectionFolderNaming(
                    folder: naming.folder,
                    moving: naming.moving,
                    name: name,
                    problem: ErrorText.of(error)
                )
            }
        }
    }

    /// Why `connection` can't move to `folder`, as the panel says it; `nil` when it can.
    func moveRefusal(of connection: String, to folder: String?) -> String? {
        connectionActions.moveRefusal(of: connection, to: folder)
    }

    /// Moves a connection into a folder, or out of folders with `nil`; one that stops automations asks first.
    func moveConnection(_ name: String, to folder: String?) {
        ask(connectionActions.move(name, to: folder))
    }

    /// Asks what `move` needs asked, in turn, then makes it.
    ///
    /// - Parameters:
    ///   - move: The move.
    ///   - stopping: The automations of other projects the user already let it stop, by name; `nil` before asking.
    func askOrMove(_ move: ConnectionMove, stopping: [String]? = nil) {
        ask(connectionActions.askOrMove(move, stopping: stopping))
    }

    /// Moves a connection or a folder to another place in the list, as a drop does; a plain secret automations take
    /// asks first.
    func moveInList(_ item: ConnectionListItem, to place: ConnectionListPlace) {
        ask(connectionActions.moveInList(item, to: place))
    }

    private func ask(_ question: ConnectionBoundMoveQuestion?) {
        guard let question else { return }
        connectionsPage.dialog = .moveIntoBound(question)
    }

    /// Deletes a folder at once: its connections stay, outside folders, so nothing is lost; one whose name is taken
    /// there keeps the folder, and a notice says why.
    func deleteConnectionFolder(_ name: String) {
        let state = connectionsPage
        connectionActions.deleteFolder(name) { state.collapsedFolders.remove(name) }
    }

    /// The projects BOUND TO offers: every project Drakkar knows, those of groups too, and those `binding` holds that it
    /// no longer knows; the open ones first in the order of their tabs, then the rest A–Z.
    func bindingProjects(holding binding: ConnectionBinding) -> [ConnectionFolderProject] {
        Self.bindingProjects(
            open: openBindingProjects(),
            known: app.knownProjects.all.compactMap(Self.folderProject),
            bound: Array(binding.projects),
            name: app.connections.projectName(at:)
        )
    }

    /// The projects open in tabs, in their order.
    private func openBindingProjects() -> [ConnectionFolderProject] {
        var projects: [ConnectionFolderProject] = []
        for store in app.appWindows.projects {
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

    /// Turns the project at `root` in or out of the binding of `target`; when that stops automations, it asks first.
    func toggleBinding(project root: String, of target: ConnectionBindingChange.Target) {
        ask(connectionActions.toggleBinding(project: root, of: target))
    }

    func toggleAllProjects(of target: ConnectionBindingChange.Target) {
        ask(connectionActions.toggleAllProjects(of: target))
    }

    /// Binds a folder or a connection as `binding` says; when that stops automations, it asks first.
    func bind(_ target: ConnectionBindingChange.Target, to binding: ConnectionBinding) {
        ask(connectionActions.bind(target, to: binding))
    }

    private func ask(_ question: ConnectionBindQuestion?) {
        guard let question else { return }
        // The menu stays under a dialog otherwise.
        connectionsPointer.contextMenu = nil
        openMenu = nil
        if let window, let host = OverlayHost.of(window) { host.dismissMenus() }
        connectionsPage.dialog = .bind(question)
    }

    /// Binds a folder or a connection as the user chose, and said yes to when it asked.
    func performBind(_ target: ConnectionBindingChange.Target, to binding: ConnectionBinding) {
        connectionActions.performBind(target, to: binding)
    }
}
