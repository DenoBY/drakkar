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
/// The daemon and each run's `drakkar-host mcp-run` renew them: every change of a record holds a `flock` on
/// `<connection>.lock` beside it, and a renewal writes only over the record it read, so a sign-in, Sign out or
/// rename meanwhile wins. Without a folder it keeps them only while the host runs.
package actor ConnectionSignIns {
    /// The folder of the sign-ins in the store's folder.
    package static let folderName = "sign-ins"
    /// How long a change waits for a record's lock before it goes on without it: longer than a renewal may take.
    static let lockWait = Duration.seconds(30)
    /// How long the server's answer to a renewal or a revocation may take.
    package static let requestLimit = Duration.seconds(20)
    private static let lockPoll = Duration.milliseconds(20)

    /// The folder, `nil` for one kept only in memory.
    package let folder: URL?
    private let log: DrakkarLog
    private let now: @Sendable () -> Date
    private let changed: AsyncStream<Void>.Continuation?
    private var memory: [String: MCPSignIn] = [:]
    /// The records this process holds the lock of.
    private var held: Set<String> = []

    /// Creates the sign-ins.
    ///
    /// - Parameters:
    ///   - folder: Their folder; `nil` keeps them only while the host runs.
    ///   - log: Where a file that does not read or write is told.
    ///   - changed: Told of each change this process makes.
    ///   - now: The clock renewals go by.
    package init(
        folder: URL?,
        log: DrakkarLog,
        changed: AsyncStream<Void>.Continuation? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.folder = folder
        self.log = log
        self.changed = changed
        self.now = now
    }

    /// The sign-ins kept, by connection.
    package func records() -> [String: MCPSignIn] {
        guard let folder else { return memory }
        var records: [String: MCPSignIn] = [:]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        for file in names where file.hasSuffix(".json") && !file.hasPrefix(".") {
            let name = String(file.dropLast(".json".count))
            guard SyncedConnection.isValidName(name), let record = record(of: name) else { continue }
            records[name] = record
        }
        return records
    }

    /// The sign-in to `connection`, `nil` when none is kept or its file does not read.
    package func record(of connection: String) -> MCPSignIn? {
        guard SyncedConnection.isValidName(connection) else { return nil }
        guard let file = file(of: connection) else { return memory[connection] }
        guard case .record(let record) = read(file) else { return nil }
        return record
    }

    /// Keeps `record` as the sign-in to `connection`, in place of the one kept.
    ///
    /// - Throws: `HostError.refused(.invalidName)`, `.internal`.
    package func put(_ record: MCPSignIn, of connection: String) async throws(HostError) {
        guard SyncedConnection.isValidName(connection) else { throw .refused(.invalidName) }
        let hold = await lock([connection])
        defer { release(hold) }
        try write(record, of: connection)
    }

    /// Signs out of the deleted `connections` as Sign out does, their clients kept.
    ///
    /// Each client stays for a connection that comes back under its name. The tokens go at once; their revocations
    /// follow in the background, so the deletion, which a sync waits for, does not wait on the servers.
    ///
    /// - Parameters:
    ///   - connections: The connections.
    ///   - poster: Sends the revocations.
    /// - Throws: `HostError.internal`.
    package func signOutDeleted(_ connections: [String], poster: any SignInPoster) async throws(HostError) {
        var revocations: [(connection: String, request: MCPOAuthRequest)] = []
        var failure: HostError?
        for connection in connections where SyncedConnection.isValidName(connection) {
            let hold = await lock([connection])
            defer { release(hold) }
            guard let record = record(of: connection), record != record.signedOut() else { continue }
            let revocation = try? record.revocationRequest()
            do throws(HostError) {
                try write(record.signedOut(), of: connection)
            } catch {
                failure = error
                continue
            }
            if let revocation { revocations.append((connection, revocation)) }
        }
        if !revocations.isEmpty {
            Task { [log] in
                for revocation in revocations {
                    await Self.revoke(revocation.request, of: revocation.connection, poster: poster, log: log)
                }
            }
        }
        if let failure { throw failure }
    }

    /// Moves the sign-in to `from` to `to`, in place of one kept there; nothing to move is no failure.
    ///
    /// - Throws: `HostError.refused(.invalidName)`, `.internal`.
    package func rename(from: String, to: String) async throws(HostError) {
        guard SyncedConnection.isValidName(from), SyncedConnection.isValidName(to) else { throw .refused(.invalidName) }
        guard from != to else { return }
        let hold = await lock([from, to])
        defer { release(hold) }
        guard let record = record(of: from) else { return }
        try write(record, of: to)
        try write(nil, of: from)
    }

    /// Signs out of `connection`: revokes the sign-in at its server, which may fail without stopping it, and keeps
    /// the record without tokens, so the next sign-in reuses its client.
    ///
    /// - Parameters:
    ///   - connection: The connection.
    ///   - poster: Sends the revocation.
    /// - Throws: `HostError.refused(.invalidName)`, `.internal`.
    package func signOut(of connection: String, poster: any SignInPoster) async throws(HostError) {
        guard SyncedConnection.isValidName(connection) else { throw .refused(.invalidName) }
        let hold = await lock([connection])
        defer { release(hold) }
        guard let record = record(of: connection) else { return }
        if let revocation = try? record.revocationRequest() {
            await Self.revoke(revocation, of: connection, poster: poster, log: log)
        }
        try write(record.signedOut(), of: connection)
    }

    private static func revoke(
        _ revocation: MCPOAuthRequest,
        of connection: String,
        poster: any SignInPoster,
        log: DrakkarLog
    ) async {
        if let answer = await poster.post(revocation), !(200...299).contains(answer.status) {
            log.notice("A sign-in was not revoked", detail: "\(connection): HTTP \(answer.status)")
        }
    }

    /// The `Authorization` value of a request to the MCP server of `connection`, renewed first when it is due or the
    /// server just refused it; `nil` when the host is not signed in to the server at `serverURL`.
    ///
    /// A renewal the server refuses for good leaves the record expired; one that does not reach it leaves the record
    /// as it is.
    ///
    /// - Parameters:
    ///   - connection: The connection.
    ///   - serverURL: The address of its server now: a sign-in to another resource is none.
    ///   - rejected: The value the server just answered 401 to, `nil` for none.
    ///   - poster: Sends the renewal.
    /// - Returns: The value.
    package func authorization(
        of connection: String,
        serverURL: String,
        rejected: String? = nil,
        poster: any SignInPoster
    ) async -> String? {
        guard let first = signedIn(connection, serverURL) else { return nil }
        guard isDue(first, rejected: rejected) else { return first.authorization }
        let hold = await lock([connection])
        defer { release(hold) }
        guard let read = signedIn(connection, serverURL) else { return nil }
        guard isDue(read, rejected: rejected) else { return read.authorization }
        let request: MCPOAuthRequest?
        do throws(MCPOAuthError) {
            request = try read.refreshRequest()
        } catch {
            log.error("A sign-in can't be renewed", error: error, context: connection)
            return rejected == nil ? read.authorization : nil
        }
        guard let request else {
            if rejected != nil { writeRenewal(read.expiring(), readAs: read, of: connection) }
            return rejected == nil ? read.authorization : nil
        }
        guard let answer = await poster.post(request) else { return rejected == nil ? read.authorization : nil }
        do throws(MCPOAuthError) {
            let tokens = try MCPOAuthTokenAnswer.parse(status: answer.status, body: answer.body)
            let renewed = read.refreshed(with: tokens, at: now())
            return writeRenewal(renewed, readAs: read, of: connection) ? renewed.authorization : nil
        } catch {
            log.notice("A sign-in was not renewed", detail: "\(connection): \(error)")
            if let after = read.afterFailedRefresh(error) {
                writeRenewal(after, readAs: read, of: connection)
                return nil
            }
            return rejected == nil ? read.authorization : nil
        }
    }

    private func signedIn(_ connection: String, _ serverURL: String) -> MCPSignIn? {
        guard let record = record(of: connection), case .signedIn = record.status(serverURL: serverURL) else {
            return nil
        }
        return record
    }

    private func isDue(_ record: MCPSignIn, rejected: String?) -> Bool {
        rejected.map { record.authorization == $0 } ?? record.needsRefresh(at: now())
    }

    /// Writes a renewal's record, unless the record changed since it was read.
    @discardableResult
    private func writeRenewal(_ record: MCPSignIn, readAs read: MCPSignIn, of connection: String) -> Bool {
        guard MCPSignIn.mayReplace(self.record(of: connection), readAs: read) else { return false }
        do throws(HostError) {
            try write(record, of: connection)
            return true
        } catch {
            return false
        }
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
    private static func makePrivateFolder(_ folder: URL) throws(StoredFile.Failure) {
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

    // MARK: - Locks

    /// The locks a change holds: of the records in this process, of their files in every process.
    private struct Hold {
        var names: [String] = []
        var descriptors: [Int32] = []
    }

    /// Takes the locks of `connections` without blocking a thread, in one order so two changes do not wait on each
    /// other; one not taken within ``lockWait`` is gone on without, as a holder that long is not one of Drakkar's.
    private func lock(_ connections: [String]) async -> Hold {
        var hold = Hold()
        let deadline = ContinuousClock.now + Self.lockWait
        for connection in Set(connections).sorted() {
            while held.contains(connection), ContinuousClock.now < deadline, !Task.isCancelled {
                try? await Task.sleep(for: Self.lockPoll)
            }
            guard !held.contains(connection) else { continue }
            held.insert(connection)
            hold.names.append(connection)
            if let descriptor = await fileLock(of: connection, until: deadline) {
                hold.descriptors.append(descriptor)
            }
        }
        return hold
    }

    private func fileLock(of connection: String, until deadline: ContinuousClock.Instant) async -> Int32? {
        guard let folder else { return nil }
        try? Self.makePrivateFolder(folder)
        let path = folder.appending(path: "\(connection).lock", directoryHint: .notDirectory).path(
            percentEncoded: false
        )
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return nil }
        while true {
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return descriptor }
            guard ContinuousClock.now < deadline, !Task.isCancelled else { break }
            try? await Task.sleep(for: Self.lockPoll)
        }
        close(descriptor)
        return nil
    }

    private func release(_ hold: Hold) {
        for descriptor in hold.descriptors {
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }
        held.subtract(hold.names)
    }
}

/// Sends a sign-in's requests to its authorization server: renewals and revocations.
package protocol SignInPoster: Sendable {
    /// Sends `request`.
    ///
    /// - Returns: The answer's status and body; `nil` when the server was not reached.
    func post(_ request: MCPOAuthRequest) async -> (status: Int, body: Data)?
}

/// Sends a sign-in's requests through `curl`, the body through stdin: it holds a refresh token.
struct CurlSignInPoster: SignInPoster {
    /// The most bytes an answer may bring.
    private static let answerLimit = 1024 * 1024

    let processes: any ProcessRunner
    /// Where a request's file is written.
    let folder: URL
    var timeout: Duration = ConnectionSignIns.requestLimit

    func post(_ request: MCPOAuthRequest) async -> (status: Int, body: Data)? {
        let answer: HostCurl.Answer
        do throws(HostCurl.Failure) {
            let post = HostCurl.Post(
                url: request.url.absoluteString,
                headers: request.headers,
                body: request.body,
                failsWithBody: false,
                answerLimit: Self.answerLimit,
                timeout: timeout
            )
            answer = try await HostCurl.post(post, folder: folder, processes: processes)
        } catch {
            return nil
        }
        guard answer.result.succeeded, let status = answer.status else { return nil }
        return (status, answer.body)
    }
}
