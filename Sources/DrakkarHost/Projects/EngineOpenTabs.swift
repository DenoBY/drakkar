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

    func sessionOfOpenTab(_ agentID: String) -> AgentSession? {
        guard let agent = openTabs.shown?.agent(agentID), let session = agent.session else { return nil }
        return AgentSession(agent: agent.agent, id: session)
    }

    func sessionRenamed(_ session: AgentSession, to name: String) {
        let title = SessionTitle(text: name, source: .custom)
        let running = turns.agents.records.values.filter { $0.agent == session.agent && $0.sessionID == session.id }
        for record in running { turns.take(title, of: session, by: record.key, on: self) }
        guard let open = openTabs.shown?.agent(in: session)?.agentID, !running.contains(where: { $0.agentID == open })
        else { return }
        let notice = AgentNotice.titled(agentID: open, session: session.id, title)
        publish(.agentNotice(notice, source: "session.title"), key: open)
    }
}
