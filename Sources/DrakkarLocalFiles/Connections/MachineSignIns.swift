import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package protocol SignInStore: Sendable {
    associatedtype Failure: Error

    static var lockNotHad: Failure { get }

    func signIn(of connection: String) async throws(Failure) -> MCPSignIn?

    func setSignIn(_ record: MCPSignIn, of connection: String) async throws(Failure)
}

/// A store whose records move on their own, not with the rest of a connection's values.
package protocol SignInMovingStore: SignInStore {
    /// Nothing to move is no failure.
    func moveSignIn(from: String, to: String) async throws(Failure)
}

package protocol SignInPoster: Sendable {
    /// - Returns: The answer's status and body; `nil` when the server was not reached.
    func post(_ request: MCPOAuthRequest) async -> (status: Int, body: Data)?
}

package enum SignInLimits {
    package static let revocation = Duration.seconds(10)
}

/// A machine's sign-ins to the MCP HTTP servers of its connections (OAuth 2.1, as MCP's authorization asks), this
/// Mac's and a server's: the token of each call, its renewal, and what Sign out, a rename and a deletion do to a
/// record.
///
/// The machine only keeps the records and sends the requests.
/// A record changes only under its connection's lock, and a renewal writes only over the record it read, so a
/// sign-in, Sign out or rename meanwhile wins.
package struct MachineSignIns<Store: SignInStore>: Sendable {
    package let store: Store
    private let locks: SignInLocks
    private let poster: any SignInPoster
    private let log: DrakkarLog
    private let revocationLimit: Duration
    private let now: @Sendable () -> Date

    package init(
        store: Store,
        locks: SignInLocks,
        poster: any SignInPoster,
        log: DrakkarLog,
        revocationLimit: Duration = SignInLimits.revocation,
        now: @escaping @Sendable () -> Date
    ) {
        self.store = store
        self.locks = locks
        self.poster = poster
        self.log = log
        self.revocationLimit = revocationLimit
        self.now = now
    }

    package func record(of connection: String) async throws(Store.Failure) -> MCPSignIn? {
        try await store.signIn(of: connection)
    }

    // MARK: - Calls

    /// Returns the `Authorization` of a call to the connection's server, renewed first when it is about to expire or
    /// the server just answered 401 to `rejected`.
    ///
    /// A renewal the server refuses for good leaves the record expired; one that does not reach it, or whose lock was
    /// not had, leaves the record as it is.
    ///
    /// - Returns: The value, `nil` when the machine is not signed in to the resource at `serverURL` or has nothing to
    ///   try again with.
    package func authorization(
        for connection: String,
        serverURL: String,
        rejected: String? = nil
    ) async throws(Store.Failure) -> String? {
        guard let first = try await signedIn(connection, serverURL) else { return nil }
        guard isDue(first, rejected: rejected) else { return first.authorization }
        guard let held = await locks.take([connection]) else { return rejected == nil ? first.authorization : nil }
        defer { held.release() }
        guard let read = try await signedIn(connection, serverURL) else { return nil }
        let anotherHolderRenewedIt = !isDue(read, rejected: rejected)
        guard !anotherHolderRenewedIt else { return read.authorization }
        guard let renewed = await renewed(read, of: connection, wasRejected: rejected != nil) else {
            return rejected == nil ? read.authorization : nil
        }
        return try await write(renewed, over: read, of: connection, serverURL: serverURL)
    }

    private func signedIn(_ connection: String, _ serverURL: String) async throws(Store.Failure) -> MCPSignIn? {
        guard let record = try await store.signIn(of: connection), case .signedIn = record.status(serverURL: serverURL)
        else { return nil }
        return record
    }

    private func isDue(_ record: MCPSignIn, rejected: String?) -> Bool {
        rejected.map { record.authorization == $0 } ?? record.needsRefresh(at: now())
    }

    /// - Returns: The record to keep in place of `read`, `nil` to leave it as it is.
    private func renewed(_ read: MCPSignIn, of connection: String, wasRejected: Bool) async -> MCPSignIn? {
        var request: MCPOAuthRequest?
        do throws(MCPOAuthError) {
            request = try read.refreshRequest()
        } catch {
            let isToldOnce = wasRejected
            if isToldOnce { log.error("A sign-in can't be renewed", error: error, context: connection) }
        }
        // Without a renewal only a new sign-in helps, once the server refuses the access token.
        guard let request else { return wasRejected ? read.expiring() : nil }
        guard let answer = await poster.post(request) else { return nil }
        do throws(MCPOAuthError) {
            return read.refreshed(
                with: try MCPOAuthTokenAnswer.parse(status: answer.status, body: answer.body),
                at: now()
            )
        } catch {
            guard let after = read.afterFailedRefresh(error) else {
                log.error("A sign-in could not be renewed", error: error, context: connection)
                return nil
            }
            log.info("A sign-in expired", detail: connection)
            return after
        }
    }

    /// - Returns: The `Authorization` that holds now: the record's, or the one of a sign-in made meanwhile.
    private func write(
        _ record: MCPSignIn,
        over read: MCPSignIn,
        of connection: String,
        serverURL: String
    ) async throws(Store.Failure) -> String? {
        let current = try await store.signIn(of: connection)
        guard MCPSignIn.mayReplace(current, readAs: read) else {
            guard let current, case .signedIn = current.status(serverURL: serverURL) else { return nil }
            return current.authorization
        }
        try await store.setSignIn(record, of: connection)
        return record.authorization
    }

    // MARK: - Sign in

    /// - Returns: `false`, with nothing written, when the connection lost its name since ``renames(of:)`` gave
    ///   `renames`: the record would stay under a name no connection has.
    package func keep(
        _ record: MCPSignIn,
        of connection: String,
        unlessRenamedSince renames: Int? = nil
    ) async throws(Store.Failure) -> Bool {
        guard let held = await locks.take([connection]) else { throw Store.lockNotHad }
        defer { held.release() }
        if let renames, locks.renames(of: connection) != renames { return false }
        try await store.setSignIn(record, of: connection)
        return true
    }

    package func renames(of connection: String) -> Int {
        locks.renames(of: connection)
    }

    /// Makes the next sign-in register anew, unless another sign-in has changed the client meanwhile.
    package func noteClientUnknown(_ clientId: String, of connection: String) async throws(Store.Failure) {
        guard let held = await locks.take([connection]) else { throw Store.lockNotHad }
        defer { held.release() }
        guard var record = try await store.signIn(of: connection), record.client.clientId == clientId,
            !record.clientRejected
        else { return }
        record.clientRejected = true
        try await store.setSignIn(record, of: connection)
    }

    // MARK: - Sign out

    /// The tokens go first and the client stays for the next sign-in; a revocation that fails does not keep the
    /// machine signed in.
    package func signOut(_ connection: String) async throws(Store.Failure) {
        guard let revocationOfDroppedTokens = try await endSession(of: connection) else { return }
        await revoke(revocationOfDroppedTokens, of: connection)
    }

    /// Signs out of deleted connections; the revocations follow in `background`, so the deletion, which a sync waits
    /// for, does not wait on the servers.
    package func signOutDeleted(
        _ connections: [String],
        revoking background: TaskBag
    ) async throws(Store.Failure) {
        var revocations: [(connection: String, request: MCPOAuthRequest)] = []
        var failure: Store.Failure?
        for connection in connections where SyncedConnection.isValidName(connection) {
            do throws(Store.Failure) {
                if let request = try await endSession(of: connection) { revocations.append((connection, request)) }
            } catch {
                failure = failure ?? error
            }
        }
        if !revocations.isEmpty {
            background.run { [revocations] in
                for revocation in revocations { await revoke(revocation.request, of: revocation.connection) }
            }
        }
        if let failure { throw failure }
    }

    private func endSession(of connection: String) async throws(Store.Failure) -> MCPOAuthRequest? {
        let neverSignedIn = try await store.signIn(of: connection) == nil
        guard !neverSignedIn else { return nil }
        guard let held = await locks.take([connection]) else { throw Store.lockNotHad }
        defer { held.release() }
        guard let record = try await store.signIn(of: connection), record != record.signedOut() else { return nil }
        try await store.setSignIn(record.signedOut(), of: connection)
        return try? record.revocationRequest()
    }

    private func revoke(_ revocation: MCPOAuthRequest, of connection: String) async {
        let poster = poster
        let revoked = await TimeLimit.run(within: revocationLimit) { () async -> Bool in
            guard let answer = await poster.post(revocation) else { return false }
            return (200...299).contains(answer.status)
        }
        if revoked != true { log.info("A server did not revoke a sign-in", detail: connection) }
    }

    // MARK: - Renames

    /// Takes the locks for a change that moves the records with a connection's other values; the caller releases
    /// them, after ``noteRenamed(_:)``.
    ///
    /// A name no lock file can have, as an older version may have saved, needs none: no renewal of it runs.
    package func lock(_ connections: [String]) async -> SignInLocks.Held? {
        await locks.take(connections.filter(SyncedConnection.isValidName))
    }

    /// A sign-in to one of `connections` that began before writes nothing after this.
    package func noteRenamed(_ connections: [String]) {
        locks.noteRenamed(connections)
    }
}

extension MachineSignIns where Store: SignInMovingStore {
    package func rename(from: String, to: String) async throws(Store.Failure) {
        guard from != to else { return }
        guard let held = await locks.take([from, to]) else { throw Store.lockNotHad }
        defer { held.release() }
        try await store.moveSignIn(from: from, to: to)
        locks.noteRenamed([from])
    }
}
