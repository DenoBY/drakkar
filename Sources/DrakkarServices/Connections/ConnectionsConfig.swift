import DrakkarCore
import DrakkarModel
import Foundation

/// Why a change to the config was not made.
package enum ConnectionsConfigError: Error, Sendable, Hashable, UserFacingError, CustomStringConvertible {
    case invalidName(String)
    case nameTaken(String)
    case noSuchConnection(String)
    /// What is on disk is no longer what the user saw.
    case changedSinceShown(String)
    /// `connections.json` does not parse; only the page's own save may replace it.
    case fileUnreadable(ConnectionConfigError)
    case notSaved(PersistenceError)
    case secrets(ConnectionSecretError)
    case invalidFolderName
    case folderTaken(String)
    case noSuchFolder(String)
    /// The name clashes with another connection's or a folder's, or is Drakkar's own.
    case nameProblem(ConnectionNameProblem)
    /// The folder a connection would move to has a connection of its name, or the like.
    case moveProblem(ConnectionNameProblem)
    case folderProblem(ConnectionFolderProblem)
    /// A folder can't go: `connection`, in it, can't move up to the top level.
    case folderRemoval(connection: String, ConnectionNameProblem)
    /// Folders are still to move into the names of their connections, which the next start tries again.
    case foldersNotInNames
    /// A sign-in of a connection to rename was busy for too long, or the change was cancelled while it waited.
    case signInBusy

    package var description: String {
        switch self {
        case .invalidName(let name):
            "\(name) can't be a connection's name. Use letters, digits, - and _."
        case .nameTaken(let name):
            "There is already a connection \(name). Choose another name."
        case .noSuchConnection(let name):
            "There is no connection \(name) any more."
        case .changedSinceShown(let name):
            "\(name) changed after it was shown. Look at it again."
        case .fileUnreadable(let problem):
            problem.description
        case .notSaved(let error):
            "Couldn't save: \(error.sentence)"
        case .secrets(let error):
            error.description
        case .invalidFolderName:
            "A folder needs a name."
        case .folderTaken(let name):
            "There is already a folder \(name). Choose another name."
        case .noSuchFolder(let name):
            "There is no folder \(name) any more."
        case .nameProblem(let problem):
            "Couldn’t save: \(problem). Choose another name."
        case .moveProblem(let problem):
            "Couldn’t move: \(problem). Rename one of them first."
        case .folderProblem(let problem):
            "Couldn’t save: \(problem). Choose another name."
        case .folderRemoval(let connection, .connectionExists(let other)):
            "Its \(connection) would move up next to \(other). Rename one of them first."
        case .folderRemoval(let connection, let problem):
            "Its \(connection) can't move up: \(problem). Rename one of them first."
        case .foldersNotInNames:
            "Connections in folders are still to take their folders into their names. Open Drakkar again to finish."
        case .signInBusy:
            "A connection is signing in. Try again in a moment."
        }
    }
}

/// What reading the files of a Drakkar from before folders were part of names did to them, once.
package struct ConnectionsMigration: Sendable, Hashable {
    /// The folders whose names became kebab-case.
    package var folders: [ConnectionRename]
    /// The connections that took their folder into their names.
    package var connections: [ConnectionRename]

    package init(folders: [ConnectionRename] = [], connections: [ConnectionRename] = []) {
        self.folders = folders
        self.connections = connections
    }
}

/// The connections of this Mac: `connections.json` and the copy of what the user allowed.
///
/// Agents and editors change `connections.json`; what runs is only ever read from `connections-allowed.json`, which
/// nothing but this type writes, and which no agent tool reaches. So a changed command gets no secret until the
/// user has seen it: a change waits, and the old config works meanwhile. Files hold `${NAME}`, values stay in Keychain.
package actor ConnectionsConfig {
    /// Clears the new names of a change of folders before the values move to them: a deleted connection's values left
    /// under one for its Undo would stay beside the moved ones.
    package typealias NameFreeing = @Sendable ([String]) async throws(ConnectionsConfigError) -> Void

    private static let log = DrakkarLog(.automations)
    /// 2 from when a connection's name holds its folder: version 1 kept connections in folders by their names alone.
    private static let formatVersion = 2

    /// The file agents and editors change.
    package static let fileName = "connections.json"
    /// The copy of what the user allowed.
    package static let allowedFileName = "connections-allowed.json"

    /// The values in Keychain.
    package nonisolated let secrets: ConnectionSecrets
    /// This Mac's sign-ins to MCP servers, kept with the values.
    package nonisolated let signIns: ConnectionSignIns

    private let liveFile: URL
    private let allowedFile: URL
    /// Drakkar's Application Support folder, where the confirmed keys of SSH hosts are.
    private let supportFolder: AppSupportFolder
    /// The renames whose values are on their way in Keychain; it is there only until both files hold the new names.
    private let movingFile: URL
    /// The renames the move of folders into names made, which automations are still to follow.
    private let followFile: URL
    /// True while values move in Keychain for a rename; another one waits in ``waitingToMove``.
    private var isMoving = false
    /// The names ``add(_:)`` writes values under, before the file has them.
    private var importing: Set<String> = []
    private var waitingToMove: [CheckedContinuation<Void, Never>] = []

    /// Takes the files in `folder`.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's Application Support folder.
    ///   - keychain: Where values are, refusing dialogs in anything that can run in the background.
    package init(folder: AppSupportFolder, keychain: any KeychainStore) {
        supportFolder = folder
        liveFile = folder.file(Self.fileName)
        allowedFile = folder.file(Self.allowedFileName)
        movingFile = folder.file("connections-moving.json")
        followFile = folder.file("connections-to-follow.json")
        secrets = ConnectionSecrets(keychain: keychain)
        signIns = ConnectionSignIns(secrets: secrets, folder: folder)
    }

    // MARK: - Reading

    /// Reads both files afresh.
    package func snapshot() -> ConnectionsSnapshot {
        let allowed = readableAllowed()
        let current: [Connection]
        let problem: ConnectionConfigError?
        let layout: ConnectionLayout
        switch readLive() {
        case .success(let connections):
            current = connections
            problem = nil
            layout = self.layout(live: connections, allowed: allowed)
        case .failure(let error):
            current = allowed
            problem = error
            layout = ConnectionLayout.resolved(
                order: nil,
                folders: ConnectionFolder.derived([], connections: allowed),
                connections: allowed
            )
        }
        let names = Set(current.map(\.name)).union(allowed.map(\.name)).sorted()
        return ConnectionsSnapshot(
            entries: names.map { name in
                ConnectionEntry(name: name, current: current.named(name), allowed: allowed.named(name))
            },
            fileProblem: problem,
            fileChanged: fileChanged(),
            folders: layout.folders,
            order: layout.order,
            bindings: allowedBindings(),
            skipped: skippedConnections()
        )
    }

    /// The connections of a kind this Drakkar does not know in either file, each name once.
    private func skippedConnections() -> [SkippedConnection] {
        var names = Set<String>()
        var skipped: [SkippedConnection] = []
        for entry in foreignConnections(in: liveFile, besides: []) + foreignConnections(in: allowedFile, besides: []) {
            let name = entry["name"]?.stringValue
            if let name, !names.insert(name).inserted { continue }
            skipped.append(SkippedConnection(name: name, kind: entry["kind"]?.stringValue ?? ""))
        }
        return skipped.sorted { ($0.name ?? "") < ($1.name ?? "") }
    }

    private func fileChanged() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: liveFile.path(percentEncoded: false)))?[.modificationDate]
            as? Date
    }

    /// Reads what the machines that sync connections get: the allowed copy alone, with the values Keychain holds.
    ///
    /// A copy that does not read fails rather than read as empty, which would remove every connection on them.
    ///
    /// - Parameter asking: Whether Keychain may ask the user.
    /// - Returns: The connections and their values.
    /// - Throws: `ConnectionsSourceError`.
    func syncSource(asking: Bool) async throws(ConnectionsSourceError) -> AllowedConnections {
        guard !isMoving, movingRenames() == nil else { throw .renaming }
        let allowed: [Connection]
        do throws(PersistenceError) {
            allowed = try read(allowedFile)
        } catch {
            throw .unreadable(error)
        }
        let secrets = secrets
        let support = supportFolder
        let source = try await Self.source(
            allowed: allowed,
            bindings: allowedBindings(),
            knownHosts: { SSHKnownHosts.confirmedLines(of: $0, in: support) },
            values: { connection, names throws(KeychainError) in
                try await secrets.values(of: names, in: connection.name, asking: asking)
            }
        )
        // Values move in Keychain ahead of the files: a rename begun during the reads may have taken some.
        guard !isMoving, movingRenames() == nil else { throw .renaming }
        return source
    }

    /// Returns the last allowed config of `name`, whatever `connections.json` says now.
    ///
    /// - Throws: `ConnectionRefusal.waitsForAllow` when only the file has it, `.noSuchConnection` when neither does.
    package func allowedConnection(named name: String) throws(ConnectionRefusal) -> Connection {
        if let connection = readableAllowed().named(name) { return connection }
        // The file's text is not looked at beyond its name, and an unreadable file can name nothing.
        if case .success(let current) = readLive(), current.named(name) != nil { throw .waitsForAllow(name) }
        throw .noSuchConnection(name)
    }

    // MARK: - Changes

    /// Saves what the user wrote in the form.
    ///
    /// New settings or an edit of what was allowed and still on disk run at once. An edit of something changed
    /// outside the form keeps waiting, or a save could approve what the user never saw.
    ///
    /// - Parameters:
    ///   - connection: The settings, under the name they are saved as; ``rename(_:to:)`` changes a name.
    ///   - shown: What the form showed for that name, `nil` when it adds a new one.
    /// - Returns: Whether it runs now.
    /// - Throws: `ConnectionsConfigError`.
    package func saveFromForm(
        _ connection: Connection,
        replacing shown: Connection?
    ) throws(ConnectionsConfigError) -> ConnectionSaveResult {
        try checkName(of: connection)
        var allowed = try allowedForWriting()
        var live = try liveReplacingBroken(with: allowed)
        if shown == nil { try checkNaming(of: connection, live: live, allowed: allowed) }
        let wasUntouched = live.named(connection.name) == shown && allowed.named(connection.name) == shown
        live.put(connection)
        try write(live, to: liveFile)
        guard wasUntouched else { return .waitsForAllow }
        allowed.put(connection)
        try write(allowed, to: allowedFile)
        return .allowed
    }

    /// Writes what an agent proposes: only the file, so it waits for Allow.
    ///
    /// - Parameters:
    ///   - connection: The settings, with `${NAME}` for secrets.
    ///   - asNew: Whether it adds a connection, so one of its name saved since the caller looked is not changed.
    /// - Throws: `ConnectionsConfigError`, `nameTaken` for a name there is when `asNew`; an unreadable file is left
    ///   for the user to fix.
    package func propose(_ connection: Connection, asNew: Bool = false) throws(ConnectionsConfigError) {
        try checkName(of: connection)
        var live = try readableLive()
        let allowed = readableAllowed()
        if asNew || (live.named(connection.name) == nil && allowed.named(connection.name) == nil) {
            try checkNaming(of: connection, live: live, allowed: allowed)
        }
        var proposed = connection
        let kept = [live.named(connection.name), allowed.named(connection.name)].compactMap(\.self).first
        // The environment is the user's mark alone: an agent's version keeps the one the connection has.
        proposed.environment = kept?.environment
        // The servers' key paths are the user's alone: an agent's version keeps those the connection has.
        if case .ssh(var server) = proposed.kind {
            if case .ssh(let current)? = kept?.kind {
                server.machineKeys = current.machineKeys
            } else {
                server.machineKeys = [:]
            }
            proposed.kind = .ssh(server)
        }
        live.put(proposed)
        try write(live, to: liveFile)
    }

    /// Takes the shown version as allowed: it runs from now on, or stops running when an edit took it out.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - shown: ``ConnectionEntry/current`` as the user saw it in the yellow block.
    /// - Throws: `ConnectionsConfigError.changedSinceShown` when the file no longer holds exactly that.
    package func allow(_ name: String, shown: Connection?) throws(ConnectionsConfigError) {
        var allowed = try allowedForWriting()
        guard try readableLive().named(name) == shown else { throw .changedSinceShown(name) }
        guard let shown else {
            guard allowed.named(name) != nil else { throw .noSuchConnection(name) }
            allowed.removeAll { $0.name == name }
            try write(allowed, to: allowedFile)
            return
        }
        // Each file passes the check alone; what runs must pass it as one.
        if let problem = ConnectionName.clash(in: allowed.filter { $0.name != name } + [shown]) {
            throw .nameProblem(problem)
        }
        allowed.put(shown)
        try write(allowed, to: allowedFile)
    }

    /// Deletes a connection the user chose to delete, from both files; its values stay for an Undo.
    ///
    /// - Parameter name: The connection.
    /// - Throws: `ConnectionsConfigError`.
    package func remove(_ name: String) throws(ConnectionsConfigError) {
        var allowed = try allowedForWriting()
        var live = try liveReplacingBroken(with: allowed)
        var layout = currentLayout()
        layout.remove(.connection(name))
        live.removeAll { $0.name == name }
        allowed.removeAll { $0.name == name }
        try write(live, to: liveFile, layout: layout)
        try write(allowed, to: allowedFile, bindings: allowedBindings().removing(connection: name))
    }

    /// Puts back a deleted connection as it stood: what was allowed runs again, what waited for Allow goes on waiting.
    ///
    /// - Parameters:
    ///   - entry: The connection as it was before ``remove(_:)``.
    ///   - binding: Its own binding then.
    ///   - place: Where it stood in the list, which takes it back as far as that place is still there; `nil` for
    ///     the end of the list.
    /// - Throws: `ConnectionsConfigError`; a name taken in the meantime changes nothing.
    package func restore(
        _ entry: ConnectionEntry,
        binding: ConnectionBinding = .none,
        at place: ConnectionListPlace? = nil
    ) throws(ConnectionsConfigError) {
        var allowed = try allowedForWriting()
        var live = try liveReplacingBroken(with: allowed)
        guard live.named(entry.name) == nil, allowed.named(entry.name) == nil else { throw .nameTaken(entry.name) }
        var layout = currentLayout()
        if let current = entry.current { live.put(current) }
        if let version = entry.allowed { allowed.put(version) }
        layout.move(.connection(entry.name), to: place ?? ConnectionListPlace())
        try write(live, to: liveFile, layout: layout)
        try write(allowed, to: allowedFile, bindings: allowedBindings().binding(connection: entry.name, to: binding))
    }

    /// Renames a connection with its values, keeping whether it was allowed.
    ///
    /// A new name in another folder moves it to the end of that folder, or of the list.
    ///
    /// - Parameters:
    ///   - name: The current full name.
    ///   - newName: The new full name.
    /// - Throws: `ConnectionsConfigError`.
    package func rename(_ name: String, to newName: String) async throws(ConnectionsConfigError) {
        let all = try everyConnection()
        guard let connection = all.named(name) else { throw .noSuchConnection(name) }
        guard all.named(newName) == nil else { throw .nameTaken(newName) }
        let folders = currentLayout().folders.map(\.name)
        if let problem = ConnectionName.problem(
            naming: newName,
            kind: connection.kind,
            among: all.filter { $0.name != name },
            folders: folders
        ) {
            throw .nameProblem(problem)
        }
        let folder = ConnectionName.folder(of: newName)
        try await relocate([ConnectionRename(from: name, to: newName)]) { layout in
            guard folder != ConnectionName.folder(of: name) else { return }
            if let folder, !layout.folders.contains(where: { $0.name == folder }) { layout.addFolder(folder) }
            layout.move(.connection(newName), to: ConnectionListPlace(folder: folder))
        }
    }

    /// Gives connections new names with their values, keeping whether each was allowed, and changes the list.
    ///
    /// - Parameters:
    ///   - renames: The connections and their new full names, which the caller checked.
    ///   - freeing: Clears the new names, once they are checked and before values move to them.
    ///   - change: What else changes in the list, after it holds the new names.
    ///   - rebinding: What changes in the bindings of folders, after those of the connections took their new names.
    /// - Throws: `ConnectionsConfigError`.
    private func relocate(
        _ renames: [ConnectionRename],
        freeing: NameFreeing = { _ in },
        layout change: (inout ConnectionLayout) -> Void,
        bindings rebinding: (inout ConnectionBindings) -> Void = { _ in }
    ) async throws(ConnectionsConfigError) {
        // One at a time: a second rename of the same name, let in by a move's await, would put the values back.
        await startMoving()
        defer { endMoving() }
        // A renewal in another process would write its rotated token under the old name, after the move.
        guard let signInLocks = await signIns.lock(renames.flatMap { [$0.from, $0.to] }) else { throw .signInBusy }
        defer { signInLocks.release() }
        try checkFoldersInNames()
        var allowed = try allowedForWriting()
        var live = try readableLive()
        var plainSecrets = Set<String>()
        for rename in renames {
            let versions = [live.named(rename.from), allowed.named(rename.from)].compactMap { $0 }
            guard !versions.isEmpty else { throw .noSuchConnection(rename.from) }
            guard live.named(rename.to) == nil, allowed.named(rename.to) == nil else { throw .nameTaken(rename.to) }
            // A plain secret's name is its env name, so the same check decides for both versions.
            for connection in versions {
                try checkName(of: Connection(name: rename.to, kind: connection.kind))
            }
            if versions.contains(where: { $0.kind == .secret }) { plainSecrets.insert(rename.from) }
        }
        try await freeing(renames.map(\.to))
        try noteMoving(renames)
        var moved: [ConnectionRename] = []
        // A rename Keychain stopped halfway that could not put all its values back: the next start does.
        var isStuck = false
        // What `connections.json` held before it took the new names, while the copy is still to take them.
        var liveBefore: FileBefore?
        do throws(ConnectionsConfigError) {
            try await moveValues(of: renames, plainSecrets: plainSecrets, moved: &moved, isStuck: &isStuck)
            // Read again: the moves let other calls in.
            allowed = try allowedForWriting()
            live = try readableLive()
            for rename in renames where live.named(rename.to) != nil || allowed.named(rename.to) != nil {
                throw .nameTaken(rename.to)
            }
            var layout = currentLayout()
            let newNames = Dictionary(renames.map { ($0.from, $0.to) }) { first, _ in first }
            for rename in renames { layout.rename(.connection(rename.from), to: rename.to) }
            change(&layout)
            let before = try FileBefore(liveFile)
            try write(live.renamed(by: newNames), to: liveFile, layout: layout)
            liveBefore = before
            var bindings = allowedBindings().renamed(connections: renames)
            rebinding(&bindings)
            try write(allowed.renamed(by: newNames), to: allowedFile, bindings: bindings)
        } catch {
            await undoRename(moved, plainSecrets: plainSecrets, isStuck: isStuck, liveBefore: liveBefore, after: error)
            throw error
        }
        signIns.noteRenamed(renames.map(\.from))
        forgetMoving()
    }

    /// Takes back a rename that did not finish: `connections.json` as it was, then the values to the old names.
    private func undoRename(
        _ moved: [ConnectionRename],
        plainSecrets: Set<String>,
        isStuck: Bool,
        liveBefore: FileBefore?,
        after error: ConnectionsConfigError
    ) async {
        if let liveBefore, !liveBefore.putBack() {
            // `connections.json` keeps the new names, so the values stay with them; only the copy lost the rename.
            Self.log.error("A rename the copy missed stayed in connections.json", error: error)
            forgetMoving()
            return
        }
        // The files still name the old names: the values go back to them, or a start would take them for left.
        // What could not go back stays noted, for the next start's ``recoverMoves()``.
        if await moveBack(moved, plainSecrets: plainSecrets), !isStuck { forgetMoving() }
    }

    /// What a file held before a change, to put back when the change cannot finish.
    private struct FileBefore {
        let file: URL
        /// `nil` when there was no file.
        let data: Data?

        init(_ file: URL) throws(ConnectionsConfigError) {
            self.file = file
            do throws(PersistenceError) {
                data = try JSONFile.read(file)
            } catch {
                throw .notSaved(error)
            }
        }

        /// Returns whether the file holds again what it held.
        func putBack() -> Bool {
            guard let data else { return (try? FileManager.default.removeItem(at: file)) != nil }
            do throws(PersistenceError) {
                try JSONFile.write(data, to: file, permissions: 0o600)
                return true
            } catch {
                return false
            }
        }
    }

    /// Moves the values of `renames` one connection at a time, noting in `moved` each that went whole; `isStuck` tells
    /// of one Keychain stopped halfway whose values did not all go back.
    private func moveValues(
        of renames: [ConnectionRename],
        plainSecrets: Set<String>,
        moved: inout [ConnectionRename],
        isStuck: inout Bool
    ) async throws(ConnectionsConfigError) {
        for rename in renames {
            do throws(ConnectionSecrets.MoveFailure) {
                try await secrets.move(
                    from: rename.from,
                    to: rename.to,
                    isPlainSecret: plainSecrets.contains(rename.from)
                )
            } catch {
                isStuck = !error.isBack
                throw .secrets(error.reason)
            }
            moved.append(rename)
        }
    }

    /// Moves the values of `moved` back to their old names, a value the user set there since staying.
    ///
    /// - Returns: Whether all of them went back.
    private func moveBack(_ moved: [ConnectionRename], plainSecrets: Set<String>) async -> Bool {
        var isBack = true
        for rename in moved.reversed() {
            let back = ConnectionRename(from: rename.to, to: rename.from)
            do throws(ConnectionsConfigError) {
                try await moveValues(back, isPlainSecret: plainSecrets.contains(rename.from), keepingNewer: true)
            } catch {
                isBack = false
            }
        }
        return isBack
    }

    private func moveValues(
        _ rename: ConnectionRename,
        isPlainSecret: Bool,
        keepingNewer: Bool = false
    ) async throws(ConnectionsConfigError) {
        do throws(ConnectionSecrets.MoveFailure) {
            try await secrets.move(
                from: rename.from,
                to: rename.to,
                isPlainSecret: isPlainSecret,
                keepingNewer: keepingNewer
            )
        } catch {
            throw .secrets(error.reason)
        }
    }

    // MARK: - Renames under way

    private func startMoving() async {
        if isMoving {
            await withCheckedContinuation { waitingToMove.append($0) }
        } else {
            isMoving = true
        }
    }

    /// Lets the next rename that waits go on, which keeps ``isMoving`` true.
    private func endMoving() {
        if waitingToMove.isEmpty {
            isMoving = false
        } else {
            waitingToMove.removeFirst().resume()
        }
    }

    /// Notes renames whose values are about to move, so that a crash halfway costs no value (``recoverMoves()``).
    private func noteMoving(_ renames: [ConnectionRename]) throws(ConnectionsConfigError) {
        do throws(PersistenceError) {
            try JSONFile.write(JSONFile.encode(renames, for: movingFile), to: movingFile, permissions: 0o600)
        } catch {
            throw .notSaved(error)
        }
    }

    private func forgetMoving() {
        try? FileManager.default.removeItem(at: movingFile)
    }

    private func movingRenames() -> [ConnectionRename]? {
        guard let data = try? JSONFile.read(movingFile) else { return nil }
        return (try? JSONDecoder().decode([ConnectionRename].self, from: data)) ?? []
    }

    /// Puts the values of renames a crash stopped halfway under the names the files hold.
    ///
    /// A rename either file holds under its new name keeps its values there; one the files hold under the old name
    /// gets them back, unless a value the user set since is there. Nothing changes while `connections.json` can't be
    /// read, and what can't go back now stays noted for the next start.
    package func recoverMoves() async {
        await startMoving()
        defer { endMoving() }
        guard let renames = movingRenames(), case .success(let live) = readLive() else { return }
        let allowed = readableAllowed()
        var isBack = true
        for rename in renames {
            let versions = [live.named(rename.from), allowed.named(rename.from)].compactMap { $0 }
            // A rename `connections.json` holds is done; one only the copy holds is a move of folders cut short.
            guard live.named(rename.to) == nil, !versions.isEmpty else { continue }
            if allowed.named(rename.to) != nil, pendingFolders() != nil { continue }
            let back = ConnectionRename(from: rename.to, to: rename.from)
            do throws(ConnectionsConfigError) {
                try await moveValues(back, isPlainSecret: versions.contains { $0.kind == .secret }, keepingNewer: true)
            } catch {
                isBack = false
            }
        }
        if isBack { forgetMoving() }
    }

    /// The renames automations are still to follow once folders moved into names; none while they haven't.
    package func renamesToFollow() -> [ConnectionRename] {
        guard movingRenames() == nil, pendingFolders() == nil, let data = try? JSONFile.read(followFile) else {
            return []
        }
        return (try? JSONDecoder().decode([ConnectionRename].self, from: data)) ?? []
    }

    /// Forgets the renames automations followed.
    package func followed() {
        try? FileManager.default.removeItem(at: followFile)
    }

    /// Adds what the user chose in Import: values go to Keychain first, so the config never names a lost value.
    ///
    /// - Parameter imported: A connection and its values from ``ConnectionImporter``.
    /// - Throws: `ConnectionsConfigError`; a name taken in the meantime changes nothing.
    package func add(_ imported: ImportedConnection) async throws(ConnectionsConfigError) {
        let name = imported.connection.name
        try checkName(of: imported.connection)
        guard snapshot().entry(named: name) == nil, !importing.contains(name) else { throw .nameTaken(name) }
        importing.insert(name)
        defer { importing.remove(name) }
        var written: [String] = []
        do throws(ConnectionsConfigError) {
            do throws(ConnectionSecretError) {
                for (secret, value) in imported.secrets.values.sorted(by: { $0.key < $1.key }) {
                    try await secrets.set(value, for: secret, in: name)
                    written.append(secret)
                }
            } catch {
                throw .secrets(error)
            }
            _ = try saveFromForm(imported.connection, replacing: nil)
        } catch {
            // A connection that took the name meanwhile, as an agent's, would get them.
            for secret in written {
                do throws(ConnectionSecretError) {
                    try await secrets.remove(secret, in: name)
                } catch {
                    Self.log.error("A value of a connection not imported stayed", error: error)
                }
            }
            throw error
        }
    }

    /// Removes the values of connections neither file names, such as those of a delete whose Undo outlived the app.
    ///
    /// A new connection of that name would pick them up. Nothing goes unless both files read cleanly and
    /// `connections.json` is there: a broken or missing file says nothing of what the user has, and must never cost
    /// them their secrets.
    ///
    /// - Returns: How many values went.
    /// - Throws: `ConnectionsConfigError`.
    package func removeLeftValues() async throws(ConnectionsConfigError) -> Int {
        guard FileManager.default.fileExists(atPath: liveFile.path(percentEncoded: false)) else { return 0 }
        // Values on their way to new names belong to names the files don't hold yet.
        guard movingRenames() == nil, pendingFolders() == nil else { return 0 }
        let names: [String]
        do throws(PersistenceError) {
            names = try (read(liveFile) + read(allowedFile)).map(\.name)
        } catch {
            return 0
        }
        do throws(ConnectionSecretError) {
            return try await secrets.removeValues(ofAllBut: Set(names))
        } catch {
            throw .secrets(error)
        }
    }

    // MARK: - Folders and order

    /// Adds a folder at the end of the list, empty or taking a connection out of where it was.
    ///
    /// - Parameters:
    ///   - name: The folder's name as typed; it is kept kebab-case.
    ///   - connection: A connection that moves into it.
    ///   - freeing: Clears its new name before its values move there.
    /// - Returns: The connection's new name.
    /// - Throws: `ConnectionsConfigError`; an unreadable file is left for the user to fix.
    @discardableResult
    package func addFolder(
        _ name: String,
        moving connection: String? = nil,
        freeing: NameFreeing = { _ in }
    ) async throws(ConnectionsConfigError) -> [ConnectionRename] {
        try checkFoldersInNames()
        let live = try readableLive()
        let all = try everyConnection()
        var layout = currentLayout()
        guard let name = ConnectionFolder.cleanName(name) else { throw .invalidFolderName }
        let folders = layout.folders.map(\.name)
        if let problem = ConnectionName.folderProblem(name, connections: all, folders: folders) {
            throw .folderProblem(problem)
        }
        guard let connection else {
            layout.addFolder(name)
            try write(live, to: liveFile, layout: layout)
            return []
        }
        try checkFiled(connection, live: live)
        if let problem = ConnectionName.moveProblem(of: connection, to: name, connections: all, folders: folders) {
            throw .moveProblem(problem)
        }
        let rename = ConnectionRename(
            from: connection,
            to: ConnectionName.full(ConnectionName.short(of: connection), in: name)
        )
        try await relocate([rename], freeing: freeing) { layout in
            layout.addFolder(name)
            layout.move(.connection(rename.to), to: ConnectionListPlace(folder: name))
        }
        return [rename]
    }

    /// Renames a folder, keeping what it holds and where it stands; its connections take the new name.
    ///
    /// - Parameters:
    ///   - name: The current name.
    ///   - newName: The new name as typed; it is kept kebab-case.
    ///   - freeing: Clears the connections' new names before their values move there.
    /// - Returns: The connections' new names.
    /// - Throws: `ConnectionsConfigError`.
    @discardableResult
    package func renameFolder(
        _ name: String,
        to newName: String,
        freeing: NameFreeing = { _ in }
    ) async throws(ConnectionsConfigError) -> [ConnectionRename] {
        try checkFoldersInNames()
        let live = try readableLive()
        let all = try everyConnection()
        var layout = currentLayout()
        guard layout.folders.contains(where: { $0.name == name }) else { throw .noSuchFolder(name) }
        guard let newName = ConnectionFolder.cleanName(newName) else { throw .invalidFolderName }
        guard newName != name else { return [] }
        if let problem = ConnectionName.folderProblem(
            newName,
            renaming: name,
            connections: all,
            folders: layout.folders.map(\.name)
        ) {
            throw .folderProblem(problem)
        }
        let renames = all.filter { $0.folder == name }.map {
            ConnectionRename(from: $0.name, to: ConnectionName.full($0.shortName, in: newName))
        }
        let rebinding = { (bindings: inout ConnectionBindings) in
            bindings = bindings.renamed(connections: [], folder: ConnectionRename(from: name, to: newName))
        }
        guard !renames.isEmpty else {
            layout.rename(.folder(name), to: newName)
            try write(live, to: liveFile, layout: layout)
            try changeAllowedBindings(rebinding)
            return []
        }
        try await relocate(
            renames,
            freeing: freeing,
            layout: { $0.rename(.folder(name), to: newName) },
            bindings: rebinding
        )
        return renames
    }

    /// Removes a folder; what it held stays, outside folders, where the folder stood.
    ///
    /// - Parameters:
    ///   - name: The folder.
    ///   - freeing: Clears the connections' new names before their values move there.
    /// - Returns: The connections' new names.
    /// - Throws: `ConnectionsConfigError`, `.folderRemoval` when one of them can't move up.
    @discardableResult
    package func removeFolder(
        _ name: String,
        freeing: NameFreeing = { _ in }
    ) async throws(ConnectionsConfigError) -> [ConnectionRename] {
        try checkFoldersInNames()
        let live = try readableLive()
        let all = try everyConnection()
        var layout = currentLayout()
        guard layout.folders.contains(where: { $0.name == name }) else { throw .noSuchFolder(name) }
        if let refused = ConnectionName.removalProblem(of: name, connections: all, folders: layout.folders.map(\.name))
        {
            throw .folderRemoval(connection: refused.name, refused.problem)
        }
        let renames = all.filter { $0.folder == name }.map { ConnectionRename(from: $0.name, to: $0.shortName) }
        // What it held comes out to the top level with its own bindings alone.
        let unbinding = { (bindings: inout ConnectionBindings) in bindings = bindings.removing(folder: name) }
        guard !renames.isEmpty else {
            layout.remove(.folder(name))
            try write(live, to: liveFile, layout: layout)
            try changeAllowedBindings(unbinding)
            return []
        }
        try await relocate(renames, freeing: freeing, layout: { $0.remove(.folder(name)) }, bindings: unbinding)
        return renames
    }

    /// Binds a folder to the agents of projects: whatever it holds, and whatever is filed there later.
    ///
    /// Only the user binds, in Settings, so it needs no Allow, and only the copy of what the user allowed keeps it: a
    /// binding gives access, and `connections.json`, which agents change, gives none.
    ///
    /// - Parameters:
    ///   - name: The folder.
    ///   - binding: Its projects, by root; ``ConnectionBinding/none`` for nobody.
    /// - Throws: `ConnectionsConfigError`.
    package func bind(folder name: String, to binding: ConnectionBinding) throws(ConnectionsConfigError) {
        try checkFoldersInNames()
        guard currentLayout().folders.contains(where: { $0.name == name }) else { throw .noSuchFolder(name) }
        try changeAllowedBindings { $0 = $0.binding(folder: name, to: Self.keyed(binding)) }
    }

    /// Binds a connection to the agents of projects, beside its folder's.
    ///
    /// - Parameters:
    ///   - name: The connection, from either file.
    ///   - binding: Its own projects, by root; ``ConnectionBinding/none`` for none beside its folder's.
    /// - Throws: `ConnectionsConfigError`.
    package func bind(connection name: String, to binding: ConnectionBinding) throws(ConnectionsConfigError) {
        try checkFiled(name, live: try readableLive())
        try changeAllowedBindings { $0 = $0.binding(connection: name, to: Self.keyed(binding)) }
    }

    private static func keyed(_ binding: ConnectionBinding) -> ConnectionBinding {
        binding.keyed
    }

    /// Changes the bindings the copy keeps, keeping what it allows.
    private func changeAllowedBindings(_ change: (inout ConnectionBindings) -> Void) throws(ConnectionsConfigError) {
        var bindings = allowedBindings()
        let was = bindings
        change(&bindings)
        guard bindings != was else { return }
        try write(try allowedForWriting(), to: allowedFile, bindings: bindings)
    }

    /// What the user bound, as the copy keeps it; nothing while it can't be read.
    ///
    /// A copy from before connections had bindings of their own binds folders to one project each, which stays each
    /// folder's. `connections.json` of then bound them too, but agents write that file, and a binding now gives access.
    private func allowedBindings() -> ConnectionBindings {
        guard let data = try? JSONFile.read(allowedFile),
            let stored = try? JSONDecoder().decode(StoredConnections.self, from: data)
        else { return ConnectionBindings() }
        if let bindings = stored.bindings { return bindings.keyed }
        var folders: [String: String] = [:]
        for (folder, project) in stored.projects {
            if let key = ConnectionReach.key(project) { folders[folder] = key }
        }
        return ConnectionBindings(folders: folders.mapValues { ConnectionBinding(projects: [$0]) })
    }

    /// Writes the bindings of a copy from before connections had bindings of their own in the new form, once.
    ///
    /// A folder bound to a project is bound to that project alone, one shared by every project is bound to nobody,
    /// and so is every connection outside folders. Automations keep what they had; agents get only what the user binds next.
    private func keepLegacyBindings() throws(ConnectionsConfigError) {
        guard let data = try? JSONFile.read(allowedFile),
            let stored = try? JSONDecoder().decode(StoredConnections.self, from: data), stored.bindings == nil
        else { return }
        // Written even when empty: from then on only `bound_to` counts.
        let legacy = allowedBindings()
        try write(try allowedForWriting(), to: allowedFile, bindings: legacy)
    }

    /// Fails when an automation of the project at `project`, `nil` for none, may not take one of `names`: one not bound
    /// to its project; one of no project takes all.
    ///
    /// What runs is checked here, whatever the page showed: the files can change outside Drakkar.
    ///
    /// - Parameters:
    ///   - names: The connections, by full name.
    ///   - project: The automation's project.
    /// - Throws: `ConnectionRefusal.notBoundToProject`.
    package func checkReach(of names: [String], from project: String?) throws(ConnectionRefusal) {
        let shown = snapshot()
        for name in names where shown.boundElsewhere(name, against: .project(project)) != nil {
            throw .notBoundToProject(name)
        }
    }

    /// Files a connection at the end of a folder, or with `nil` takes it out to the top level, last of the connections
    /// outside folders.
    ///
    /// - Parameters:
    ///   - connection: The connection, from either file.
    ///   - folder: The folder, `nil` for none.
    ///   - freeing: Clears its new name before its values move there.
    /// - Returns: The connection's new name.
    /// - Throws: `ConnectionsConfigError`.
    @discardableResult
    package func file(
        _ connection: String,
        in folder: String?,
        freeing: NameFreeing = { _ in }
    ) async throws(ConnectionsConfigError) -> [ConnectionRename] {
        let layout = currentLayout()
        let place =
            folder.map { ConnectionListPlace(folder: $0) }
            ?? layout.folder(of: connection).map { layout.place(under: $0) }
        guard let place else {
            try checkFiled(connection, live: try readableLive())
            return []
        }
        return try await move(.connection(connection), to: place, freeing: freeing)
    }

    /// Moves a connection or a folder to another place in the list; a connection that changes folder takes its name.
    ///
    /// - Parameters:
    ///   - item: The connection, from either file, or the folder.
    ///   - place: Where it goes; a folder only goes to the top level.
    ///   - freeing: Clears the connection's new name before its values move there.
    /// - Returns: The connection's new name when it changed folder.
    /// - Throws: `ConnectionsConfigError`, `.moveProblem` when the folder it goes to has its name.
    @discardableResult
    package func move(
        _ item: ConnectionListItem,
        to place: ConnectionListPlace,
        freeing: NameFreeing = { _ in }
    ) async throws(ConnectionsConfigError) -> [ConnectionRename] {
        try checkFoldersInNames()
        let live = try readableLive()
        var layout = currentLayout()
        switch item {
        case .connection(let name): try checkFiled(name, live: live)
        case .folder(let name):
            guard layout.folders.contains(where: { $0.name == name }) else { throw .noSuchFolder(name) }
        }
        if let folder = place.folder, !layout.folders.contains(where: { $0.name == folder }) {
            throw .noSuchFolder(folder)
        }
        if case .connection(let name) = item, place.folder != ConnectionName.folder(of: name) {
            let all = try everyConnection()
            let folders = layout.folders.map(\.name)
            if let problem = ConnectionName.moveProblem(of: name, to: place.folder, connections: all, folders: folders)
            {
                throw .moveProblem(problem)
            }
            let rename = ConnectionRename(
                from: name,
                to: ConnectionName.full(ConnectionName.short(of: name), in: place.folder)
            )
            try await relocate([rename], freeing: freeing) { $0.move(.connection(rename.to), to: place) }
            return [rename]
        }
        guard layout.move(item, to: place) else { return [] }
        try write(live, to: liveFile, layout: layout)
        return []
    }

    // MARK: - Folders in names

    /// Takes folders into the names of the connections in them, once, for the files of a Drakkar from before that.
    ///
    /// A folder's name becomes kebab-case first, never one that a connection outside folders or Drakkar's own server
    /// has; a connection whose name the folder would spoil, such as a plain secret's env name, stays outside it. The
    /// values in Keychain follow. Until `connections.json` is written in the new format nothing else changes the
    /// list, and a failure halfway is tried again on the next start, after ``recoverMoves()``.
    ///
    /// - Returns: What changed, `nil` when the files needed nothing.
    /// - Throws: `ConnectionsConfigError`.
    package func moveFoldersIntoNames() async throws(ConnectionsConfigError) -> ConnectionsMigration? {
        await startMoving()
        defer { endMoving() }
        guard let stored = pendingFolders() else { return nil }
        let plan = try migrationPlan(stored, live: try readableLive(), allowed: readableAllowed())
        try noteMoving(plan.migration.connections)
        for rename in plan.migration.connections {
            try await moveValues(rename, isPlainSecret: plan.kinds[rename.from] == .secret)
        }
        // Read again: the moves let other calls in, and what they wrote stays.
        guard let fresh = pendingFolders() else {
            forgetMoving()
            return nil
        }
        let newNames = Dictionary(plan.migration.connections.map { ($0.from, $0.to) }) { first, _ in first }
        let folderNames = Dictionary(plan.migration.folders.map { ($0.from, $0.to) }) { first, _ in first }
        let live = try readableLive().renamed(by: newNames)
        let allowed = readableAllowed().renamed(by: newNames)
        let folders = ConnectionFolder.normalized(fresh.folders).map { folder in
            ConnectionFolder(
                name: folderNames[folder.name] ?? folder.name,
                connections: folder.connections.compactMap { newNames[$0] }
            )
        }
        let order = fresh.order?.map { item -> ConnectionListItem in
            guard case .folder(let name) = item else { return item }
            return .folder(folderNames[name] ?? name)
        }
        let liveNames = Set(live.map(\.name))
        let layout = ConnectionLayout.resolved(
            order: order,
            folders: folders,
            connections: live + allowed.filter { !liveNames.contains($0.name) }
        )
        if !plan.migration.connections.isEmpty {
            do throws(PersistenceError) {
                let data = try JSONFile.encode(plan.migration.connections, for: followFile)
                try JSONFile.write(data, to: followFile, permissions: 0o600)
            } catch {
                throw .notSaved(error)
            }
        }
        // The copy first: `connections.json` in the new format is what ends the tries, so an earlier failure leaves
        // a try that renames nothing twice.
        try write(allowed, to: allowedFile)
        try write(live, to: liveFile, layout: layout, endingFoldersMove: true)
        forgetMoving()
        return plan.migration
    }

    private struct MigrationPlan {
        var migration = ConnectionsMigration()
        var kinds: [String: ConnectionKind]
    }

    /// The new names the folders and their connections take, each checked against what is already placed.
    private func migrationPlan(
        _ stored: StoredConnections,
        live: [Connection],
        allowed: [Connection]
    ) throws(ConnectionsConfigError) -> MigrationPlan {
        let liveNames = Set(live.map(\.name))
        // A name with a folder in a copy beside a file without them is one an earlier try renamed before it was cut
        // short: the connection in the file takes it again, so it is not one of its own.
        let connections = live + allowed.filter { !liveNames.contains($0.name) && $0.folder == nil }
        let folders = ConnectionFolder.normalized(stored.folders)
        let filed = Set(folders.flatMap(\.connections))
        var placed = connections.filter { !filed.contains($0.name) }
        var taken = Set(placed.map { $0.name.lowercased() }).union(filed.map { $0.lowercased() })
        taken.insert(ConnectionName.reserved)
        var plan = MigrationPlan(kinds: Dictionary(connections.map { ($0.name, $0.kind) }) { first, _ in first })
        var stayed: [Connection] = []
        for folder in folders {
            let name = FlowSlug.make(from: folder.name, taken: taken, fallback: "folder", reserved: [])
            taken.insert(name)
            if name != folder.name { plan.migration.folders.append(ConnectionRename(from: folder.name, to: name)) }
            for member in folder.connections {
                guard let kind = plan.kinds[member] else { continue }
                let renamed = Connection(name: ConnectionName.full(member, in: name), kind: kind)
                guard ConnectionName.isValid(renamed.name, kind: kind),
                    ConnectionName.problem(naming: renamed.name, kind: kind, among: placed, folders: []) == nil
                else {
                    stayed.append(Connection(name: member, kind: kind))
                    continue
                }
                placed.append(renamed)
                plan.migration.connections.append(ConnectionRename(from: member, to: renamed.name))
            }
        }
        // What stays outside folders is checked last: a folder's new name may have come after it.
        if let problem = ConnectionName.clash(in: placed + stayed) {
            throw .nameProblem(problem)
        }
        return plan
    }

    /// The file of a Drakkar from before folders were in names, while it has folders still to move into them.
    private func pendingFolders() -> StoredConnections? {
        guard let data = try? JSONFile.read(liveFile),
            let stored = try? JSONDecoder().decode(StoredConnections.self, from: data),
            stored.version < Self.formatVersion, !stored.folders.isEmpty
        else { return nil }
        return stored
    }

    /// Fails while folders are still to move into names: until then the list keeps the format its names have.
    private func checkFoldersInNames() throws(ConnectionsConfigError) {
        if pendingFolders() != nil { throw .foldersNotInNames }
    }

    /// Fails unless the page shows `connection`: either file may hold it, as when an edit took it out of one.
    private func checkFiled(_ connection: String, live: [Connection]) throws(ConnectionsConfigError) {
        guard live.named(connection) != nil || readableAllowed().named(connection) != nil else {
            throw .noSuchConnection(connection)
        }
    }

    /// The order and folders `connections.json` keeps; none while it can't be read, as they only sort what it holds.
    private func storedLayout() -> (order: [ConnectionListItem]?, folders: [ConnectionFolder]) {
        guard let data = try? JSONFile.read(liveFile),
            let stored = try? JSONDecoder().decode(StoredConnections.self, from: data)
        else { return (nil, []) }
        return (stored.order, stored.folders)
    }

    /// The list's order for what the two files hold.
    private func layout(live: [Connection], allowed: [Connection]) -> ConnectionLayout {
        let stored = storedLayout()
        let names = Set(live.map(\.name))
        let connections = live + allowed.filter { !names.contains($0.name) }
        // Folders still to move into names keep their connections by those names alone.
        let folders =
            pendingFolders() == nil
            ? ConnectionFolder.derived(stored.folders, connections: connections) : stored.folders
        return ConnectionLayout.resolved(order: stored.order, folders: folders, connections: connections)
    }

    /// The list's order as the files stand before a change: what the change adds is not in it, so it comes last.
    private func currentLayout() -> ConnectionLayout {
        let live: [Connection]
        do throws(PersistenceError) {
            live = try read(liveFile)
        } catch {
            live = []
        }
        return layout(live: live, allowed: readableAllowed())
    }

    // MARK: - Files

    private func checkName(of connection: Connection) throws(ConnectionsConfigError) {
        guard Self.isValidName(connection) else { throw .invalidName(connection.name) }
    }

    /// Fails when a new connection's name clashes with another's or a folder's (``ConnectionName/problem``).
    private func checkNaming(
        of connection: Connection,
        live: [Connection],
        allowed: [Connection]
    ) throws(ConnectionsConfigError) {
        let names = Set(live.map(\.name))
        let others = (live + allowed.filter { !names.contains($0.name) }).filter { $0.name != connection.name }
        // A skipped connection would go with the file's next write under a new one of its name.
        let skipped = skippedConnections().compactMap(\.name)
        if live.named(connection.name) != nil || allowed.named(connection.name) != nil
            || skipped.contains(connection.name)
        {
            throw .nameTaken(connection.name)
        }
        let folders = layout(live: live, allowed: allowed).folders.map(\.name)
        if let problem = ConnectionName.problem(
            naming: connection.name,
            kind: connection.kind,
            among: others,
            folders: folders
        ) {
            throw .nameProblem(problem)
        }
    }

    /// Every connection the page shows: the file's, and those an edit took out of it that still run.
    private func everyConnection() throws(ConnectionsConfigError) -> [Connection] {
        let live = try readableLive()
        let names = Set(live.map(\.name))
        return live + readableAllowed().filter { !names.contains($0.name) }
    }

    /// Whether a name can be a tool's prefix, a Keychain account's first part and a subcommand's argument.
    private static func isValidName(_ connection: Connection) -> Bool {
        ConnectionName.isValid(connection.name, kind: connection.kind)
    }

    /// The file for a change that must not replace it when it does not parse.
    private func readableLive() throws(ConnectionsConfigError) -> [Connection] {
        switch readLive() {
        case .success(let connections): return connections
        case .failure(let problem): throw .fileUnreadable(problem)
        }
    }

    private func readLive() -> Result<[Connection], ConnectionConfigError> {
        do throws(PersistenceError) {
            return .success(try read(liveFile))
        } catch {
            return .failure(Self.problem(with: error))
        }
    }

    /// The allowed copy; one that can't be read allows nothing, so nothing runs that the user did not allow.
    private func readableAllowed() -> [Connection] {
        do throws(PersistenceError) {
            return try read(allowedFile)
        } catch {
            Self.log.error("Unreadable allowed connections, nothing runs:")
            return []
        }
    }

    /// The allowed copy for adding to it: a broken one goes aside, a newer Drakkar's stays untouched.
    private func allowedForWriting() throws(ConnectionsConfigError) -> [Connection] {
        do throws(PersistenceError) {
            return try read(allowedFile)
        } catch {
            if case .unsupportedVersion = error { throw .notSaved(error) }
            _ = JSONFile.setAside(allowedFile)
            return []
        }
    }

    /// The file for the page's own save: a broken one goes aside, and the last allowed config takes its place.
    private func liveReplacingBroken(with allowed: [Connection]) throws(ConnectionsConfigError) -> [Connection] {
        do throws(PersistenceError) {
            return try read(liveFile)
        } catch {
            if case .unsupportedVersion = error { throw .notSaved(error) }
            guard JSONFile.setAside(liveFile) != nil else { throw .notSaved(error) }
            return allowed
        }
    }

    private func read(_ file: URL) throws(PersistenceError) -> [Connection] {
        guard let data = try JSONFile.read(file) else { return [] }
        let path = file.path(percentEncoded: false)
        let stored: StoredConnections
        do {
            stored = try JSONDecoder().decode(StoredConnections.self, from: data)
        } catch {
            throw .invalidData(path: path, reason: Self.reason(of: error))
        }
        guard stored.version <= Self.formatVersion else {
            throw .unsupportedVersion(path: path, version: stored.version)
        }
        var seen = Set<String>()
        for connection in stored.connections {
            guard Self.isValidName(connection) else {
                throw .invalidData(path: path, reason: "\(connection.name) can't be a connection's name")
            }
            guard seen.insert(connection.name).inserted else {
                throw .invalidData(path: path, reason: "\(connection.name) is there twice")
            }
        }
        // A tool's name and an agent's server tell connections apart only this way, whatever wrote the file.
        if let clash = ConnectionName.clash(in: stored.connections) {
            throw .invalidData(path: path, reason: clash.description)
        }
        if !stored.foreign.isEmpty {
            Self.log.info(
                "Connections of a kind this Drakkar does not know are left out",
                detail: "\(stored.foreign.count)"
            )
        }
        return stored.connections
    }

    /// Writes a file; `connections.json` keeps the list's order unless `layout` gives a new one, the copy has none.
    ///
    /// `endingFoldersMove` is only for the move of folders into names, which writes the new format at last.
    private func write(
        _ connections: [Connection],
        to file: URL,
        layout: ConnectionLayout? = nil,
        bindings: ConnectionBindings? = nil,
        endingFoldersMove: Bool = false
    ) throws(ConnectionsConfigError) {
        // An old `connections.json` may hold a folder's project the copy lacks: the copy takes it before it goes.
        if file == liveFile { try keepLegacyBindings() }
        // The order only sorts the page, so a change to a connection, an agent's too, leaves it as it was. A file
        // from before the order was kept gets the order its list had, so what this change adds comes last.
        let kept = file == liveFile ? layout ?? currentLayout() : nil
        // A file whose folders are still to move into names stays as it is but for its connections: the move needs
        // its folders as they were, and the new format would end its tries.
        let pending = file == liveFile && !endingFoldersMove ? pendingFolders() : nil
        // The copy keeps the bindings the user set unless this change sets them.
        let bound = file == allowedFile ? bindings ?? allowedBindings() : nil
        do throws(PersistenceError) {
            var stored = StoredConnections(
                version: pending?.version ?? Self.formatVersion,
                connections: connections,
                folders: pending?.folders ?? kept?.folders ?? [],
                order: pending.map(\.order) ?? kept?.order,
                bindings: bound
            )
            stored.foreign = foreignConnections(in: file, besides: connections)
            // Owner only: a value pasted as it is instead of `${NAME}` would otherwise be readable by anyone.
            try JSONFile.write(JSONFile.encode(stored, for: file), to: file, permissions: 0o600)
        } catch {
            throw .notSaved(error)
        }
    }

    /// The connections of a kind this Drakkar does not know that `file` holds, but those `connections` take the name
    /// of.
    private func foreignConnections(in file: URL, besides connections: [Connection]) -> [JSONValue] {
        guard let data = (try? JSONFile.read(file)) ?? nil,
            let stored = try? JSONDecoder().decode(StoredConnections.self, from: data)
        else { return [] }
        let names = Set(connections.map(\.name))
        return stored.foreign.filter { entry in entry["name"]?.stringValue.map { !names.contains($0) } ?? true }
    }

    private static func problem(with error: PersistenceError) -> ConnectionConfigError {
        let fix = "The last allowed config keeps working until it is fixed."
        switch error {
        case .invalidData(_, let reason), .readFailed(_, let reason), .writeFailed(_, let reason):
            return ConnectionConfigError(message: "\(fileName) can't be read: \(reason).", fix: fix)
        case .unsupportedVersion:
            return ConnectionConfigError(message: "\(fileName) was written by a newer Drakkar.", fix: fix)
        }
    }

    /// The decoder's words for a bad file: it names keys and a place in the text, and quotes at most one character.
    private static func reason(of error: any Error) -> String {
        switch error as? DecodingError {
        case .keyNotFound(let key, _):
            return "\"\(key.stringValue)\" is missing"
        case .typeMismatch(_, let context), .valueNotFound(_, let context):
            return context.debugDescription
        case .dataCorrupted(let context):
            let underlying = context.underlyingError.map { $0 as NSError }
            return underlying?.userInfo[NSDebugDescriptionErrorKey] as? String ?? context.debugDescription
        default:
            return "the text does not parse"
        }
    }
}

/// Both files' format; only `connections.json` has `order` and `folders`, and only the copy has `bound_to`.
///
/// A connection of a kind this Drakkar does not know, such as one a newer Drakkar added, is not read and is written back
/// as it was.
private struct StoredConnections: Codable {
    var version: Int
    var connections: [Connection]
    /// The connections of a kind this Drakkar does not know, as the file has them.
    var foreign: [JSONValue] = []
    var folders: [ConnectionFolder]
    /// The top level of the list, `nil` in the copy and in a file from before the order was kept.
    var order: [ConnectionListItem]?
    /// Who the user bound folders and connections to; only the copy keeps them, and `nil` in a copy from before
    /// connections had bindings of their own.
    var bindings: ConnectionBindings?
    /// The project the user bound each folder to, in a copy from before connections had bindings of their own.
    var projects: [String: String]

    private enum CodingKeys: String, CodingKey {
        case version, connections, folders, order, projects
        case bindings = "bound_to"
    }

    init(
        version: Int,
        connections: [Connection],
        folders: [ConnectionFolder] = [],
        order: [ConnectionListItem]? = nil,
        bindings: ConnectionBindings? = nil
    ) {
        self.version = version
        self.connections = connections
        self.folders = folders
        self.order = order
        self.bindings = bindings
        projects = [:]
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        let entries = try container.decode([StoredConnection].self, forKey: .connections)
        connections = entries.compactMap(\.connection)
        foreign = entries.compactMap(\.foreign)
        // Folders and order only sort the page: a broken block is dropped rather than stop the connections working.
        folders = (try? container.decodeIfPresent([ConnectionFolder].self, forKey: .folders)) ?? []
        order = try? container.decodeIfPresent([ConnectionListItem].self, forKey: .order)
        // A broken block binds nothing: the user binds again rather than an agent's edit giving access.
        if container.contains(.bindings) {
            bindings = (try? container.decode(ConnectionBindings.self, forKey: .bindings)) ?? ConnectionBindings()
        }
        projects = (try? container.decodeIfPresent([String: String].self, forKey: .projects)) ?? [:]
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(try connections.map { try JSONValue(encoding: $0) } + foreign, forKey: .connections)
        if !folders.isEmpty { try container.encode(folders, forKey: .folders) }
        try container.encodeIfPresent(order, forKey: .order)
        try container.encodeIfPresent(bindings, forKey: .bindings)
    }
}

extension [Connection] {
    fileprivate func named(_ name: String) -> Connection? {
        first { $0.name == name }
    }

    /// Returns the connections with the new names of those `newNames` has, by their old ones.
    fileprivate func renamed(by newNames: [String: String]) -> [Connection] {
        map { connection in
            guard let name = newNames[connection.name] else { return connection }
            var renamed = connection
            renamed.name = name
            return renamed
        }
    }

    /// Replaces the connection of that name in place, or adds it at the end, so the file's order stays.
    fileprivate mutating func put(_ connection: Connection) {
        if let index = firstIndex(where: { $0.name == connection.name }) {
            self[index] = connection
        } else {
            append(connection)
        }
    }
}

/// One entry of a file's `connections`: a connection, or one of a kind this Drakkar does not know, as written.
private enum StoredConnection: Decodable {
    case known(Connection)
    case unknownKind(JSONValue)

    private enum KindKey: String, CodingKey {
        case kind
    }

    var connection: Connection? {
        if case .known(let connection) = self { connection } else { nil }
    }

    var foreign: JSONValue? {
        if case .unknownKind(let entry) = self { entry } else { nil }
    }

    init(from decoder: any Decoder) throws {
        let kind = try? decoder.container(keyedBy: KindKey.self).decodeIfPresent(String.self, forKey: .kind)
        if let kind, !Connection.fileKinds.contains(kind) {
            self = .unknownKind(try JSONValue(from: decoder))
        } else {
            self = .known(try Connection(from: decoder))
        }
    }
}
