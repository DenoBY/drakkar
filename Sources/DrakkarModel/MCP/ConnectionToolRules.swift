#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// An automation that uses a connection, a tool of it on or its secret taken.
package struct ConnectionUser: Codable, Hashable, Sendable {
    package var name: String
    /// The root of its project, `nil` for one of no project.
    package var projectPath: String?

    package init(name: String, projectPath: String?) {
        self.name = name
        self.projectPath = projectPath
    }
}

/// What the connection tools let one agent do with one machine's connections, every machine alike.
///
/// An agent of a project, in a workspace too, reaches only the connections bound to its project, files only into folders
/// bound to no one or to its project, and changes only what is bound to its project alone; the agent of Scratch reaches
/// and changes them all. A name it can't reach is refused without being named.
package struct ConnectionToolRules: Sendable {
    /// The connections, the roots of their bindings written by ``SyncedConnection/rootKey(_:)``.
    package let snapshot: ConnectionsSnapshot
    /// The agent: of a project, by its root as ``SyncedConnection/rootKey(_:)`` writes it, or of Scratch.
    package let caller: ConnectionTarget
    /// The root of its project as the machine placed it, which a new connection is bound to; `nil` in Scratch.
    package let root: String?
    private let fold: @Sendable (String) -> String

    /// Creates the rules of an agent.
    ///
    /// - Parameters:
    ///   - snapshot: The machine's connections.
    ///   - caller: The agent, of a project by its root on the machine, or of Scratch.
    ///   - fold: A name lowercased and folded to Latin as far as the machine can (``FlowSlug``).
    package init(
        snapshot: ConnectionsSnapshot,
        caller: ConnectionTarget,
        folding fold: @escaping @Sendable (String) -> String
    ) {
        var keyed = snapshot
        keyed.bindings = snapshot.bindings.keyed(by: SyncedConnection.rootKey)
        self.snapshot = keyed
        switch caller {
        case .project(let root):
            self.root = ConnectionReach.key(root) ?? root
            self.caller = .project(SyncedConnection.rootKey(root) ?? root)
        case .scratch:
            self.root = nil
            self.caller = .scratch
        }
        self.fold = fold
    }

    /// The connections it lists and looks after: those bound to its project, directly or through their folder; all of
    /// them for Scratch.
    package var reach: ConnectionReach {
        caller == .scratch ? .everything : .agent(caller)
    }

    /// The folders it may file into: those bound to no one or to its project, not to all; all of them for Scratch.
    package var folderReach: ConnectionReach {
        guard case .project(let key) = caller else { return .everything }
        return .filing(key)
    }

    /// What it may change: everything for Scratch, else what is bound to its project and to nothing else.
    package var changes: ConnectionBinding? {
        guard case .project(let key) = caller else { return nil }
        return ConnectionBinding(projects: [key])
    }

    /// Whether it reaches the connection `name`.
    package func reaches(_ name: String) -> Bool {
        snapshot.reaches(name, as: reach)
    }

    /// What it lists, in the order of the user's list, so it names them as the user sees them.
    package var listed: [ConnectionEntry] {
        snapshot.listed.filter { reaches($0.name) }
    }

    // MARK: - connection_delete

    /// The connection `connection_delete` deletes, checked: there, reached, and its own to change.
    ///
    /// - Throws: ``AutomationToolRefusal`` with the words for the agent.
    package func deleted(_ arguments: [String: JSONValue]) throws(AutomationToolRefusal) -> String {
        // Another project's connection is not there for the caller, so it is refused as if it were not.
        guard let name = arguments["name"]?.stringValue, snapshot.entry(named: name) != nil, reaches(name) else {
            throw AutomationToolRefusal("There is no such connection: connection_list shows them.")
        }
        try checkOwn(name)
        return name
    }

    /// Refuses a delete of a connection automations use: the agent's word alone may not stop the user's automations.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - users: The automations that use it, `nil` while Drakkar still reads them.
    /// - Throws: ``AutomationToolRefusal`` while any uses it.
    package func checkUnused(_ name: String, users: [ConnectionUser]?) throws(AutomationToolRefusal) {
        guard let users else {
            throw AutomationToolRefusal("Drakkar is still reading the automations. Try again in a moment.")
        }
        guard !users.isEmpty else { return }
        throw AutomationToolRefusal(
            "\(name) is used by \(named(users)): ask the user to delete it in Settings › Connections, or change those "
                + "automations first."
        )
    }

    package static func checkUnusedToAllow(_ name: String, users: [ConnectionUser]?) throws(ConnectionsBookError) {
        guard let users else {
            throw ConnectionsBookError("Drakkar is still reading the automations. Try again in a moment.")
        }
        guard !users.isEmpty else { return }
        let names = users.map(\.name).joined(separator: ", ")
        throw ConnectionsBookError("\(name) is used by \(names) now. Delete it yourself, or change those first.")
    }

    /// The automations of `users` as `connection_delete` names them: all of them to the agent of Scratch, to an agent
    /// of a project those of its project, the others only counted.
    private func named(_ users: [ConnectionUser]) -> String {
        guard case .project(let key) = caller else { return users.map(\.name).joined(separator: ", ") }
        let own = users.filter { user in user.projectPath.flatMap(SyncedConnection.rootKey) == key }
        let others = users.count - own.count
        let counted = others == 0 ? [] : ["\(plural(others, "automation")) of other projects or none"]
        return (own.map(\.name) + counted).joined(separator: ", ")
    }

    package static func deletedAnswer(_ name: String) -> JSONValue {
        [
            "connection": .string(name), "deleted": true, "waits_for_allow": false,
            "note": "The user can undo it for a while from the notice.",
        ]
    }

    package static func deletionAsked(_ name: String) -> JSONValue {
        [
            "connection": .string(name), "deleted": false, "waits_for_allow": true,
            "note": .string(notYet("the deletion")),
        ]
    }

    private static func notYet(_ change: String) -> String {
        AgentRequestText.notYet(change, of: "the connection", in: "Settings › Connections")
    }

    // MARK: - connection_save

    /// What one `connection_save` asks for, checked against what the caller may do.
    package struct SaveRequest: Sendable, Hashable {
        /// The connection renamed, `nil` when the call renames nothing.
        package var renamedFrom: String?
        /// The name it is saved under, the new one of a rename.
        package var name: String
        /// The folder it goes to: `""` for none, `nil` to stay.
        package var folder: String?
        /// What it proposes, `nil` for a rename alone.
        package var proposal: Connection?
        /// Whether it adds a connection.
        package var isNew: Bool
    }

    /// Reads and checks what `connection_save` asks for, before anything changes.
    ///
    /// - Throws: ``AutomationToolRefusal`` with the words for the agent.
    package func saveRequest(_ arguments: [String: JSONValue]) throws(AutomationToolRefusal) -> SaveRequest {
        var arguments = arguments
        let folder = try folder(in: arguments.removeValue(forKey: AutomationMCPTools.folderKey))
        let renamedFrom = try Self.renaming(in: &arguments)
        let name = arguments["name"]?.stringValue
        try checkReach(renamedFrom: renamedFrom, name: name, folder: folder)
        let isNew = renamedFrom == nil && name.flatMap(snapshot.entry(named:)) == nil
        if let changed = renamedFrom ?? (isNew ? nil : name) { try checkOwn(changed) }
        // Checked before the rename, so a refused proposal leaves the connection as it was.
        let onlyRenames = renamedFrom != nil && Set(arguments.keys).isSubset(of: ["name", "kind"])
        let proposal: Connection?
        do throws(ConnectionProposalError) {
            proposal = onlyRenames ? nil : try ConnectionProposal.parse(arguments, folding: fold)
        } catch {
            throw AutomationToolRefusal(error.message)
        }
        try checkHiddenNames(renamedFrom: renamedFrom, name: name, folder: folder, kind: proposal?.kind)
        return SaveRequest(
            renamedFrom: renamedFrom,
            name: name ?? "",
            folder: folder,
            proposal: proposal,
            isNew: isNew
        )
    }

    /// Refuses a rename of a connection that is not there.
    package func checkRenamable(_ name: String) throws(AutomationToolRefusal) {
        guard snapshot.entry(named: name) == nil else { return }
        throw AutomationToolRefusal("There is no connection \(name) to rename: connection_list shows them.")
    }

    /// The folder of that name in any case, `nil` for none.
    package func existingFolder(_ name: String) -> String? {
        snapshot.folders.first { $0.name.equalsIgnoringCase(name) }?.name
    }

    /// Whether `connection_save` binds the connection `name` it added to the caller's project: an agent of a project's,
    /// unless its folder gives it to it already.
    package func bindsNew(_ name: String) -> ConnectionBinding? {
        guard let root, changes != nil, !reaches(name) else { return nil }
        return ConnectionBinding(projects: [root])
    }

    /// What `connection_save` tells the agent it did, before the secrets still to set.
    package static func savedNote(renamedFrom: String?, change: ConnectionChange?, proposed: Bool, missing: [String])
        -> String
    {
        let renamed = renamedFrom.map {
            "Renamed from \($0), with its values, its Allow and the automations that use it. "
        }
        let rest =
            if let change {
                if !proposed {
                    "An earlier change to it still waits for the user's Allow: tell the user to click Allow in "
                        + "Settings › Connections."
                } else if change.isAddition {
                    "It is saved in a file on this Mac, not in your branch. It waits for the user's Allow and does not "
                        + "work until then: tell the user to click Allow in Settings › Connections."
                } else {
                    notYet("the change")
                }
            } else {
                "Nothing changed that needs the user's Allow."
            }
        var note = (renamed ?? "") + rest
        if !missing.isEmpty {
            note += " Ask the user to set \(missing.joined(separator: ", ")) there: you, the agent, never see a value."
        }
        return note
    }

    /// Why a rename went but the proposal after it did not.
    package static func renamedFirst(_ reason: String) -> String {
        "It is renamed, the rest is not saved: \(reason)"
    }

    /// Why a connection was saved but not filed as asked.
    package static func notFiled(_ reason: String) -> String {
        "The connection is saved, but not filed: \(reason)"
    }

    /// Why a connection an agent of a project added was saved but not bound to its project.
    package static func notBound(_ reason: String) -> String {
        "The connection is saved, but not bound to this project: \(reason)"
    }

    /// Why a machine that keeps only the Mac's connections changes none: the Mac's sync would put them back.
    package static let onlyOnTheMac =
        "Not changed: you run on a server, and Drakkar changes connections only on the user's Mac, which sends them to "
        + "its servers. Ask the user to do it in Drakkar's Settings › Connections."

    /// Refuses a change by an agent of a project of the connection `name` that is not bound to its project alone:
    /// one bound to no project or to other projects too is the user's to change.
    package func checkOwn(_ name: String) throws(AutomationToolRefusal) {
        guard let own = changes else { return }
        guard reaches(name) else {
            throw AutomationToolRefusal(
                "\(name) is not this project's connection: only the user changes it, in Settings › Connections."
            )
        }
        guard snapshot.binding(of: name).keyed == own else {
            throw AutomationToolRefusal(
                "\(name) is shared beyond this project: only the user changes it, in Settings › Connections."
            )
        }
    }

    /// Refuses what `connection_save` asks of a folder bound to another project: its connections, a rename into it
    /// and a move into it; the words name the folder alone, nothing in it.
    private func checkReach(renamedFrom: String?, name: String?, folder: String?) throws(AutomationToolRefusal) {
        if let from = renamedFrom, !reaches(from) {
            throw AutomationToolRefusal("There is no connection \(from) to rename: connection_list shows them.")
        }
        if let name, let named = ConnectionName.folder(of: name), !snapshot.reaches(folder: named, as: folderReach) {
            throw AutomationToolRefusal("\(closedFolder(named)) Choose another folder.")
        }
        let target = target(of: folder)
        if let target: String? = target, let target, !snapshot.reaches(folder: target, as: folderReach) {
            throw AutomationToolRefusal("\(closedFolder(target)) Choose another folder.")
        }
        try checkBinding(renamedFrom: renamedFrom, name: name, target: target)
    }

    /// The folder `connection_save` files into: the folder of that name in any case, `nil` inside for the top level,
    /// `nil` for staying where it is.
    private func target(of folder: String?) -> String?? {
        folder.map { folder -> String? in
            guard !folder.isEmpty else { return nil }
            return existingFolder(folder) ?? folder
        }
    }

    /// Refuses a rename or a move between folders bound differently, Scratch's too: it would carry the connection's
    /// Allow and values to agents and automations the user did not give them to.
    ///
    /// A new connection is not moved: it starts where it is filed.
    private func checkBinding(renamedFrom: String?, name: String?, target: String??) throws(AutomationToolRefusal) {
        func bindings(_ folder: String?) -> ConnectionBinding {
            folder.map(snapshot.bindings.folder) ?? .none
        }
        let existing = renamedFrom ?? name.flatMap { snapshot.entry(named: $0) == nil ? nil : $0 }
        guard let existing else { return }
        let source = ConnectionName.folder(of: existing)
        let renamedInto = name.flatMap(ConnectionName.folder(of:))
        let destination = target ?? renamedInto
        // The rename runs before the move, each on its own: the name it takes on the way counts too.
        let isSame = bindings(source) == bindings(destination) && bindings(source) == bindings(renamedInto)
        guard !isSame else { return }
        throw AutomationToolRefusal(
            "Only the user moves a connection between folders bound differently: ask them to "
                + "move it in Settings › Connections."
        )
    }

    /// Refuses a name that would clash with a connection the caller doesn't reach, without naming that connection.
    private func checkHiddenNames(
        renamedFrom: String?,
        name: String?,
        folder: String?,
        kind: ConnectionKind?
    ) throws(AutomationToolRefusal) {
        guard let name else { return }
        let target = target(of: folder)
        let hidden = snapshot.shownConnections.filter { !reaches($0.name) }
        guard !hidden.isEmpty else { return }
        let kind = kind ?? snapshot.entry(named: renamedFrom ?? name)?.shown?.kind
        var candidates = [name]
        if let target { candidates.append(ConnectionName.full(ConnectionName.short(of: name), in: target)) }
        // A name there is takes no new name: nothing to clash.
        for candidate in candidates where snapshot.entry(named: candidate) == nil {
            // A kind not known yet is checked both ways: a server's name and a plain secret's env name.
            for each in kind.map({ [$0] }) ?? [.secret, .ssh(SSHServer(host: "h", user: "u", key: .stored))] {
                guard ConnectionName.problem(naming: candidate, kind: each, among: hidden, folders: []) != nil else {
                    continue
                }
                throw AutomationToolRefusal(
                    "Couldn’t save: the name is taken by a connection you, the agent, can't see. Choose another name."
                )
            }
        }
    }

    /// Why a folder is closed to the caller, naming nothing in it.
    private func closedFolder(_ folder: String) -> String {
        snapshot.bindings.folder(folder).allProjects
            ? "\(folder) is a folder of every project: only the user adds to it, in Settings › Connections."
            : "\(folder) is a folder of another project, which you, the agent, can't see or change."
    }

    /// Takes `new_name` out of the arguments; a rename leaves `name` holding the new name.
    ///
    /// - Returns: The connection renamed, `nil` when the call renames nothing.
    private static func renaming(in arguments: inout [String: JSONValue]) throws(AutomationToolRefusal) -> String? {
        guard let value = arguments.removeValue(forKey: AutomationMCPTools.newNameKey), value != .null else {
            return nil
        }
        guard let newName = value.stringValue, !newName.isEmpty else {
            throw AutomationToolRefusal("`new_name` must be a name.")
        }
        guard let name = arguments["name"]?.stringValue, !name.isEmpty else {
            throw AutomationToolRefusal("`name` is required: the connection to rename.")
        }
        guard newName != name else { return nil }
        arguments["name"] = .string(newName)
        return name
    }

    /// The folder `connection_save` asks for: `""` for none, `nil` to leave the connection where it is.
    private func folder(in value: JSONValue?) throws(AutomationToolRefusal) -> String? {
        guard let value, value != .null else { return nil }
        guard let text = value.stringValue else { throw AutomationToolRefusal("`folder` must be text.") }
        if text.isEmpty { return "" }
        guard let name = ConnectionFolder.cleanName(text, folding: fold) else {
            throw AutomationToolRefusal(
                "A folder needs a name; an empty `folder` takes the connection out of its folder."
            )
        }
        return name
    }

    // MARK: - connection_list

    /// A connection as `connection_list` shows it: settings can hold what was pasted, so only what names no value.
    ///
    /// - Parameters:
    ///   - entry: The connection.
    ///   - secretsSet: Whether each of its secrets has a value; one left out is not set.
    ///   - tools: Its tools, or why they can't be read; `nil` for none read.
    /// - Returns: The object of the list.
    package func json(
        of entry: ConnectionEntry,
        secretsSet: [String: Bool],
        tools: Result<[MCPTool], ConnectionCallRefusal>?
    ) -> JSONValue {
        var object: [String: JSONValue] = [
            "connection": .string(entry.name),
            "waits_for_allow": .bool(snapshot.waits(entry.name)),
        ]
        if let folder = snapshot.folder(of: entry.name) { object["folder"] = .string(folder) }
        guard let connection = entry.shown else { return .object(object) }
        object.merge(Self.settings(of: connection)) { _, setting in setting }
        if let shown = snapshot.shownRequest(about: entry.name), !shown.request.change.isAddition {
            object["change_waiting_for_allow"] =
                shown.proposed.map { proposed in
                    var settings = Self.settings(of: proposed)
                    settings["secrets"] = .array(proposed.secretNames.map(JSONValue.string))
                    return .object(settings)
                } ?? "deletion"
        }
        object["secrets"] = .array(
            connection.secretNames.map { ["name": .string($0), "set": .bool(secretsSet[$0] == true)] }
        )
        switch tools {
        case .success(let tools)?: object["tools"] = ConnectionCallTool.json(of: tools)
        case .failure(let refusal)?: object["tools_problem"] = .string(ErrorText.of(refusal))
        case nil: break
        }
        return .object(object)
    }

    private static func settings(of connection: Connection) -> [String: JSONValue] {
        var object: [String: JSONValue] = [:]
        switch connection.kind {
        case .mcpStdio(let server):
            object["kind"] = "mcp"
            object["command"] = .string(server.command)
        case .mcpHTTP(let server):
            object["kind"] = "mcp"
            if let host = URLComponents(string: server.url)?.host { object["host"] = .string(host) }
        case .ssh(let server):
            object["kind"] = "ssh"
            object["host"] = .string(server.host)
            object["user"] = .string(server.user)
            object["port"] = .number(Double(server.port))
        case .secret:
            object["kind"] = "secret"
            object["env"] = .string(ConnectionEnv.variable(of: connection.name))
        }
        return object
    }

    /// The connections among `entries` whose tools `connection_list` reads: the allowed MCP servers and SSH hosts.
    package static func withTools(_ entries: [ConnectionEntry]) -> [String] {
        entries.compactMap { entry -> String? in
            guard let kind = entry.allowed?.kind, kind != .secret else { return nil }
            return entry.name
        }
    }

    /// How long `connection_list` waits for the servers it lists the tools of: it answers within its request's 120
    /// seconds, and a server slower to start is named as such.
    package static let listWait = Duration.seconds(60)

    /// Why a server's tools are not listed when it did not answer within ``listWait``.
    package static let late = ConnectionCallRefusal("Its server did not answer within 60 seconds.")
}
