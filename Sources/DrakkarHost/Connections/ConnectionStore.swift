import DrakkarLocalFiles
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
/// - `sign-ins/`: the server's own sign-ins to MCP servers (``SignInFiles``), which a sync never removes.
///
/// Without a folder it keeps them only while the host runs.
package actor ConnectionStore {
    /// The folder of the store in the host's data folder.
    package static let folderName = "connections"

    private let folder: URL?
    nonisolated let log: DrakkarLog
    nonisolated let now: @Sendable () -> Date
    nonisolated let proxy: ConnectionProxySource
    private var connections: [String: SyncedConnection]?
    private var memorySecrets: [SecretKey: SecretFile] = [:]
    /// The server's own sign-ins.
    package nonisolated let signIns: SignInFiles
    nonisolated let signInLocks: SignInLocks
    /// Tells of each change of the connections or the sign-ins this process makes, which can change a sign-in's state.
    package nonisolated let changes: AsyncStream<Void>
    private let changed: AsyncStream<Void>.Continuation

    /// Creates the store in `folder`; `nil` keeps everything only while the host runs.
    ///
    /// - Parameters:
    ///   - folder: The folder.
    ///   - log: Where a file that does not read or write is told.
    ///   - signInLockWaitLimit: How long a sign-in's lock is waited for.
    ///   - now: The clock the sign-ins are renewed by.
    ///   - proxy: The proxy of the server's agents.
    package init(
        folder: URL?,
        log: DrakkarLog,
        signInLockWaitLimit: Duration = SignInLocks.waitLimit,
        now: @escaping @Sendable () -> Date = { Date() },
        proxy: @escaping ConnectionProxySource = { nil }
    ) {
        self.folder = folder
        self.proxy = proxy
        self.log = log
        (changes, changed) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        self.now = now
        let signInFolder = folder?.appending(path: SignInFiles.folderName, directoryHint: .isDirectory)
        signIns = SignInFiles(folder: signInFolder, log: log, changed: changed)
        signInLocks = SignInLocks(
            folder: signInFolder,
            makeFolder: { try? SignInFiles.makePrivateFolder($0) },
            waitLimit: signInLockWaitLimit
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

    /// Removes connections and their secrets' values; their sign-ins are the caller's to end
    /// (``MachineSignIns/signOutDeleted(_:revoking:)``).
    ///
    /// - Throws: `HostError.internal`.
    func delete(_ names: [String]) throws(HostError) {
        var connections = try loaded()
        for name in names {
            connections[name] = nil
            guard SyncedConnection.isValidName(name) else { continue }
            try removeSecrets(of: name)
        }
        try save(connections)
        changed.yield()
    }

    /// The address of the MCP HTTP server of `connection` with its secrets filled in, `nil` when the store keeps no
    /// such connection.
    func serverURL(of connection: String) -> String? {
        guard let kept = try? loaded()[connection], case .mcpHTTP(let server)? = try? Connection(synced: kept).kind
        else { return nil }
        let url = server.url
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
            for file in try Self.names(in: folder) where file.hasSuffix(".json") && !file.hasPrefix(".") {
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
        do {
            _ = try file.contentToChange()
            try Self.makePrivateFolders([folder, secretsFolder, file.url.deletingLastPathComponent()])
            try file.write(secret)
        } catch {
            log.error("A secret not kept", detail: ErrorText.of(error))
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
            do throws(VersionedFileError) {
                try file.remove()
            } catch {
                log.error("A secret not removed", error: error)
                throw .internal
            }
        }
    }

    // MARK: - Files

    struct ConnectionsFile: Codable, Sendable {
        var connections: [SyncedConnection]

        init(connections: [SyncedConnection]) {
            self.connections = connections
        }
    }

    /// What a secret's file holds.
    struct SecretFile: Codable, Sendable {
        var value: String
        var stamp: String

        init(value: String, stamp: String) {
            self.value = value
            self.stamp = stamp
        }
    }

    var connectionsFile: VersionedFile<ConnectionsFile>? {
        folder.map {
            Self.file(
                at: $0.appending(path: "connections.json", directoryHint: .notDirectory),
                versions: ConnectionsVersions.self
            )
        }
    }

    private var secretsFolder: URL? {
        folder?.appending(path: "secrets", directoryHint: .isDirectory)
    }

    /// A secret's file; what is kept beside it is hidden from ``secrets()`` and removed with the connection's.
    func file(of key: SecretKey) -> VersionedFile<SecretFile>? {
        secretsFolder.map {
            Self.file(
                at: $0.appending(path: key.connection, directoryHint: .isDirectory)
                    .appending(path: "\(key.name).json", directoryHint: .notDirectory),
                versions: SecretVersions.self,
                inElementFolder: true
            )
        }
    }

    private static func file<Content, Versions: DataFileVersions>(
        at url: URL,
        versions: Versions.Type,
        inElementFolder: Bool = false
    ) -> VersionedFile<Content> {
        VersionedFile(url: url, versions: versions, mode: 0o600, inElementFolder: inElementFolder)
    }

    private enum ConnectionsVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.cache

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    private enum SecretVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.cache

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    private func loaded() throws(HostError) -> [String: SyncedConnection] {
        if let connections { return connections }
        var read: [String: SyncedConnection] = [:]
        if let connectionsFile {
            switch connectionsFile.read() {
            case .missing:
                break
            case .content(let file, _):
                for connection in file.connections { read[connection.name] = connection }
            case .unreadable(let reason):
                log.error("Connections not read", detail: reason)
                throw .internal
            case .broken:
                // The Mac syncs the connections again; a file set aside is the user's to look at.
                guard connectionsFile.setAside() != nil else {
                    log.error("Connections not read: the file is broken and could not be set aside")
                    throw .internal
                }
                log.notice("Broken connections were set aside")
            case .newer(let version), .older(let version):
                log.error("Connections not read: the file is of another Drakkar", detail: "version \(version)")
                throw .internal
            }
        }
        connections = read
        return read
    }

    private func save(_ connections: [String: SyncedConnection]) throws(HostError) {
        self.connections = connections
        guard let folder, let connectionsFile else { return }
        let file = ConnectionsFile(connections: connections.values.sorted { $0.name < $1.name })
        do {
            if connections.isEmpty { return try connectionsFile.remove() }
            try Self.makePrivateFolders([folder])
            try connectionsFile.write(file)
        } catch {
            // The next read takes what the disk holds.
            self.connections = nil
            log.error("Connections not kept", detail: ErrorText.of(error))
            throw .internal
        }
    }

    private func read(_ key: SecretKey) throws(HostError) -> SecretFile? {
        guard let file = file(of: key) else { return memorySecrets[key] }
        switch file.read() {
        case .content(let secret, _):
            return secret
        case .unreadable(let reason):
            log.error("A secret not read", detail: reason)
            throw .internal
        case .missing, .newer, .older, .broken:
            return nil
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
                log.error("A secret not removed", error: error)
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
                throw StoredFile.Failure(reason: ErrorText.of(error))
            }
        }
        for folder in folders {
            let path = folder.path(percentEncoded: false)
            guard mkdir(path, 0o700) == 0 || errno == EEXIST else {
                throw StoredFile.Failure(reason: ErrorText.of(errno: errno))
            }
            chmod(path, 0o700)
        }
    }
}
