import DrakkarModel
import DrakkarProtocol
import Foundation

extension ConnectionsStore: AgentRequestPlace {
    /// By the id alone: a connection renamed while its request waits is still the one the notice tells of.
    func waits(_ id: UUID, about name: String) -> Bool { shownRequest(id) != nil }

    func allow(_ id: UUID, about name: String) async throws {
        guard let shown = shownRequest(id) else { throw AgentRequestGone() }
        try await allow(shown)
    }

    func decline(_ id: UUID, about name: String) async throws {
        guard let shown = shownRequest(id) else { throw AgentRequestGone() }
        try await decline(shown)
    }

    package func connection(ofRequest id: UUID) -> String? {
        snapshot.requests.first { $0.id == id }?.change.connection
    }

    private func shownRequest(_ id: UUID) -> ShownConnectionRequest? {
        connection(ofRequest: id).flatMap(snapshot.shownRequest)
    }

    package func allow(_ shown: ShownConnectionRequest) async throws {
        let name = shown.entry.name
        let isLoaded = app?.automationsOfConnections.isLoaded == true
        let users = users(of: name).map { ConnectionUser(name: $0.name, projectPath: $0.projectPath) }
        let deleted = try await answering(name) { book async throws(HostError) in
            try await book.allow(shown, users: isLoaded ? users : nil)
        }
        if let deleted {
            await noteDeleted(name, until: deleted)
        } else {
            testing.testIfSignInServes(name)
        }
    }

    package func decline(_ shown: ShownConnectionRequest) async throws {
        let name = shown.entry.name
        let deleted = try await answering(name) { book async throws(HostError) in try await book.decline(shown) }
        if let deleted { await noteDeleted(name, until: deleted) }
    }

    private func answering(
        _ name: String,
        _ answer: (HostConnectionBook) async throws(HostError) -> Date?
    ) async throws -> Date? {
        guard let book else { throw AutomationActionError.noSuchAutomation }
        let deleted: Date?
        do throws(HostError) {
            deleted = try await answer(book)
        } catch {
            await refresh()
            if case .connections(.changedSinceShown(name)) = error { throw AgentRequestGone() }
            throw AutomationActionError.refused(reason: ErrorText.of(error))
        }
        await refresh()
        return deleted
    }

    func tellAsked(_ news: AgentRequestNews) {
        // Answered, or replaced by a later one, before it was read: that one is told of itself.
        guard let app, let request = snapshot.requests.first(where: { $0.id == news.request }) else { return }
        let agent = request.author.agent
        let name = request.change.connection
        let origin = app.requestOrigin(of: agent, agentID: news.agentID, machine: nil)
        let notice = AgentRequestNotice(
            id: request.id,
            subject: .connection(name),
            agent: agent,
            title: Self.requestText(request.change).title(by: agent, of: name),
            place: origin.words(of: agent)
        )
        app.noticeCenter.post(
            .agentRequest(notice),
            category: .projectChanged,
            from: origin.source,
            in: origin.window
        )
    }

    /// The secrets the settings of `entry` name, and those of the change an agent asks for after them: the user sets a
    /// value before the Allow that needs it.
    package func secretNames(of entry: ConnectionEntry) -> [String] {
        let named = entry.shown?.secretNames ?? []
        let asked = snapshot.shownRequest(about: entry.name)?.proposed?.secretNames ?? []
        return named + asked.filter { !named.contains($0) }
    }

    package static func requestText(_ change: ConnectionChange) -> AgentRequestText {
        AgentRequestText(change.verb, "connection")
    }
}
