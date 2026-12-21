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

/// A server's own sign-ins to the MCP servers of its connections, which it renews itself: `<connection>.json`, 0600,
/// in a folder of the store of connections apart from the secrets the Mac syncs, so a sync never removes one.
///
/// The daemon and each run's `drakkar-host mcp-run` change them by the rules of ``MachineSignIns``, under the locks
/// kept beside them. Without a folder it keeps them only while the host runs.
package actor SignInFiles: SignInMovingStore {
    package typealias Failure = HostError

    /// The folder of the sign-ins in the store's folder.
    package static let folderName = "sign-ins"
    package static var lockNotHad: HostError { .internal }

    /// The folder, `nil` for one kept only in memory.
    package let folder: URL?
    private let log: DrakkarLog
    private let changed: AsyncStream<Void>.Continuation?
    private var memory: [String: MCPSignIn] = [:]

    /// Creates the sign-ins.
    ///
    /// - Parameters:
    ///   - folder: Their folder; `nil` keeps them only while the host runs.
    ///   - log: Where a file that does not read or write is told.
    ///   - changed: Told of each change this process makes.
    package init(folder: URL?, log: DrakkarLog, changed: AsyncStream<Void>.Continuation? = nil) {
        self.folder = folder
        self.log = log
        self.changed = changed
    }

    /// The sign-ins kept, by connection.
    package func records() -> [String: MCPSignIn] {
        guard let folder else { return memory }
        var records: [String: MCPSignIn] = [:]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        for file in names where file.hasSuffix(".json") && !file.hasPrefix(".") {
            let name = String(file.dropLast(".json".count))
            guard SyncedConnection.isValidName(name), let record = signIn(of: name) else { continue }
            records[name] = record
        }
        return records
    }

    /// The sign-in to `connection`, `nil` when none is kept or its file does not read.
    package func signIn(of connection: String) -> MCPSignIn? {
        guard SyncedConnection.isValidName(connection) else { return nil }
        guard let file = file(of: connection) else { return memory[connection] }
        guard case .record(let record) = read(file) else { return nil }
        return record
    }

    /// - Throws: `HostError.refused(.invalidName)`, `.internal`.
    package func setSignIn(_ record: MCPSignIn, of connection: String) throws(HostError) {
        guard SyncedConnection.isValidName(connection) else { throw .refused(.invalidName) }
        try write(record, of: connection)
    }

    /// - Throws: `HostError.refused(.invalidName)`, `.internal`.
    package func moveSignIn(from: String, to: String) throws(HostError) {
        guard SyncedConnection.isValidName(from), SyncedConnection.isValidName(to) else { throw .refused(.invalidName) }
        guard let record = signIn(of: from) else { return }
        try write(record, of: to)
        try write(nil, of: from)
    }

    // MARK: - Files

    struct SignInFile: Codable, Sendable {
        var signIn: MCPSignIn

        init(signIn: MCPSignIn) {
            self.signIn = signIn
        }
    }

    private enum Read {
        case none
        case record(MCPSignIn)
        /// A file of a newer Drakkar, or one that does not read.
        case unreadable
    }

    /// The record of `connection`.
    ///
    /// What is kept beside it is hidden from ``records()``: a connection's name may hold a dot, so `api.v1.json` is
    /// the connection `api.v1`, not a copy of `api`'s.
    func file(of connection: String) -> VersionedFile<SignInFile>? {
        folder.map {
            VersionedFile(
                url: $0.appending(path: "\(connection).json", directoryHint: .notDirectory),
                versions: Versions.self,
                mode: 0o600,
                inElementFolder: true
            )
        }
    }

    private enum Versions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    /// Reads a record, leaving an older one for a change, under the record's lock, to set aside.
    private func read(_ file: VersionedFile<SignInFile>) -> Read {
        switch file.readLeavingOlder() {
        case .missing:
            return .none
        case .content(let stored, _):
            return .record(stored.signIn)
        case .unreadable(let reason):
            log.error("A sign-in not read", detail: reason)
            return .unreadable
        case .newer, .older, .broken:
            return .unreadable
        }
    }

    /// Writes the record of `connection`, or removes it for `nil`; a broken file is set aside first, and one of a
    /// newer or older Drakkar, or one that does not read, is left as it is.
    private func write(_ record: MCPSignIn?, of connection: String) throws(HostError) {
        guard let folder, let file = file(of: connection) else {
            memory[connection] = record
            changed?.yield()
            return
        }
        do {
            _ = try file.contentToChange()
            if let record {
                try Self.makePrivateFolder(folder)
                try file.write(SignInFile(signIn: record))
            } else {
                try file.remove()
            }
        } catch {
            log.error("A sign-in not kept", detail: ErrorText.of(error))
            throw .internal
        }
        changed?.yield()
    }

    /// Makes the folder 0700 for the user alone, and the store's folder above it as the store makes it.
    static func makePrivateFolder(_ folder: URL) throws(StoredFile.Failure) {
        let store = folder.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: store.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        for level in [store, folder] {
            guard mkdir(level.path(percentEncoded: false), 0o700) == 0 || errno == EEXIST else {
                throw StoredFile.Failure(reason: ErrorText.of(errno: errno))
            }
        }
        chmod(folder.path(percentEncoded: false), 0o700)
    }
}
