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
    /// Writes a file of a line into the flow `flow`, or what it says of the line; the line is new when it lacks it.
    case saveFile(flow: String, file: FlowFileArguments)
    /// Removes the line at `path` from the flow `flow`, or the file of its folder `path` names.
    case deleteFile(flow: String, path: String)
    /// Writes `group` into the flow `flow`, adding it when it is new.
    case saveGroup(flow: String, group: FlowGroup)
    /// Creates an empty flow named `name`.
    case createFlow(name: String)
    /// Renames the flow `flow`.
    case renameFlow(flow: String, name: String)
    /// Copies the flow `flow` with its lines under the name `name`.
    case duplicateFlow(flow: String, name: String)
    /// A change of a line kept from a Drakkar whose flows were not folders of files yet: the Mac refuses it.
    case outdated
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

/// A project's flow plugins of one agent as `flows.plugins` answers them.
package struct FlowPluginFolder: Codable, Hashable, Sendable {
    /// The project's root, as the call named it.
    package var root: String
    /// Real paths, which stay as they are however the flow changes later; none with no flows, no flow for it, or one that
    /// could not be built.
    package var folders: [String]
    package var agent: AgentKind

    package init(root: String, agent: AgentKind, folders: [String]) {
        self.root = root
        self.agent = agent
        self.folders = folders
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

extension RPCMethod where Params == FlowsCopy, Result == FlowsSyncAnswer {
    /// Gives the host the Mac's flows in place of the copy it keeps: its checks, plugins and Always rules come from
    /// them, with or without the Mac.
    package static var flowsSync: Self { Self("flows.sync", changesState: true) }
}

/// The answer of `flows.sync`: the lines that name a program the host's machine lacks.
package struct FlowsSyncAnswer: Codable, Hashable, Sendable {
    package var missing: [FlowMissingProgram]

    package init(missing: [FlowMissingProgram] = []) {
        self.missing = missing
    }
}

/// A script of a line that a machine cannot run: the program its `#!` names is not there.
package struct FlowMissingProgram: Codable, Hashable, Sendable {
    package var line: FlowLineRef
    /// The program as the script names it: `/usr/bin/python3`, `node`.
    package var program: String

    package init(line: FlowLineRef, program: String) {
        self.line = line
        self.program = program
    }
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
    ///
    /// - Returns: The lines whose scripts the host's machine cannot run.
    @discardableResult
    package func sync(_ copy: FlowsCopy) async throws(HostError) -> [FlowMissingProgram] {
        try await client.call(.flowsSync, copy).missing
    }

    /// Has the host link the plugin folders of the projects at `roots` to their flows.
    ///
    /// - Returns: The folders of each root's plugins by the agent that loads them, none for a project without a flow.
    package func plugins(roots: [String]) async throws(HostError) -> [String: [AgentKind: [URL]]] {
        let folders = try await client.call(.flowsPlugins, FlowPluginsParams(roots: roots))
        return folders.reduce(into: [:]) { plugins, project in
            guard !project.folders.isEmpty else { return }
            plugins[project.root, default: [:]][project.agent] = project.folders
                .map { URL(filePath: $0, directoryHint: .isDirectory) }
        }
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
    /// then each new one; followed again after a gap or a failure, until the caller stops.
    ///
    /// - Parameter retryDelay: How long to wait before asking again for a subscription the host failed.
    /// - Returns: The proposals, in the host's order.
    package func waiting(retryDelay: Duration = .seconds(1)) -> AsyncStream<[FlowProposal]> {
        let client = client
        return AsyncStream { continuation in
            let task = Task {
                for await delivery in client.follow([.flows], afterLag: .fromSnapshots, retryDelay: retryDelay) {
                    if let proposals = Self.proposals(in: delivery) { continuation.yield(proposals) }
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
            guard case .flowProposed(let proposal) = event.body else { return nil }
            return [proposal]
        }
    }
}
