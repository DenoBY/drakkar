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
        let folders: [ConnectionFolder]
        switch readLive() {
        case .success(let connections):
            current = connections
            problem = nil
            folders = liveFolders()
        case .failure(let error):
            current = allowed
            problem = error
            folders = []
        }
        let names = Set(current.map(\.name)).union(allowed.map(\.name)).sorted()
        return ConnectionsSnapshot(
            entries: names.map { name in
                ConnectionEntry(name: name, current: current.named(name), allowed: allowed.named(name))
            },
            fileProblem: problem,
            fileChanged: fileChanged(),
            folders: folders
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
        live.removeAll { $0.name == name }
        allowed.removeAll { $0.name == name }
        let folders = liveFolders().map { folder in
            ConnectionFolder(name: folder.name, connections: folder.connections.filter { $0 != name })
        }
        try write(live, to: liveFile, folders: folders)
        try write(allowed, to: allowedFile)
    }

    /// Puts back a deleted connection as it stood: what was allowed runs again, what waited for Allow goes on waiting.
    ///
    /// - Parameters:
    ///   - entry: The connection as it was before ``remove(_:)``.
    ///   - folder: The folder it was in, which takes it back while it is still there.
    /// - Throws: `ConnectionsConfigError`; a name taken in the meantime changes nothing.
    package func restore(_ entry: ConnectionEntry, into folder: String? = nil) throws(ConnectionsConfigError) {
        var allowed = try allowedForWriting()
        var live = try liveReplacingBroken(with: allowed)
        guard live.named(entry.name) == nil, allowed.named(entry.name) == nil else { throw .nameTaken(entry.name) }
        if let current = entry.current { live.put(current) }
        if let version = entry.allowed { allowed.put(version) }
        var folders = liveFolders()
        folders.file(entry.name, in: folder)
        try write(live, to: liveFile, folders: folders)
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
        live = live.map { $0.name == name ? Connection(name: newName, kind: $0.kind) : $0 }
        allowed = allowed.map { $0.name == name ? Connection(name: newName, kind: $0.kind) : $0 }
        let folders = liveFolders().map { folder in
            ConnectionFolder(name: folder.name, connections: folder.connections.map { $0 == name ? newName : $0 })
        }
        try write(live, to: liveFile, folders: folders)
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

    // MARK: - Folders

    /// Adds an empty folder, or one that takes a connection out of where it was.
    ///
    /// - Parameters:
    ///   - name: The folder's name, which no other folder has in any case.
    ///   - connection: A connection that moves into it.
    /// - Throws: `ConnectionsConfigError`; an unreadable file is left for the user to fix.
    package func addFolder(_ name: String, moving connection: String? = nil) throws(ConnectionsConfigError) {
        let live = try readableLive()
        var folders = liveFolders()
        guard let name = ConnectionFolder.cleanName(name) else { throw .invalidFolderName }
        guard !ConnectionFolder.isTaken(name, in: folders) else { throw .folderTaken(name) }
        if let connection { try checkFiled(connection, live: live) }
        folders.append(ConnectionFolder(name: name))
        if let connection { folders.file(connection, in: name) }
        try write(live, to: liveFile, folders: folders)
    }

    /// Renames a folder, keeping what it holds.
    ///
    /// - Parameters:
    ///   - name: The current name.
    ///   - newName: The new name, which no other folder has in any case.
    /// - Throws: `ConnectionsConfigError`.
    package func renameFolder(_ name: String, to newName: String) throws(ConnectionsConfigError) {
        let live = try readableLive()
        var folders = liveFolders()
        guard let index = folders.firstIndex(where: { $0.name == name }) else { throw .noSuchFolder(name) }
        guard let newName = ConnectionFolder.cleanName(newName) else { throw .invalidFolderName }
        guard !ConnectionFolder.isTaken(newName, in: folders, renaming: name) else { throw .folderTaken(newName) }
        folders[index].name = newName
        try write(live, to: liveFile, folders: folders)
    }

    /// Removes a folder; what it held stays, outside folders.
    ///
    /// - Parameter name: The folder.
    /// - Throws: `ConnectionsConfigError`.
    package func removeFolder(_ name: String) throws(ConnectionsConfigError) {
        let live = try readableLive()
        var folders = liveFolders()
        guard folders.contains(where: { $0.name == name }) else { throw .noSuchFolder(name) }
        folders.removeAll { $0.name == name }
        try write(live, to: liveFile, folders: folders)
    }

    /// Files a connection in a folder, or takes it out of folders with `nil`.
    ///
    /// - Parameters:
    ///   - connection: The connection, from either file.
    ///   - folder: The folder, `nil` for none.
    /// - Throws: `ConnectionsConfigError`.
    package func file(_ connection: String, in folder: String?) throws(ConnectionsConfigError) {
        let live = try readableLive()
        var folders = liveFolders()
        try checkFiled(connection, live: live)
        if let folder, !folders.contains(where: { $0.name == folder }) { throw .noSuchFolder(folder) }
        folders.file(connection, in: folder)
        try write(live, to: liveFile, folders: folders)
    }

    /// Fails unless the page shows `connection`: either file may hold it, as when an edit took it out of one.
    private func checkFiled(_ connection: String, live: [Connection]) throws(ConnectionsConfigError) {
        guard live.named(connection) != nil || readableAllowed().named(connection) != nil else {
            throw .noSuchConnection(connection)
        }
    }

    /// The folders of `connections.json`; none while it can't be read, as they only sort what it holds.
    private func liveFolders() -> [ConnectionFolder] {
        guard let data = try? JSONFile.read(liveFile),
            let stored = try? JSONDecoder().decode(StoredConnections.self, from: data)
        else { return [] }
        return ConnectionFolder.normalized(stored.folders)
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

    /// Writes a file; `connections.json` keeps its folders unless `folders` gives new ones, the copy has none.
    private func write(
        _ connections: [Connection],
        to file: URL,
        folders: [ConnectionFolder]? = nil
    ) throws(ConnectionsConfigError) {
        // Folders only sort the page, so a change to a connection, an agent's too, leaves them as they were.
        let kept = file == liveFile ? folders ?? liveFolders() : []
        do throws(PersistenceError) {
            let stored = StoredConnections(version: Self.formatVersion, connections: connections, folders: kept)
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

/// Both files' format; only `connections.json` has `folders`, and only when there is one.
private struct StoredConnections: Codable {
    var version: Int
    var connections: [Connection]
    var folders: [ConnectionFolder]

    private enum CodingKeys: String, CodingKey {
        case version, connections, folders
    }

    init(version: Int, connections: [Connection], folders: [ConnectionFolder] = []) {
        self.version = version
        self.connections = connections
        self.folders = folders
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        connections = try container.decode([Connection].self, forKey: .connections)
        // Folders only sort the page: a broken block is dropped rather than stop the connections from working.
        folders = (try? container.decodeIfPresent([ConnectionFolder].self, forKey: .folders)) ?? []
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(connections, forKey: .connections)
        if !folders.isEmpty { try container.encode(folders, forKey: .folders) }
    }
}

extension [ConnectionFolder] {
    /// Takes `connection` out of every folder and puts it at the end of `folder`, if there is one of that name.
    fileprivate mutating func file(_ connection: String, in folder: String?) {
        for index in indices {
            self[index].connections.removeAll { $0 == connection }
            if self[index].name == folder { self[index].connections.append(connection) }
        }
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
