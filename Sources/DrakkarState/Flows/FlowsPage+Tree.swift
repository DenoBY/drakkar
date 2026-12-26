import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// What is picked in the tree of Settings › Flows; the right of the page shows it.
package enum FlowSelection: Sendable, Hashable {
    /// A group by id, by its row in the section of an agent; `nil` for Shared.
    case group(String, in: AgentKind?)
    /// A line by id.
    case line(String)

    /// The id of its row in the tree, unique in the flow.
    package var key: String {
        switch self {
        case .group(let id, let agent): "group/\(agent?.rawValue ?? "")/\(id)"
        case .line(let id): "line/" + id
        }
    }

    /// The line it is; `nil` for a group.
    package var line: String? {
        if case .line(let id) = self { id } else { nil }
    }

    package var group: String? {
        if case .group(let id, _) = self { id } else { nil }
    }

    /// The agent whose section it is in; `nil` for Shared.
    package var agent: AgentKind? {
        switch self {
        case .group(_, let agent): agent
        case .line(let id): FlowPlace.parse(id, agents: AgentKind.agents)?.place.agent
        }
    }
}

/// The checkbox of a row of the tree.
package enum FlowTreeCheck: Sendable, Hashable {
    case on
    case off
    /// On, but its group is off, so it does nothing: a grey tick that comes back with it.
    case held
    /// Waiting for Allow: it can't be turned on or off until then.
    case waiting
}

/// A row of the tree of Settings › Flows with the rows under it.
package struct FlowTreeNode: Sendable, Hashable, Identifiable {
    package enum Item: Sendable, Hashable {
        case group(FlowGroup)
        case line(FlowLine)
    }

    package var item: Item
    package var selection: FlowSelection
    package var name: String
    /// Under the name: what the line is, a hook's events with their matchers, or what stands in its way.
    package var detail = ""
    /// True when ``detail`` says it waits for Allow.
    package var isWaiting = false
    package var isRefused = false
    /// Greyed: it does nothing, being off itself or in a group that is off.
    package var isOff = false
    package var check: FlowTreeCheck
    package var children: [FlowTreeNode] = []

    package var id: String { selection.key }

    /// Whether the row with ``FlowSelection/key`` `key` is under it.
    package func holds(_ key: String) -> Bool {
        children.contains { $0.id == key }
    }
}

/// A part of the tree: what every agent gets, or what only one does.
package struct FlowTreeSection: Sendable, Hashable, Identifiable {
    package var agent: AgentKind?
    package var rows: [FlowTreeNode]

    package var id: String { agent?.rawValue ?? "" }

    package var title: String { FlowsPage.sectionTitle(agent) }

    package var folders: String {
        guard let agent else {
            return FlowPlace.Kind.allCases.filter(\.isShared).map(\.folder).joined(separator: ", ")
        }
        return agent.rawValue + "/"
    }

    package var flattened: [FlowTreeNode] { rows.flatMap { [$0] + $0.children } }
}

extension FlowsPage {
    package static func sectionTitle(_ agent: AgentKind?) -> String { agent?.displayName ?? "Shared" }

    /// The tree of `flow`: what agents share, then a section of each of `agents`.
    ///
    /// In a section the lines in no group come first, by kind — rules, skills, subagents, hooks — in the flow's order
    /// within a kind, then its groups with their lines. A group with lines in two sections has a row in both; one with
    /// no lines stands in Shared. A line naming a group the flow lacks is in none, greyed.
    ///
    /// - Parameters:
    ///   - flow: The flow, a new line or group not saved yet included.
    ///   - agents: The agents that get a section.
    ///   - waiting: Ids of the lines waiting for Allow.
    ///   - requests: The agents' changes of its lines that wait for Allow, by line id; those lines work as they are.
    ///   - refused: Ids of the lines their agent did not take.
    /// - Returns: The sections, top to bottom, one without rows too.
    package static func tree(
        of flow: Flow,
        agents: [AgentKind],
        waiting: Set<String> = [],
        requests: [String: FlowRequest] = [:],
        refused: Set<String> = []
    ) -> [FlowTreeSection] {
        ([nil] + agents.map(Optional.some)).map { agent in
            FlowTreeSection(
                agent: agent,
                rows: rows(of: agent, in: flow, waiting: waiting, requests: requests, refused: refused)
            )
        }
    }

    private static func rows(
        of agent: AgentKind?,
        in flow: Flow,
        waiting: Set<String>,
        requests: [String: FlowRequest],
        refused: Set<String>
    ) -> [FlowTreeNode] {
        let own = flow.lines.filter { $0.agent == agent }
        func rows(in group: String?) -> [FlowTreeNode] {
            let lines = own.filter { line in line.group.flatMap(flow.group(_:))?.id == group }
            return FlowPlace.Kind.allCases.flatMap { kind in lines.filter { $0.kind == kind } }
                .map { lineNode($0, in: flow, waiting: waiting, requests: requests, refused: refused) }
        }
        let groups = flow.groups.compactMap { group -> FlowTreeNode? in
            let rows = rows(in: group.id)
            let isEmpty = !flow.lines.contains { $0.group == group.id }
            guard !rows.isEmpty || (isEmpty && agent == nil) else { return nil }
            return FlowTreeNode(
                item: .group(group),
                selection: .group(group.id, in: agent),
                name: group.name,
                isOff: !group.enabled,
                check: group.enabled ? .on : .off,
                children: rows
            )
        }
        return rows(in: nil) + groups
    }

    private static func lineNode(
        _ line: FlowLine,
        in flow: Flow,
        waiting: Set<String>,
        requests: [String: FlowRequest],
        refused: Set<String>
    ) -> FlowTreeNode {
        let isWaiting = waiting.contains(line.id)
        let asked = requests[line.id].map { request in
            request.change.kind == .delete ? "removal waits for Allow" : "change waits for Allow"
        }
        let changed = line.lost != nil && !line.enabled ? "off · changed in the update" : nil
        let isActive = flow.isActive(line)
        let isRefused = !isWaiting && asked == nil && isActive && refused.contains(line.id)
        let refusal = isRefused ? "\(line.agent?.displayName ?? "The agent") refused it" : nil
        return FlowTreeNode(
            item: .line(line),
            selection: .line(line.id),
            name: line.title.isEmpty ? "Untitled" : line.title,
            detail: isWaiting ? "waits for Allow" : asked ?? changed ?? refusal ?? summary(of: line),
            isWaiting: isWaiting || asked != nil,
            isRefused: isRefused,
            isOff: !isActive,
            check: isWaiting ? .waiting : !line.enabled ? .off : isActive ? .on : .held
        )
    }

    /// What `line` is, under its name: `rule`, `skill`, `subagent`, or a hook's events with their matchers as its file
    /// has them, `PreToolUse · Edit|Write, Bash`.
    package static func summary(of line: FlowLine) -> String {
        let events = FlowFileField.events(of: line)
        return events.isEmpty ? kindLabel(of: line.kind).lowercased() : events.joined(separator: "; ")
    }
}
