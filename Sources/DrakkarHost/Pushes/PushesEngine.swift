import DrakkarLink
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol PushesEngine: AreaEngine {
    var pushes: EnginePushes { get }
    nonisolated var identity: HostEngine.Identity { get }
    nonisolated var places: AgentPlaces { get }
    var pendingAsks: EnginePendingAsks { get }
    var openTabs: EngineOpenTabs { get }
    var setups: EngineSetups { get }

    func turnEntry(of agentID: String) -> AgentTurns.Entry?
    func isRemoved(_ device: HostEngine.DeviceID?) -> Bool
    func publish(_ body: HostEventBody, key: String)
    func reply(_ id: RequestID, _ result: some Codable & Sendable, on connection: FrameConnection)
    func send(_ failure: RPCFailure, on connection: FrameConnection)
}

extension HostEngine: PushesEngine {
    var pushes: EnginePushes { awayFromTabs.pushes }
}

extension PushesEngine {
    func pushLineOpened(_ line: PushLine, to device: HostEngine.DeviceID) {
        pushes.lineOpened(line, to: device, on: self)
    }

    func pushLineClosed(_ id: UUID, to device: HostEngine.DeviceID) { pushes.lineClosed(id, to: device) }

    func pushReplied(_ reply: PushReply, from device: HostEngine.DeviceID) {
        pushes.replied(reply, from: device, on: self)
    }

    func placeName(ofAgent agentID: String) -> String? {
        let open = openTabs.shown?.places.first { $0.tabs.flatMap(\.agents).contains { $0.agentID == agentID } }
        if let open { return open.name }
        guard let workspace = places.workspace(of: agentID) else {
            let isOfScratch = places.isPlaced(agentID) && places.inboxItem(of: agentID) == nil
            return isOfScratch ? OpenPlace.scratchName : nil
        }
        return (workspace.id == nil ? workspace.projectName : nil)
            ?? URL(filePath: workspace.folder).lastPathComponent
    }

    func placeName(of setup: SetupOfWorkspace) -> String? {
        openTabs.shown?.places.first { $0.address == setup.address }?.name ?? setups.folderNames[setup.id]
    }

    func projectName(ofAgent agentID: String, in projects: EngineProjects) -> String? {
        places.workspace(of: agentID).map { $0.projectName ?? projects.shownName(ofProjectAt: $0.project) }
    }
}
