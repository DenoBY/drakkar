import DrakkarModel
import DrakkarProtocol

protocol OpenTabsEngine: AreaEngine {
    func isOpen(_ connection: ObjectIdentifier) -> Bool
    func publish(_ body: HostEventBody, key: String)
}

extension HostEngine: OpenTabsEngine {
    var openTabs: EngineOpenTabs { awayFromTabs.openTabs }
}

final class EngineOpenTabs {
    private var told: [(connection: ObjectIdentifier, tabs: OpenTabs)] = []

    var shown: OpenTabs? { told.first?.tabs }

    func placeName(ofAgent agentID: String) -> String? {
        shown?.places.first { $0.tabs.flatMap(\.agents).contains { $0.agentID == agentID } }?.name
    }

    func placeName(at address: WorkspaceAddress) -> String? {
        shown?.places.first { $0.address == address }?.name
    }

    var snapshot: JSONValue { shown.flatMap { try? JSONValue(encoding: $0) } ?? .null }

    func take(_ tabs: OpenTabs?, from connection: ObjectIdentifier, on engine: isolated some OpenTabsEngine) {
        let before = shown
        if let index = told.firstIndex(where: { $0.connection == connection }) {
            if let tabs { told[index].tabs = tabs } else { told.remove(at: index) }
        } else if let tabs, engine.isOpen(connection) {
            told.append((connection, tabs))
        }
        tellChange(from: before, on: engine)
    }

    func session(of agentID: String) -> AgentSession? {
        guard let agent = shown?.agent(agentID), let session = agent.session else { return nil }
        return AgentSession(agent: agent.agent, id: session)
    }

    func connectionGone(_ connection: ObjectIdentifier, on engine: isolated some OpenTabsEngine) {
        take(nil, from: connection, on: engine)
    }

    private func tellChange(from before: OpenTabs?, on engine: isolated some OpenTabsEngine) {
        guard shown != before else { return }
        guard let shown, let places = before.flatMap(shown.changedPlaces) else {
            engine.publish(.openTabs(shown), key: "")
            return
        }
        for place in places { engine.publish(.openPlace(place), key: "") }
    }
}

extension HostEngine {
    func tellOpenTabs(_ tabs: OpenTabs?, from connection: ObjectIdentifier) {
        openTabs.take(tabs, from: connection, on: self)
    }

    func nameOfOpenPlace(ofAgent agentID: String) -> String? { openTabs.placeName(ofAgent: agentID) }

    func nameOfOpenPlace(at address: WorkspaceAddress) -> String? { openTabs.placeName(at: address) }

    func sessionOfOpenTab(_ agentID: String) -> AgentSession? { openTabs.session(of: agentID) }

    func sessionRenamed(_ session: AgentSession, to name: String) {
        turns.renamed(session, to: name, inOpenTab: openTabs.shown?.agent(in: session)?.agentID, on: self)
    }
}
