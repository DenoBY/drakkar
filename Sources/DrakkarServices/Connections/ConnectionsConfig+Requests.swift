import DrakkarLocalFiles
import DrakkarModel
import Foundation

extension ConnectionsConfig {
    package func ask(_ proposal: Connection, by author: AgentChangeAuthor, asNew: Bool = false)
        async throws(ConnectionsConfigError) -> ConnectionRequest?
    {
        try checkName(of: proposal)
        var live = try readableLive()
        let shown = snapshot()
        let name = proposal.name
        if asNew || shown.entry(named: name) == nil {
            try checkNaming(of: proposal, live: live, allowed: readableAllowed())
        }
        let replaced = shown.shownRequest(about: name)?.request
        guard let change = shown.change(saving: proposal) else {
            if let replaced { try await forget(replaced) }
            return nil
        }
        if let replaced, replaced.change == change { return replaced }
        let request = ConnectionRequest(by: author, change)
        // Before the file has a new one, so it never waits there as if edited by hand.
        try changeRequests { $0.put(request) }
        if case .add(let connection) = change.kind {
            live.put(connection)
            do {
                if shown.entry(named: name) == nil { try forgetLeftBindings(of: name) }
                try write(live, to: liveFile)
            } catch {
                try? changeRequests { requests in
                    if let replaced { requests.put(replaced) } else { requests.drop { $0 == request } }
                }
                throw error
            }
        }
        if let replaced { await eraseValues(only: replaced) }
        return request
    }

    package func askDelete(_ name: String, by author: AgentChangeAuthor)
        async throws(ConnectionsConfigError) -> ConnectionRequest
    {
        let shown = snapshot()
        guard shown.entry(named: name) != nil else { throw .noSuchConnection(name) }
        let change = ConnectionChange(connection: name, kind: .delete)
        let replaced = shown.shownRequest(about: name)?.request
        if let replaced, replaced.change == change { return replaced }
        let request = ConnectionRequest(by: author, change)
        try changeRequests { $0.put(request) }
        if let replaced { await eraseValues(only: replaced) }
        return request
    }

    package func allowRequest(_ shown: ShownConnectionRequest) throws(ConnectionsConfigError) {
        let waiting = try checkShown(shown)
        guard let proposed = waiting.proposed else { throw .changedSinceShown(shown.entry.name) }
        try checkName(of: proposed)
        var live = try readableLive()
        var allowed = try allowedForWriting()
        for others in [live, allowed] {
            if let problem = ConnectionName.clash(in: others.filter { $0.name != proposed.name } + [proposed]) {
                throw .nameProblem(problem)
            }
        }
        live.put(proposed)
        allowed.put(proposed)
        try write(live, to: liveFile)
        try write(allowed, to: allowedFile)
        try changeRequests { $0.drop { $0 == waiting.request } }
    }

    package func declineRequest(_ shown: ShownConnectionRequest) async throws(ConnectionsConfigError) {
        let waiting = snapshot().shownRequest(about: shown.entry.name)?.request
        guard let waiting, waiting.id == shown.request.id else { throw .changedSinceShown(shown.entry.name) }
        try await forget(waiting)
    }

    func forget(_ request: ConnectionRequest) async throws(ConnectionsConfigError) {
        try changeRequests { $0.drop { $0 == request } }
        await eraseValues(only: request)
    }

    /// Erases the values of the secrets that `request`, answered or replaced, alone named: nothing shows them any more,
    /// and a later connection naming one would get it.
    func eraseValues(only request: ConnectionRequest) async {
        let name = request.change.connection
        let now = snapshot()
        let kept = [now.entry(named: name)?.current, now.entry(named: name)?.allowed]
        let named = Set((kept + [now.shownRequest(about: name)?.proposed]).compactMap { $0?.secretNames }.joined())
        for secret in request.change.settings?.secretNames ?? [] where !named.contains(secret) {
            do throws(ConnectionSecretError) {
                try await secrets.remove(secret, in: name)
            } catch {
                Self.log.error("A value only a declined change named stayed", error: error)
            }
        }
    }

    @discardableResult
    func checkShown(_ shown: ShownConnectionRequest) throws(ConnectionsConfigError) -> ShownConnectionRequest {
        guard let waiting = snapshot().shownRequest(about: shown.entry.name), waiting.isAnswered(by: shown) else {
            throw .changedSinceShown(shown.entry.name)
        }
        return waiting
    }

    func changeRequests(_ change: (inout AgentRequests<ConnectionChange>) -> Void)
        throws(ConnectionsConfigError)
    {
        do throws(VersionedFileError) {
            try requestsFile.change(change)
        } catch {
            throw .notSaved(PersistenceError(writing: requestsFile.url, error))
        }
    }
}
