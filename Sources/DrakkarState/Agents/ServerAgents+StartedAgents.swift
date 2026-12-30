import DrakkarModel
import DrakkarProtocol
import Foundation
import Observation

extension ServerAgents {
    func showStartedAgents(of host: HostID) {
        guard let followed = startsFollowing[host], !followed.unshown.isEmpty else { return }
        var created: [CreatedBatch] = []
        var waiting: [ProjectStore] = []
        var waitsOutside = false
        for started in followed.unshown.values.sorted(by: { $0.agentID < $1.agentID }) {
            switch show(started, on: host, client: followed.client) {
            case .shown: break
            case .created(let workspace, let store, let requester):
                note(store.toolName(of: workspace), of: requester, in: store, among: &created)
            case .noPlace: continue
            case .notListed(let store):
                if !waiting.contains(where: { $0 === store }) { waiting.append(store) }
                continue
            case .notReadyOutside:
                waitsOutside = true
                continue
            }
            startsFollowing[host]?.unshown[started.agentID] = nil
        }
        created.forEach(tell)
        for store in waiting { showAgain(host) { _ = store.workspaces.count } }
        if waitsOutside {
            showAgain(host) { [scratch, inboxPanes] in _ = (scratch.isRestored, inboxPanes.listedItems) }
        }
    }

    private enum ShowStart {
        case shown
        case created(WorkspaceModel, in: ProjectStore, requester: String)
        case noPlace
        case notListed(ProjectStore)
        case notReadyOutside
    }

    private func show(_ started: HostStartedAgent, on host: HostID, client: HostClient) -> ShowStart {
        guard let id = UUID(uuidString: started.agentID), !isShown(id) else { return .shown }
        if let outside = started.outside {
            let folder = URL(filePath: started.workspace.folder, directoryHint: .isDirectory)
            let pane = PaneModel(id: id, kind: started.agent, directory: folder)
            return show(started, in: pane, outside, on: host, client: client) ? .shown : .notReadyOutside
        }
        // Its saved tabs may hold this very pane.
        guard let store = place(of: host, at: started.workspace.project), store.places.isLive,
            store.tabState.layoutToRestore == nil
        else { return .noPlace }
        guard let workspace = show(started, id: id, in: store) else { return .notListed(store) }
        guard let requester = started.requester, !workspace.isMain else { return .shown }
        return .created(workspace, in: store, requester: requester)
    }

    private func note(
        _ name: String,
        of requester: String,
        in store: ProjectStore,
        among created: inout [CreatedBatch]
    ) {
        if let index = created.firstIndex(where: { $0.requester == requester }) {
            created[index].names.append(name)
        } else {
            created.append(CreatedBatch(store: store, names: [name], requester: requester))
        }
    }

    private func tell(_ batch: CreatedBatch) {
        let asker = UUID(uuidString: batch.requester).flatMap { id in
            batch.store.tabs.first { $0.panes[id] != nil }
        }
        let parent = asker.map(batch.store.workspace(of:)) ?? batch.store.main
        delegate?.noticesApp.notifyCreated(batch.names, parent: parent, in: batch.store, asker: asker)
    }

    private struct CreatedBatch {
        // swiftlint:disable:next whole_store_carried - carries the project the batch shows in
        let store: ProjectStore
        var names: [String]
        let requester: String
    }

    private func isShown(_ id: UUID) -> Bool {
        (scratch.panes + inboxPanes.allPanes).contains { $0.id == id }
            || (appWindows.allStores + placeStores).contains { store in
                store.tabs.contains { $0.panes[id] != nil }
            }
    }

    private func showAgain(_ host: HostID, onceChanged read: () -> Void) {
        withObservationTracking(read) { [weak self] in
            Task { @MainActor in self?.showStartedAgents(of: host) }
        }
    }

    private func show(_ started: HostStartedAgent, id: UUID, in store: ProjectStore) -> WorkspaceModel? {
        let key = PathKey.normalized(started.workspace.folder)
        guard let workspace = ([store.main] + store.workspaces).first(where: { PathKey.normalized($0.path) == key })
        else { return nil }
        if let session = started.sessionID.map({ AgentSession(agent: started.agent, id: $0) }),
            let (tab, ended) = store.model.openPane(in: session), !ended.isUp
        {
            let pane = PaneModel(id: id, kind: started.agent, directory: ended.directory)
            pane.names.saved = ended.names.shown
            endServerSessions(of: [ended])
            tab.replace(ended.id, with: pane)
            reattachServerAgent(in: pane, to: started.session, or: Self.start(goingOnWith: started), of: store)
            delegate?.scheduleSave()
            return workspace
        }
        let tab = TabModel(workspacePath: workspace.path)
        let pane = PaneModel(id: id, kind: started.agent, directory: workspace.path)
        tab.add(pane, beside: nil, axis: .sideBySide)
        if !workspace.isMain {
            tab.rename(store.toolName(of: workspace))
            // In the strip, running, but the user stays where he is.
            tab.setOpen(false)
            workspace.lastRan = started.agent
            workspace.markStopped(nil)
        }
        store.tabs.append(tab)
        reattachServerAgent(in: pane, to: started.session, or: Self.start(goingOnWith: started), of: store)
        delegate?.scheduleSave()
        return workspace
    }

    private static func start(goingOnWith started: HostStartedAgent) -> AgentStart {
        started.sessionID.map { .resume(sessionID: $0) } ?? .new()
    }

    private func show(
        _ started: HostStartedAgent,
        in pane: PaneModel,
        _ outside: HostStartedAgent.Outside,
        on host: HostID,
        client: HostClient
    ) -> Bool {
        switch outside {
        case .scratch:
            guard scratch.isRestored else { return false }
            let savedTab = started.sessionID.flatMap { session in
                scratch.tabs.first { $0.machine == host && $0.session == session }
            }
            if let shown = savedTab?.pane {
                guard !shown.isUp else { return true }
                endServerSessions(of: [shown])
            }
            let tab = savedTab ?? ScratchTab(kind: .agent, machine: host, store: scratch)
            tab.goOn(in: pane, session: started.sessionID, on: (host, client))
            scratch.adopt(tab)
            attach(pane, of: started, on: host, client: client) { [weak tab] in tab?.startOnceShown() }
        case .inboxItem(let item):
            guard inboxPanes.listedItems.contains(item) else { return false }
            guard inboxPanes.pane(ofItem: item) == nil else { return true }
            inboxPanes.adopt(pane, ofItem: item, on: host, through: client)
            attach(pane, of: started, on: host, client: client) { [weak inboxPanes] in inboxPanes?.end(ofItem: item) }
        }
        return true
    }

    private func attach(
        _ pane: PaneModel,
        of started: HostStartedAgent,
        on host: HostID,
        client: HostClient,
        gone: @escaping () -> Void
    ) {
        pane.launch.startsUnseen = true
        followServerAgents(of: host, client: client)
        let start = Self.start(goingOnWith: started)
        guard let terminals = services.serverTerminals else {
            runs?.cannotLaunchAgent(in: pane, start: start)
            return
        }
        let agent = AgentOnServer(session: started.session, client: client, terminals: terminals, start: start)
        attach(pane, to: agent, gone: gone)
    }
}
