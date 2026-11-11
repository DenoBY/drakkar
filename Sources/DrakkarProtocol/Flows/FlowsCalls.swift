import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A change of the Mac's flows an agent of a host asked for: it waits on the host until a client of the Mac takes it,
/// and the Mac applies it as it applies a change its own agent makes, a line that runs something waiting for Allow.
///
/// The host never applies it to its own copy (``FlowsCopy``): the Mac is the source of the flows.
package struct FlowProposal: Codable, Hashable, Sendable, Identifiable {
    package var id: UUID
    /// The agent that asked for it.
    package var agent: AgentKind
    /// The agent's pane, `nil` for an agent outside one.
    package var agentID: String?
    /// The workspace the agent works in, as its client placed it; `nil` for none.
    package var workspace: AgentWorkspace?
    /// When the agent asked for it.
    package var at: Timestamp
    package var change: FlowProposalChange

    package init(
        id: UUID = UUID(),
        agent: AgentKind,
        agentID: String?,
        workspace: AgentWorkspace?,
        at: Timestamp,
        change: FlowProposalChange
    ) {
        self.id = id
        self.agent = agent
        self.agentID = agentID
        self.workspace = workspace
        self.at = at
        self.change = change
    }
}

/// What a ``FlowProposal`` changes, as the flow tools change the Mac's flows.
package enum FlowProposalChange: Codable, Hashable, Sendable {
    /// Writes `line` into the flow `flow`, adding it when it is new.
    case saveLine(flow: String, line: FlowLine)
    /// Removes line `id` from the flow `flow`.
    case deleteLine(flow: String, id: String)
    /// Writes `set` into the flow `flow`, adding it when it is new.
    case saveSet(flow: String, set: FlowSet)
    /// Creates an empty flow named `name`.
    case createFlow(name: String)
    /// Renames the flow `flow`.
    case renameFlow(flow: String, name: String)
    /// Copies the flow `flow` with its lines under the name `name`.
    case duplicateFlow(flow: String, name: String)
}

/// The params of `flows.proposals.take`: the proposals a client of the Mac took.
package struct FlowProposalsTakeParams: Codable, Hashable, Sendable {
    package var ids: [UUID]

    package init(ids: [UUID]) {
        self.ids = ids
    }
}

/// The params of `flows.plugins`: the projects whose plugin folders the host links to their flows and keeps linked.
package struct FlowPluginsParams: Codable, Hashable, Sendable {
    /// The projects' roots on the host's machine.
    package var roots: [String]

    package init(roots: [String]) {
        self.roots = roots
    }
}

/// A project's plugin folder as `flows.plugins` answers it.
package struct FlowPluginFolder: Codable, Hashable, Sendable {
    /// The project's root, as the call named it.
    package var root: String
    /// The folder its agents load the flow's plugins from (`--plugin-dir`); `nil` when it has none: no flows, no flow
    /// for it, or one that could not be built.
    package var folder: String?

    package init(root: String, folder: String?) {
        self.root = root
        self.folder = folder
    }
}

/// The state of the `flows` topic: the version of the host's copy of the flows and the proposals that wait.
package struct FlowsTopicSnapshot: Codable, Hashable, Sendable {
    /// The version of the copy the host has, `nil` before a client sent one.
    package var version: String?
    /// The proposals no client took yet, oldest first.
    package var proposals: [FlowProposal]

    package init(version: String?, proposals: [FlowProposal]) {
        self.version = version
        self.proposals = proposals
    }
}

/// The kinds of the events of the `flows` topic.
package enum FlowsEventKind {
    /// A client sent a copy of the flows; the payload is its version as a string.
    package static let synced = "synced"
    /// An agent asked for a change; the payload is the ``FlowProposal``, the key its id.
    package static let proposed = "proposed"
    /// A client took proposals; the payload is ``FlowProposalsTakeParams``.
    package static let taken = "taken"
}

extension EventTopic {
    /// The host's copy of the Mac's flows and the changes its agents ask for (``FlowsTopicSnapshot``).
    package static let flows = EventTopic(rawValue: "flows")
}

extension RPCMethod where Params == FlowsCopy, Result == Empty {
    /// Gives the host the Mac's flows in place of the copy it keeps: its checks, plugins and Always rules come from
    /// them, with or without the Mac.
    package static var flowsSync: Self { Self("flows.sync", changesState: true) }
}

extension RPCMethod where Params == Empty, Result == [FlowProposal] {
    /// Lists the proposals that wait for a client of the Mac, oldest first.
    package static var flowsProposals: Self { Self("flows.proposals", changesState: false) }
}

extension RPCMethod where Params == FlowPluginsParams, Result == [FlowPluginFolder] {
    /// Builds the plugins of the host's copy of the flows and points each named project's folder at its flow, as it
    /// does for the projects laid out on it, then answers each project's folder; the host keeps them linked as the
    /// flows and the projects' preferences change.
    package static var flowsPlugins: Self { Self("flows.plugins", changesState: true) }
}

extension RPCMethod where Params == FlowProposalsTakeParams, Result == Empty {
    /// Forgets proposals a client of the Mac took into its flows; an id the host does not keep is no failure.
    package static var flowsProposalsTake: Self { Self("flows.proposals.take", changesState: true) }
}

/// The client of a host's copy of the flows and of its agents' proposals.
package struct HostFlows: Sendable {
    private let client: HostClient

    package init(client: HostClient) {
        self.client = client
    }

    /// Gives the host `copy` in place of the one it keeps.
    package func sync(_ copy: FlowsCopy) async throws(HostError) {
        _ = try await client.call(.flowsSync, copy)
    }

    /// Has the host link the plugin folders of the projects at `roots` to their flows.
    ///
    /// - Returns: Each root's folder, `nil` for a project with none.
    package func plugins(roots: [String]) async throws(HostError) -> [String: String?] {
        let folders = try await client.call(.flowsPlugins, FlowPluginsParams(roots: roots))
        return Dictionary(folders.map { ($0.root, $0.folder) }) { first, _ in first }
    }

    /// The proposals that wait, oldest first.
    package func proposals() async throws(HostError) -> [FlowProposal] {
        try await client.call(.flowsProposals, Empty())
    }

    /// Forgets the proposals with `ids`, which the client took.
    package func take(_ ids: [UUID]) async throws(HostError) {
        _ = try await client.call(.flowsProposalsTake, FlowProposalsTakeParams(ids: ids))
    }

    /// The proposals that wait, as the host tells them: all of them each time the subscription starts or comes back,
    /// then each new one; followed again after a gap, until the caller stops.
    package func waiting() -> AsyncStream<[FlowProposal]> {
        let client = client
        return AsyncStream { continuation in
            let task = Task {
                var position: EventPosition?
                while !Task.isCancelled {
                    do {
                        for try await delivery in await client.events([.flows], after: position) {
                            position = delivery.position
                            if let proposals = Self.proposals(in: delivery) { continuation.yield(proposals) }
                        }
                        break
                    } catch is SubscriptionLagged {
                        // The events missed may hold proposals: the next subscription starts from a snapshot.
                        position = nil
                    } catch {
                        // The host refused: it keeps no such topic.
                        break
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The proposals `delivery` tells of, `nil` for one that tells of none.
    private static func proposals(in delivery: EventDelivery) -> [FlowProposal]? {
        switch delivery {
        case .snapshot(_, let snapshots):
            guard let state = snapshots.first(where: { $0.topic == .flows })?.payload,
                let snapshot = try? state.decode(FlowsTopicSnapshot.self)
            else { return nil }
            return snapshot.proposals
        case .event(let event):
            guard event.kind == FlowsEventKind.proposed else { return nil }
            return (try? event.payload.decode(FlowProposal.self)).map { [$0] }
        }
    }
}
