import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct OpenTabs: Codable, Hashable, Sendable {
    package var places: [OpenPlace]

    package init(places: [OpenPlace]) {
        self.places = places
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        places = try container.decodeEachIfPresent(OpenPlace.self, forKey: .places) ?? []
    }

    package func changedPlaces(since earlier: OpenTabs) -> [OpenPlace]? {
        guard places.map(\.address) == earlier.places.map(\.address) else { return nil }
        return zip(places, earlier.places).filter { $0 != $1 }.map(\.0)
    }

    package func agent(_ agentID: String) -> OpenTabAgent? {
        places.lazy.flatMap(\.tabs).flatMap(\.agents).first { $0.agentID == agentID }
    }

    package func agent(in session: AgentSession) -> OpenTabAgent? {
        places.lazy.flatMap(\.tabs).flatMap(\.agents).first { $0.agent == session.agent && $0.session == session.id }
    }
}

package struct OpenPlace: Codable, Hashable, Sendable {
    package static let scratchName = "Scratch"

    /// `nil` for Scratch.
    package var address: WorkspaceAddress?
    /// Whose place it is, which the address of an agent's copy does not tell; `nil` for Scratch.
    package var project: ProjectID?
    package var name: String
    /// The second line of its row in the sidebar, such as `merged` or `needs you · 2 tabs`; `nil` when it has none.
    package var note: String?
    /// Empty for a workspace whose agent waits for its setup: the topic `setups` tells it by the same address.
    package var tabs: [OpenTab]

    package init(
        address: WorkspaceAddress?,
        project: ProjectID? = nil,
        name: String,
        note: String?,
        tabs: [OpenTab]
    ) {
        self.address = address
        self.project = project
        self.name = name
        self.note = note
        self.tabs = tabs
    }

    /// An address of a kind this client does not know fails the place: without one it would read as Scratch.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        address = try container.decodeIfPresent(WorkspaceAddress.self, forKey: .address)
        project = try container.decodeIfPresent(ProjectID.self, forKey: .project)
        name = try container.decode(String.self, forKey: .name)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        tabs = try container.decodeEachIfPresent(OpenTab.self, forKey: .tabs) ?? []
    }
}

package struct OpenTab: Codable, Hashable, Sendable, Identifiable {
    package var id: UUID
    package var title: String
    package var agents: [OpenTabAgent]

    package init(id: UUID, title: String, agents: [OpenTabAgent]) {
        self.id = id
        self.title = title
        self.agents = agents
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        agents = try container.decodeEachIfPresent(OpenTabAgent.self, forKey: .agents) ?? []
        guard !agents.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .agents, in: container, debugDescription: "no known agent")
        }
    }
}

package struct OpenTabAgent: Codable, Hashable, Sendable {
    /// Its pane; `nil` for a tab of Scratch that has not started its agent since Drakkar did.
    package var agentID: String?
    package var agent: AgentKind
    /// `nil` before the agent has one that can go on.
    package var session: String?
    package var title: String
    package var isRunning: Bool
    /// What its dot shows; `nil` for one not started, and for a status this client does not know.
    package var status: AgentStatus?

    package init(
        agentID: String?,
        agent: AgentKind,
        session: String?,
        title: String,
        isRunning: Bool,
        status: AgentStatus? = nil
    ) {
        self.agentID = agentID
        self.agent = agent
        self.session = session
        self.title = title
        self.isRunning = isRunning
        self.status = status
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        agentID = try container.decodeIfPresent(String.self, forKey: .agentID)
        agent = try container.decode(AgentKind.self, forKey: .agent)
        session = try container.decodeIfPresent(String.self, forKey: .session)
        title = try container.decode(String.self, forKey: .title)
        isRunning = try container.decode(Bool.self, forKey: .isRunning)
        status = try? container.decodeIfPresent(AgentStatus.self, forKey: .status)
    }
}
