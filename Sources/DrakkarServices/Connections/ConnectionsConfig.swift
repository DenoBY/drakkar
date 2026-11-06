import DrakkarCore
import Foundation
import os

/// Why a change to the config was not made.
package enum ConnectionsConfigError: Error, Sendable, Hashable, CustomStringConvertible {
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
            "Couldn't save: \(error)"
        case .secrets(let error):
            error.description
        case .invalidFolderName:
            "A folder needs a name."
        case .folderTaken(let name):
            "There is already a folder \(name). Choose another name."
        case .noSuchFolder(let name):
            "There is no folder \(name) any more."
        }
    }
}

/// The connections of this Mac: `connections.json` and the copy of what the user allowed.
///
/// Agents and editors change `connections.json`; what runs is only ever read from `connections-allowed.json`, which
/// nothing but this type writes, and which no agent tool reaches. So a changed command gets no secret until the
/// user has seen it: a change waits, and the old config works meanwhile. Files hold `${NAME}`, values stay in Keychain.
package actor ConnectionsConfig {
    private static let log = Logger(subsystem: "dev.drakkar", category: "connections")
    private static let formatVersion = 1

    /// The file agents and editors change.
    package static let fileName = "connections.json"
    /// The copy of what the user allowed.
    package static let allowedFileName = "connections-allowed.json"

    /// The values in Keychain.
    package nonisolated let secrets: ConnectionSecrets

    private let liveFile: URL
    private let allowedFile: URL

    /// Takes the files in `folder`.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's Application Support folder.
    ///   - keychain: Where values are, refusing dialogs in anything that can run in the background.
    package init(folder: AppSupportFolder, keychain: any KeychainStore) {
        liveFile = folder.file(Self.fileName)
        allowedFile = folder.file(Self.allowedFileName)
        secrets = ConnectionSecrets(keychain: keychain)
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
            layout = ConnectionLayout.resolved(order: nil, folders: [], connections: allowed)
        }
        let names = Set(current.map(\.name)).union(allowed.map(\.name)).sorted()
        return ConnectionsSnapshot(
            entries: names.map { name in
                ConnectionEntry(name: name, current: current.named(name), allowed: allowed.named(name))
            },
            fileProblem: problem,
            fileChanged: fileChanged(),
            folders: layout.folders,
            order: layout.order
        )
    }

    private func fileChanged() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: liveFile.path(percentEncoded: false)))?[.modificationDate]
            as? Date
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
        if shown == nil, live.named(connection.name) != nil { throw .nameTaken(connection.name) }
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
    /// - Parameter connection: The settings, with `${NAME}` for secrets.
    /// - Throws: `ConnectionsConfigError`; an unreadable file is left for the user to fix.
    package func propose(_ connection: Connection) throws(ConnectionsConfigError) {
        try checkName(of: connection)
        var live = try readableLive()
        live.put(connection)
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
        try write(allowed, to: allowedFile)
    }

    /// Puts back a deleted connection as it stood: what was allowed runs again, what waited for Allow goes on waiting.
    ///
    /// - Parameters:
    ///   - entry: The connection as it was before ``remove(_:)``.
    ///   - place: Where it stood in the list, which takes it back as far as that place is still there; `nil` for
    ///     the end of the list.
    /// - Throws: `ConnectionsConfigError`; a name taken in the meantime changes nothing.
    package func restore(_ entry: ConnectionEntry, at place: ConnectionListPlace? = nil) throws(ConnectionsConfigError) {
        var allowed = try allowedForWriting()
        var live = try liveReplacingBroken(with: allowed)
        guard live.named(entry.name) == nil, allowed.named(entry.name) == nil else { throw .nameTaken(entry.name) }
        var layout = currentLayout()
        if let current = entry.current { live.put(current) }
        if let version = entry.allowed { allowed.put(version) }
        layout.move(.connection(entry.name), to: place ?? ConnectionListPlace())
        try write(live, to: liveFile, layout: layout)
        try write(allowed, to: allowedFile)
    }

    /// Renames a connection with its values, keeping whether it was allowed.
    ///
    /// - Parameters:
    ///   - name: The current name.
    ///   - newName: The new name.
    /// - Throws: `ConnectionsConfigError`.
    package func rename(_ name: String, to newName: String) async throws(ConnectionsConfigError) {
        var allowed = try allowedForWriting()
        var live = try readableLive()
        let versions = [live.named(name), allowed.named(name)].compactMap { $0 }
        guard !versions.isEmpty else { throw .noSuchConnection(name) }
        guard live.named(newName) == nil, allowed.named(newName) == nil else { throw .nameTaken(newName) }
        // A plain secret's name is its env name, so the same check decides for both versions.
        for connection in versions {
            try checkName(of: Connection(name: newName, kind: connection.kind))
        }
        let isPlainSecret = versions.contains { $0.kind == .secret }
        do throws(ConnectionSecretError) {
            try await secrets.move(from: name, to: newName, isPlainSecret: isPlainSecret)
        } catch {
            throw .secrets(error)
        }
        // Read again: the move let other calls in.
        allowed = try allowedForWriting()
        live = try readableLive()
        var layout = currentLayout()
        layout.rename(.connection(name), to: newName)
        live = live.map { $0.name == name ? Connection(name: newName, kind: $0.kind) : $0 }
        allowed = allowed.map { $0.name == name ? Connection(name: newName, kind: $0.kind) : $0 }
        try write(live, to: liveFile, layout: layout)
        try write(allowed, to: allowedFile)
    }

    /// Adds what the user chose in Import: values go to Keychain first, so the config never names a lost value.
    ///
    /// - Parameter imported: A connection and its values from ``ConnectionImporter``.
    /// - Throws: `ConnectionsConfigError`; a name taken in the meantime changes nothing.
    package func add(_ imported: ImportedConnection) async throws(ConnectionsConfigError) {
        let connection = imported.connection
        try checkName(of: connection)
        guard snapshot().entry(named: connection.name) == nil else { throw .nameTaken(connection.name) }
        do throws(ConnectionSecretError) {
            for (secret, value) in imported.secrets.values {
                try await secrets.set(value, for: secret, in: connection.name)
            }
        } catch {
            throw .secrets(error)
        }
        _ = try saveFromForm(connection, replacing: nil)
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
    ///   - name: The folder's name, which no other folder has in any case.
    ///   - connection: A connection that moves into it.
    /// - Throws: `ConnectionsConfigError`; an unreadable file is left for the user to fix.
    package func addFolder(_ name: String, moving connection: String? = nil) throws(ConnectionsConfigError) {
        let live = try readableLive()
        var layout = currentLayout()
        guard let name = ConnectionFolder.cleanName(name) else { throw .invalidFolderName }
        guard !ConnectionFolder.isTaken(name, in: layout.folders) else { throw .folderTaken(name) }
        if let connection { try checkFiled(connection, live: live) }
        layout.addFolder(name)
        if let connection { layout.move(.connection(connection), to: ConnectionListPlace(folder: name)) }
        try write(live, to: liveFile, layout: layout)
    }

    /// Renames a folder, keeping what it holds and where it stands.
    ///
    /// - Parameters:
    ///   - name: The current name.
    ///   - newName: The new name, which no other folder has in any case.
    /// - Throws: `ConnectionsConfigError`.
    package func renameFolder(_ name: String, to newName: String) throws(ConnectionsConfigError) {
        let live = try readableLive()
        var layout = currentLayout()
        guard layout.folders.contains(where: { $0.name == name }) else { throw .noSuchFolder(name) }
        guard let newName = ConnectionFolder.cleanName(newName) else { throw .invalidFolderName }
        guard !ConnectionFolder.isTaken(newName, in: layout.folders, renaming: name) else {
            throw .folderTaken(newName)
        }
        layout.rename(.folder(name), to: newName)
        try write(live, to: liveFile, layout: layout)
    }

    /// Removes a folder; what it held stays, outside folders, where the folder stood.
    ///
    /// - Parameter name: The folder.
    /// - Throws: `ConnectionsConfigError`.
    package func removeFolder(_ name: String) throws(ConnectionsConfigError) {
        let live = try readableLive()
        var layout = currentLayout()
        guard layout.folders.contains(where: { $0.name == name }) else { throw .noSuchFolder(name) }
        layout.remove(.folder(name))
        try write(live, to: liveFile, layout: layout)
    }

    /// Files a connection at the end of a folder, or with `nil` takes it out to the top level, right under its folder.
    ///
    /// - Parameters:
    ///   - connection: The connection, from either file.
    ///   - folder: The folder, `nil` for none.
    /// - Throws: `ConnectionsConfigError`.
    package func file(_ connection: String, in folder: String?) throws(ConnectionsConfigError) {
        let layout = currentLayout()
        let place =
            folder.map { ConnectionListPlace(folder: $0) } ?? layout.folder(of: connection).map { layout.place(under: $0) }
        guard let place else {
            try checkFiled(connection, live: try readableLive())
            return
        }
        try move(.connection(connection), to: place)
    }

    /// Moves a connection or a folder to another place in the list.
    ///
    /// - Parameters:
    ///   - item: The connection, from either file, or the folder.
    ///   - place: Where it goes; a folder only goes to the top level.
    /// - Throws: `ConnectionsConfigError`.
    package func move(_ item: ConnectionListItem, to place: ConnectionListPlace) throws(ConnectionsConfigError) {
        let live = try readableLive()
        var layout = currentLayout()
        switch item {
        case .connection(let name): try checkFiled(name, live: live)
        case .folder(let name): guard layout.folders.contains(where: { $0.name == name }) else { throw .noSuchFolder(name) }
        }
        if let folder = place.folder, !layout.folders.contains(where: { $0.name == folder }) {
            throw .noSuchFolder(folder)
        }
        guard layout.move(item, to: place) else { return }
        try write(live, to: liveFile, layout: layout)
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
        return ConnectionLayout.resolved(
            order: stored.order,
            folders: stored.folders,
            connections: live + allowed.filter { !names.contains($0.name) }
        )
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

    /// Whether a name can be a tool's prefix, a Keychain account's first part and a subcommand's argument.
    private static func isValidName(_ connection: Connection) -> Bool {
        if case .secret = connection.kind { return SecretReference.isValidName(connection.name) }
        let name = connection.name.unicodeScalars
        guard let first = name.first, first != "-" else { return false }
        return name.allSatisfy { scalar in
            ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
                || scalar == "-" || scalar == "_"
        }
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
            Self.log.error("Unreadable allowed connections, nothing runs: \(ErrorKind.of(error), privacy: .public)")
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
        return stored.connections
    }

    /// Writes a file; `connections.json` keeps the list's order unless `layout` gives a new one, the copy has none.
    private func write(
        _ connections: [Connection],
        to file: URL,
        layout: ConnectionLayout? = nil
    ) throws(ConnectionsConfigError) {
        // The order only sorts the page, so a change to a connection, an agent's too, leaves it as it was. A file
        // from before the order was kept gets the order its list had, so what this change adds comes last.
        let kept = file == liveFile ? layout ?? currentLayout() : nil
        do throws(PersistenceError) {
            let stored = StoredConnections(
                version: Self.formatVersion,
                connections: connections,
                folders: kept?.folders ?? [],
                order: kept?.order
            )
            // Owner only: a value pasted as it is instead of `${NAME}` would otherwise be readable by anyone.
            try JSONFile.write(JSONFile.encode(stored, for: file), to: file, permissions: 0o600)
        } catch {
            throw .notSaved(error)
        }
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

/// Both files' format; only `connections.json` has `order`, and `folders` only when there is one.
private struct StoredConnections: Codable {
    var version: Int
    var connections: [Connection]
    var folders: [ConnectionFolder]
    /// The top level of the list, `nil` in the copy and in a file from before the order was kept.
    var order: [ConnectionListItem]?

    private enum CodingKeys: String, CodingKey {
        case version, connections, folders, order
    }

    init(version: Int, connections: [Connection], folders: [ConnectionFolder] = [], order: [ConnectionListItem]? = nil) {
        self.version = version
        self.connections = connections
        self.folders = folders
        self.order = order
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        connections = try container.decode([Connection].self, forKey: .connections)
        // Folders and order only sort the page: a broken block is dropped rather than stop the connections working.
        folders = (try? container.decodeIfPresent([ConnectionFolder].self, forKey: .folders)) ?? []
        order = try? container.decodeIfPresent([ConnectionListItem].self, forKey: .order)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(connections, forKey: .connections)
        if !folders.isEmpty { try container.encode(folders, forKey: .folders) }
        try container.encodeIfPresent(order, forKey: .order)
    }
}

extension [Connection] {
    fileprivate func named(_ name: String) -> Connection? {
        first { $0.name == name }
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
