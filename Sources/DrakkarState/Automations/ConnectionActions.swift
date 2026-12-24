import DrakkarCore
import DrakkarModel

/// A move of a connection to another folder, waiting for the user's yes when it stops automations.
package struct ConnectionMove: Sendable, Hashable {
    /// The connection's full name.
    package var connection: String
    /// The folder it goes to, `nil` for the top level.
    package var folder: String?
    /// Where a drop puts it; `nil` for the end of the folder, or under its folder.
    package var place: ConnectionListPlace?
    /// True when New folder… makes the folder it goes to.
    package var makesFolder = false
    /// The automations of other projects the user already let it stop, going into a folder bound to a project.
    package var stopping: [String] = []

    package init(
        connection: String,
        folder: String?,
        place: ConnectionListPlace? = nil,
        makesFolder: Bool = false
    ) {
        self.connection = connection
        self.folder = folder
        self.place = place
        self.makesFolder = makesFolder
    }
}

/// A move into a folder bound to a project that stops automations of others, waiting for the user's yes.
package struct ConnectionBoundMoveQuestion: Sendable, Hashable {
    package var move: ConnectionMove
    /// The automations that stop, with the names of their projects.
    package var users: [ConnectionBindQuestion.User]

    package init(move: ConnectionMove, users: [ConnectionBindQuestion.User]) {
        self.move = move
        self.users = users
    }
}

/// A binding of a folder or a connection that stops automations of other projects, waiting for the user's yes.
package struct ConnectionBindQuestion: Sendable, Hashable {
    /// An automation that stops, with the name of its project, `No project` for none.
    package struct User: Sendable, Hashable {
        package var name: String
        package var project: String

        package init(name: String, project: String) {
            self.name = name
            self.project = project
        }
    }

    package var target: ConnectionBindingChange.Target
    package var binding: ConnectionBinding
    /// The names of its projects and of Scratch, as the page lists them.
    package var names: [String]
    /// How many connections it takes: a folder's, or one.
    package var count: Int
    package var users: [User]

    package init(
        target: ConnectionBindingChange.Target,
        binding: ConnectionBinding,
        names: [String],
        count: Int,
        users: [User]
    ) {
        self.target = target
        self.binding = binding
        self.names = names
        self.count = count
        self.users = users
    }
}

/// What Settings › Connections does to folders, moves and bindings: what it refuses, what it asks first, and the
/// change itself; the page keeps its dialogs.
package struct ConnectionActions {
    /// What a name typed in a folder's name field comes to.
    package enum FolderName: Sendable, Hashable {
        /// Blank or unchanged: the field closes.
        case closes
        /// Taken or not a name: the field stays with the reason.
        case refused(String)
        /// The name as it is kept.
        case gives(String)
    }

    private static let log = DrakkarLog(.automations)

    package let store: ConnectionsStore
    package let notices: NoticeCenter
    /// Makes what the page keeps of connections follow their new names.
    private let follow: ([ConnectionRename]) -> Void
    /// Shows why the last change of a connection failed in its panel, or takes it away with `nil`.
    private let tell: (_ problem: String?, _ connection: String) -> Void

    /// - Parameters:
    ///   - store: The connections.
    ///   - notices: Where a move that stops automations and a failure without a panel are told.
    ///   - follow: Makes what the page keeps of connections follow their new names.
    ///   - tell: Shows why the last change of a connection failed in its panel, or takes it away with `nil`.
    package init(
        store: ConnectionsStore,
        notices: NoticeCenter,
        follow: @escaping ([ConnectionRename]) -> Void,
        tell: @escaping (_ problem: String?, _ connection: String) -> Void
    ) {
        self.store = store
        self.notices = notices
        self.follow = follow
        self.tell = tell
    }

    // MARK: - Folder names

    /// What the name `typed` in the field of a new folder, or of the folder `renaming`, comes to.
    package func folderName(_ typed: String, renaming: String?) -> FolderName {
        guard let name = ConnectionFolder.cleanName(typed), name != renaming else { return .closes }
        if let problem = Self.folderNameProblem(name, renaming: renaming, snapshot: store.snapshot) {
            return .refused(problem)
        }
        return .gives(name)
    }

    /// Gives a new folder, or the folder `renaming`, the name `name` from ``folderName(_:renaming:)``; a new one takes
    /// the connection `moving`.
    package func nameFolder(_ name: String, renaming: String?, moving: String?) async throws(AutomationActionError) {
        if let old = renaming {
            try await store.renameFolder(old, to: name, whenRenamed: follow)
        } else {
            try await store.addFolder(name, moving: moving, whenRenamed: follow)
        }
    }

    /// Why a folder can't take the name typed, `nil` when it can.
    ///
    /// - Parameters:
    ///   - name: The name as it is kept (``ConnectionFolder/cleanName(_:)``).
    ///   - renaming: The folder renamed, `nil` for a new one.
    ///   - snapshot: The connections and folders there are.
    /// - Returns: The reason under the field.
    package static func folderNameProblem(_ name: String, renaming: String?, snapshot: ConnectionsSnapshot) -> String? {
        ConnectionName.folderProblem(
            name,
            renaming: renaming,
            connections: snapshot.shownConnections,
            folders: snapshot.folders.map(\.name)
        )?.description
    }

    // MARK: - Moves

    /// Why `connection` can't move to `folder`, as the panel says it; `nil` when it can.
    package func moveRefusal(of connection: String, to folder: String?) -> String? {
        let snapshot = store.snapshot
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

    /// Moves a connection into a folder, or out of folders with `nil`; one that can't move says why in its panel.
    ///
    /// - Returns: The question to ask first when the move stops automations of other projects; `nil` once the move
    ///   started or was refused.
    package func move(_ name: String, to folder: String?) -> ConnectionBoundMoveQuestion? {
        if let refusal = moveRefusal(of: name, to: folder) {
            tell("Couldn’t move: \(refusal). Rename one of them first.", name)
            return nil
        }
        return askOrMove(ConnectionMove(connection: name, folder: folder))
    }

    /// Makes `move`, unless it stops automations of other projects and the user was not asked yet.
    ///
    /// - Parameters:
    ///   - move: The move.
    ///   - stopping: The automations of other projects the user already let it stop, by name; `nil` before asking.
    /// - Returns: The question to ask first; `nil` once the move started.
    package func askOrMove(_ move: ConnectionMove, stopping: [String]? = nil) -> ConnectionBoundMoveQuestion? {
        let name = move.connection
        if stopping == nil, ConnectionName.folder(of: name) != move.folder {
            let losing = store.automations(losing: name, movingTo: move.folder)
            if !losing.isEmpty {
                return ConnectionBoundMoveQuestion(move: move, users: users(losing))
            }
        }
        var move = move
        move.stopping = stopping ?? []
        perform(move)
        return nil
    }

    /// Makes a move the user asked for, and said yes to when it asked; one that stops automations tells so, with Undo.
    @discardableResult
    package func perform(_ move: ConnectionMove) -> Task<Void, Never> {
        let name = move.connection
        let back = store.snapshot.layout.place(of: .connection(name))
        return Task {
            do throws(AutomationActionError) {
                // At once: while the automations follow, the old name's selection would show and check the first row.
                let follow = { (renames: [ConnectionRename]) in
                    tell(nil, name)
                    self.follow(renames)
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
                notices.post(.automation(.movedIntoBound(told)), category: nil, in: .settings)
            } catch {
                tell(ErrorText.of(error), name)
            }
        }
    }

    /// Moves a connection or a folder to another place in the list, as a drop does; a connection that changes folder
    /// goes as ``askOrMove(_:stopping:)``.
    ///
    /// - Returns: The question to ask first; `nil` once the move started.
    package func moveInList(_ item: ConnectionListItem, to place: ConnectionListPlace) -> ConnectionBoundMoveQuestion? {
        if case .connection(let name) = item, ConnectionName.folder(of: name) != place.folder {
            return askOrMove(ConnectionMove(connection: name, folder: place.folder, place: place))
        }
        Task {
            do throws(AutomationActionError) {
                try await store.move(item, to: place) { renames in
                    if case .connection(let name) = item { tell(nil, name) }
                    follow(renames)
                }
            } catch {
                if case .connection(let name) = item { tell(ErrorText.of(error), name) }
                Self.log.error("Move in the list failed", error: error)
            }
        }
        return nil
    }

    // MARK: - Folders

    /// Deletes a folder at once: its connections stay, outside folders, so nothing is lost; one whose name is taken
    /// there keeps the folder, and a notice says why.
    ///
    /// - Parameters:
    ///   - name: The folder.
    ///   - then: Runs once it is gone.
    /// - Returns: The work; `nil` when it was refused.
    @discardableResult
    package func deleteFolder(_ name: String, then: @escaping () -> Void = {}) -> Task<Void, Never>? {
        let snapshot = store.snapshot
        if let refused = ConnectionName.removalProblem(
            of: name,
            connections: snapshot.shownConnections,
            folders: snapshot.folders.map(\.name)
        ) {
            tellFolderStays(name, why: Self.removalRefusal(refused.name, refused.problem))
            return nil
        }
        return Task {
            do throws(AutomationActionError) {
                try await store.deleteFolder(name, whenRenamed: follow)
                then()
            } catch {
                Self.log.error("Folder delete failed", error: error)
                tellFolderStays(name, why: ErrorText.of(error))
            }
        }
    }

    /// Why a folder stays when it is deleted: one of its connections can't move up.
    package static func removalRefusal(_ connection: String, _ problem: ConnectionNameProblem) -> String {
        if case .connectionExists(let other) = problem {
            return "Its \(connection) would move up next to \(other). Rename one of them first."
        }
        return "Its \(connection) can't move up: \(problem). Rename one of them first."
    }

    private func tellFolderStays(_ name: String, why: String) {
        notices.post(
            .message(NoticeMessage(.error, title: "Couldn’t delete \(name)", detail: why)),
            category: nil,
            in: .settings
        )
    }

    // MARK: - Bindings

    /// Turns the project at `root` in or out of the binding of `target`, as ``bind(_:to:)``.
    ///
    /// - Returns: The question to ask first; `nil` once the binding started or nothing changes.
    package func toggleBinding(project root: String, of target: ConnectionBindingChange.Target)
        -> ConnectionBindQuestion?
    {
        let was = store.binding(of: target)
        return bind(target, to: was.setting(project: root, to: !was.includes(.project(root), by: ConnectionReach.key)))
    }

    /// The projects `target` is bound to stay as they were, to come back to.
    package func toggleAllProjects(of target: ConnectionBindingChange.Target) -> ConnectionBindQuestion? {
        let was = store.binding(of: target)
        return bind(target, to: was.setting(allProjects: !was.allProjects))
    }

    /// Binds a folder or a connection as `binding` says, unless that stops automations of other projects.
    ///
    /// - Returns: The question to ask first; `nil` once the binding started or nothing changes.
    package func bind(_ target: ConnectionBindingChange.Target, to binding: ConnectionBinding)
        -> ConnectionBindQuestion?
    {
        guard binding != store.binding(of: target) else { return nil }
        let stopped = store.automations(stoppedBy: binding, of: target)
        guard !stopped.isEmpty else {
            performBind(target, to: binding)
            return nil
        }
        var count = 1
        if case .folder(let folder) = target {
            count = store.snapshot.folders.first { $0.name == folder }?.connections.count ?? 0
        }
        return ConnectionBindQuestion(
            target: target,
            binding: binding,
            names: store.sentenceNames(of: binding),
            count: count,
            users: users(stopped)
        )
    }

    /// Binds a folder or a connection as the user chose, and said yes to when it asked; a failure is told in a notice.
    @discardableResult
    package func performBind(_ target: ConnectionBindingChange.Target, to binding: ConnectionBinding)
        -> Task<Void, Never>
    {
        Task {
            do throws(AutomationActionError) {
                switch target {
                case .folder(let name): try await store.bind(folder: name, to: binding)
                case .connection(let name): try await store.bind(connection: name, to: binding)
                }
            } catch {
                Self.log.error("Binding failed", error: error)
                let name: String
                switch target {
                case .folder(let folder): name = folder
                case .connection(let connection): name = ConnectionName.shown(connection)
                }
                notices.post(
                    .message(NoticeMessage(.error, title: "Couldn’t bind \(name)", detail: ErrorText.of(error))),
                    category: nil,
                    in: .settings
                )
            }
        }
    }

    private func users(_ automations: [Automation]) -> [ConnectionBindQuestion.User] {
        automations.map { automation in
            ConnectionBindQuestion.User(
                name: automation.name,
                project: automation.projectPath.map(store.projectName(at:)) ?? "No project"
            )
        }
    }
}
