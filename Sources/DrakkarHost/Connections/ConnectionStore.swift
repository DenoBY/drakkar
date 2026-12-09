import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// The copy of the Mac's connections a server keeps, and their secrets' values, in a folder of its own: only the
/// user reads it (0700, files 0600), unencrypted, as the server keeps its ssh keys and Claude's sign-in.
///
/// - `connections.json`: the connections by name.
/// - `secrets/<connection>/<NAME>.json`: a secret's value with the stamp its client made of it. Names are checked
///   before they name a file, so none reaches out of the folder.
/// - `sign-ins/`: the server's own sign-ins to MCP servers (``ConnectionSignIns``), which a sync never removes.
///
/// Without a folder it keeps them only while the host runs.
package actor ConnectionStore {
    /// Version of the files' layout; a file from a newer Drakkar is not read nor written over.
    static let currentVersion = 1
    /// The folder of the store in the host's data folder.
    package static let folderName = "connections"

    private let folder: URL?
    private let log: DrakkarLog
    private var connections: [String: SyncedConnection]?
    private var memorySecrets: [SecretKey: SecretFile] = [:]
    /// The server's own sign-ins.
    package nonisolated let signIns: ConnectionSignIns
    /// Tells of each change of the connections or the sign-ins this process makes, which can change a sign-in's state.
    package nonisolated let changes: AsyncStream<Void>
    private let changed: AsyncStream<Void>.Continuation

    /// Creates the store in `folder`; `nil` keeps everything only while the host runs.
    ///
    /// - Parameters:
    ///   - folder: The folder.
    ///   - log: Where a file that does not read or write is told.
    ///   - now: The clock the sign-ins are renewed by.
    package init(folder: URL?, log: DrakkarLog, now: @escaping @Sendable () -> Date = { Date() }) {
        self.folder = folder
        self.log = log
        (changes, changed) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        signIns = ConnectionSignIns(
            folder: folder?.appending(path: ConnectionSignIns.folderName, directoryHint: .isDirectory),
            log: log,
            changed: changed,
            now: now
        )
    }

    /// The connections kept, by name.
    func list() throws(HostError) -> [SyncedConnection] {
        try loaded().values.sorted { $0.name < $1.name }
    }

    /// Keeps `connection` in place of the one of its name.
    func put(_ connection: SyncedConnection) throws(HostError) {
        guard SyncedConnection.isValidName(connection.name) else { throw .refused(.invalidName) }
        var connections = try loaded()
        connections[connection.name] = connection
        try save(connections)
        changed.yield()
    }

    /// Removes connections and their secrets' values, and signs the server out of them, their clients kept
    /// (``ConnectionSignIns/signOutDeleted(_:poster:)``).
    ///
    /// - Parameters:
    ///   - names: The connections.
    ///   - poster: Sends the revocations of the sign-ins.
    /// - Throws: `HostError.internal`.
    func delete(_ names: [String], poster: any SignInPoster) async throws(HostError) {
        var connections = try loaded()
        for name in names {
            connections[name] = nil
            guard SyncedConnection.isValidName(name) else { continue }
            try removeSecrets(of: name)
        }
        try save(connections)
        try await signIns.signOutDeleted(names, poster: poster)
        changed.yield()
    }

    /// The address of the MCP HTTP server of `connection` with its secrets filled in, `nil` when the store keeps no
    /// such connection.
    func serverURL(of connection: String) -> String? {
        guard let kept = try? loaded()[connection], let url = kept.definition["server"]?["url"]?.stringValue else {
            return nil
        }
        var values: [String: String] = [:]
        for name in SecretReference.names(in: url) {
            values[name] = (try? value(of: SecretKey(connection: connection, name: name))) ?? nil
        }
        return SecretReference.substituting(in: url, values: values)
    }

    /// The server's sign-ins, without tokens, each against the address of its connection.
    func signInStates() async -> [ConnectionSignInState] {
        let records = await signIns.records()
        return records.keys.sorted().compactMap { name in
            records[name].map { ConnectionSignInState(connection: name, record: $0, serverURL: serverURL(of: name)) }
        }
    }

    /// The secrets kept, without their values.
    func secrets() throws(HostError) -> [StoredSecret] {
        guard let secretsFolder else {
            return memorySecrets.map { StoredSecret(key: $0.key, stamp: $0.value.stamp) }.sorted { $0.key < $1.key }
        }
        var secrets: [StoredSecret] = []
        for connection in try Self.names(in: secretsFolder) where SyncedConnection.isValidName(connection) {
            let folder = secretsFolder.appending(path: connection, directoryHint: .isDirectory)
            for file in try Self.names(in: folder) where file.hasSuffix(".json") {
                let key = SecretKey(connection: connection, name: String(file.dropLast(".json".count)))
                guard key.isValid, let secret = try read(key) else { continue }
                secrets.append(StoredSecret(key: key, stamp: secret.stamp))
            }
        }
        return secrets.sorted { $0.key < $1.key }
    }

    /// The value of a secret, `nil` when none is kept.
    func value(of key: SecretKey) throws(HostError) -> String? {
        guard key.isValid else { return nil }
        return try read(key)?.value
    }

    /// Keeps a secret's value with its stamp.
    func putSecret(_ key: SecretKey, value: String, stamp: String) throws(HostError) {
        guard key.isValid else { throw .refused(.invalidName) }
        let secret = SecretFile(value: value, stamp: stamp)
        guard let folder, let secretsFolder, let file = file(of: key) else {
            memorySecrets[key] = secret
            return
        }
        guard let data = try? StoredFile.encode(secret) else { throw .internal }
        do throws(StoredFile.Failure) {
            try Self.makePrivateFolders([folder, secretsFolder, file.deletingLastPathComponent()])
            try StoredFile.write(data, to: file)
        } catch {
            log.error("A secret not kept", detail: error.reason)
            throw .internal
        }
    }

    /// Removes secrets' values.
    func deleteSecrets(_ keys: [SecretKey]) throws(HostError) {
        for key in keys where key.isValid {
            guard let file = file(of: key) else {
                memorySecrets[key] = nil
                continue
            }
            do throws(StoredFile.Failure) {
                try StoredFile.remove(file)
            } catch {
                log.error("A secret not removed", detail: error.reason)
                throw .internal
            }
        }
    }

    // MARK: - Files

    private struct ConnectionsFile: Codable {
        var version = ConnectionStore.currentVersion
        var connections: [SyncedConnection]

        init(connections: [SyncedConnection]) {
            self.connections = connections
        }
    }

    /// What a secret's file holds.
    private struct SecretFile: Codable {
        var version = ConnectionStore.currentVersion
        var value: String
        var stamp: String

        init(value: String, stamp: String) {
            self.value = value
            self.stamp = stamp
        }
    }

    private var connectionsFile: URL? {
        folder?.appending(path: "connections.json", directoryHint: .notDirectory)
    }

    private var secretsFolder: URL? {
        folder?.appending(path: "secrets", directoryHint: .isDirectory)
    }

    private func file(of key: SecretKey) -> URL? {
        secretsFolder?.appending(path: key.connection, directoryHint: .isDirectory)
            .appending(path: "\(key.name).json", directoryHint: .notDirectory)
    }

    private func loaded() throws(HostError) -> [String: SyncedConnection] {
        if let connections { return connections }
        var read: [String: SyncedConnection] = [:]
        if let connectionsFile {
            let data: Data?
            do throws(StoredFile.Failure) {
                data = try StoredFile.read(connectionsFile)
            } catch {
                log.error("Connections not read", detail: error.reason)
                throw .internal
            }
            if let data {
                // A file of a newer Drakkar, or one that does not read, is not written over: what it holds is the
                // user's to look at.
                guard let version = StoredFile.version(of: data), version <= Self.currentVersion,
                    let file = try? JSONDecoder().decode(ConnectionsFile.self, from: data)
                else {
                    log.error("Connections not read: the file is of a newer Drakkar or broken")
                    throw .internal
                }
                for connection in file.connections { read[connection.name] = connection }
            }
        }
        connections = read
        return read
    }

    private func save(_ connections: [String: SyncedConnection]) throws(HostError) {
        self.connections = connections
        guard let folder, let connectionsFile else { return }
        let file = ConnectionsFile(connections: connections.values.sorted { $0.name < $1.name })
        guard let data = try? StoredFile.encode(file) else {
            self.connections = nil
            throw .internal
        }
        do throws(StoredFile.Failure) {
            if connections.isEmpty { return try StoredFile.remove(connectionsFile) }
            try Self.makePrivateFolders([folder])
            try StoredFile.write(data, to: connectionsFile)
        } catch {
            // The next read takes what the disk holds.
            self.connections = nil
            log.error("Connections not kept", detail: error.reason)
            throw .internal
        }
    }

    private func read(_ key: SecretKey) throws(HostError) -> SecretFile? {
        guard let file = file(of: key) else { return memorySecrets[key] }
        do throws(StoredFile.Failure) {
            guard let data = try StoredFile.read(file) else { return nil }
            guard let version = StoredFile.version(of: data), version <= Self.currentVersion else { return nil }
            return try? JSONDecoder().decode(SecretFile.self, from: data)
        } catch {
            log.error("A secret not read", detail: error.reason)
            throw .internal
        }
    }

    private func removeSecrets(of connection: String) throws(HostError) {
        guard let secretsFolder else {
            memorySecrets = memorySecrets.filter { $0.key.connection != connection }
            return
        }
        let folder = secretsFolder.appending(path: connection, directoryHint: .isDirectory)
        for file in try Self.names(in: folder) where file.hasSuffix(".json") || file.hasPrefix(".") {
            do throws(StoredFile.Failure) {
                try StoredFile.remove(folder.appending(path: file, directoryHint: .notDirectory))
            } catch {
                log.error("A secret not removed", detail: error.reason)
                throw .internal
            }
        }
        rmdir(folder.path(percentEncoded: false))
    }

    /// The names in a folder; none when there is no folder.
    private static func names(in folder: URL) throws(HostError) -> [String] {
        let path = folder.path(percentEncoded: false)
        if access(path, F_OK) != 0, errno == ENOENT { return [] }
        do {
            return try FileManager.default.contentsOfDirectory(atPath: path)
        } catch {
            throw .internal
        }
    }

    /// Makes the store's folders, outermost first, each 0700 for the user alone; the folder above the store is made
    /// as the host's other data folders are.
    private static func makePrivateFolders(_ folders: [URL]) throws(StoredFile.Failure) {
        if let outer = folders.first?.deletingLastPathComponent() {
            do {
                try FileManager.default.createDirectory(at: outer, withIntermediateDirectories: true)
            } catch {
                throw StoredFile.Failure(reason: FileFailure.text(of: error))
            }
        }
        for folder in folders {
            let path = folder.path(percentEncoded: false)
            guard mkdir(path, 0o700) == 0 || errno == EEXIST else {
                throw StoredFile.Failure(reason: FileFailure.text(errno: errno))
            }
            chmod(path, 0o700)
        }
    }
}
