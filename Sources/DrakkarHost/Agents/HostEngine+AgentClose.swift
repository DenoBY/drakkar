import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension HostEngine {
    /// Closes the chat of an agent as its window's Close does; its session stays among the sessions.
    ///
    /// - Throws: `busy(agentRunning)` while the agent works or waits for the user, unless `stopsWork`.
    func close(_ agentID: String, stopsWork: Bool) async throws(HostError) {
        let turn = turnEntry(of: agentID)?.turn
        guard places.isPlaced(agentID), turn != nil || openTabs.shown?.agent(agentID) != nil else { throw .notFound }
        let isBusy = turn.map { $0.exit == nil && $0.displayStatus.isBusy } ?? false
        guard stopsWork || !isBusy else { throw .busy(.agentRunning) }
        guard role == .userMac else { return try await endAgent(agentID) }
        let close = WorkspaceToolApply.CloseChat(id: UUID(), agentID: agentID)
        switch await toolApplies.ask(.closeChat(close), on: self) {
        case .told(.chatClosed(true)): return
        case .told: throw .notFound
        case .silent, .nobody: throw .refused(.windowGone)
        }
    }

    /// Ends what the machine itself runs in `folders`: the Mac's window ends its own with its tabs.
    ///
    /// - Returns: Why the folders may not go yet; `nil` once nothing of it runs.
    func stopWork(in folders: [URL]) async -> WorkspaceHold? {
        guard role == .server else { return nil }
        let keys = Set(folders.map(PathKey.normalized))
        for key in keys { stopSetup(at: key) }
        let deadline = ContinuousClock.now + Self.setupPatience
        while runningSetups().keys.contains(where: keys.contains) {
            guard ContinuousClock.now < deadline else { return .setupRunning }
            try? await Task.sleep(for: Self.setupLook)
        }
        for (agentID, place) in places.all() where keys.contains(PathKey.normalized(place.folder)) {
            do {
                try await endAgent(agentID)
            } catch .notFound {
                // A pane with no agent's terminal, such as one whose agent ended.
            } catch {
                log.error("An agent of a workspace being deleted did not end", error: error)
                return .agentWorking
            }
        }
        return nil
    }

    private static let setupPatience = Duration.seconds(10)
    private static let setupLook = Duration.milliseconds(50)

    private func endAgent(_ agentID: String) async throws(HostError) {
        guard let terminal = agentTerminals.sessionsByAgent[agentID] else { throw .notFound }
        do {
            try await terminals.close(terminal)
        } catch .notFound {
            // Its program ended by itself.
        }
        places.forget(agentID)
        agentGone(agentID)
        launches.sessions.removeFiles(ofAgent: agentID)
        creations.forgetStartedAgent(agentID, on: self)
    }
}
