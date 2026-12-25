#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension FlowLine {
    /// Whether the line runs something on this Mac and so needs the user's Allow before an agent gets it.
    ///
    /// Hooks run. So does a skill or a subagent whose file runs or allows something by itself, as `loading` reads it, or
    /// a skill whose folder holds an executable file. Rules and other skills and subagents do not.
    package func needsApproval(loading: any FlowLoadCommands) -> Bool {
        switch kind {
        case .hook: true
        case .skill, .subagent: !runsByItself(loading: loading).isEmpty
        case .rule: false
        }
    }

    /// The exact text the user approves for this line in `flow`, `nil` when it runs nothing.
    ///
    /// It covers the flow, the line's place and every file of it by path, execute bit and content: whatever a command
    /// calls next to it is part of what was allowed, without reading the command. The title, About, group and switch
    /// are not part of it. Fields are length-prefixed, so text moved from one to the next does not give the same result.
    ///
    /// - Parameters:
    ///   - flow: The slug of the flow the line belongs to.
    ///   - loading: What the agents run as they load a file; it decides only whether the line runs anything, and is never
    ///     part of the text.
    /// - Returns: The text an approval is keyed by.
    package func approvalText(inFlow flow: String, loading: any FlowLoadCommands) -> String? {
        guard needsApproval(loading: loading) else { return nil }
        let files = files.flatMap { [$0.path, $0.executable ? "executable" : "", $0.digest] }
        return ([flow, id, text] + files).map { "\($0.utf8.count):\($0)" }.joined(separator: "\n")
    }

    /// What a skill or a subagent runs by itself, for the line waiting for Allow.
    ///
    /// Every executable file of its folder, then what its own file runs or allows, as `loading` lists it. Empty for a
    /// rule, and for hooks, which run as a whole.
    package func runsByItself(loading: any FlowLoadCommands) -> [String] {
        switch kind {
        case .skill, .subagent:
            files.filter(\.executable).map { "\($0.path) (executable)" } + loading.runs(inFile: text)
        case .rule, .hook:
            []
        }
    }
}

/// Who wrote the text of a line waiting for Allow, as `flow-approvals.json` remembers it; it only
/// names the change on the page, it never approves anything.
package enum FlowChange: Sendable, Hashable {
    /// An agent's tool call.
    case agent(AgentKind)
    case imported
    /// An edit outside Drakkar: by hand, by an agent's own file tools, or files changed after the
    /// page showed them.
    case outside

    /// Reads a stored mark: an agent's raw value, `imported` or `outside`; `nil` for anything else.
    package init?(mark: String) {
        switch mark {
        case "imported": self = .imported
        case "outside": self = .outside
        default:
            guard let agent = AgentKind(rawValue: mark) else { return nil }
            self = .agent(agent)
        }
    }

    /// The value kept in the file.
    package var mark: String {
        switch self {
        case .agent(let agent): agent.rawValue
        case .imported: "imported"
        case .outside: "outside"
        }
    }
}

/// Who wrote a version of a flow file, as its history remembers it; it only names the version in
/// History, it never approves anything.
package enum FlowVersionAuthor: Sendable, Hashable {
    /// The user, in Drakkar's own interface.
    case user
    /// An agent's tool call.
    case agent(AgentKind)
    /// An edit outside Drakkar: by hand or by an agent's own file tools.
    case outside

    /// Reads a stored mark: `user`, `outside` or an agent's raw value; `nil` for anything else.
    package init?(mark: String) {
        switch mark {
        case "user": self = .user
        case "outside": self = .outside
        default:
            guard let agent = AgentKind(rawValue: mark) else { return nil }
            self = .agent(agent)
        }
    }

    /// The value kept in the history.
    package var mark: String {
        switch self {
        case .user: "user"
        case .agent(let agent): agent.rawValue
        case .outside: "outside"
        }
    }
}

/// A line of a flow, by the flow's slug and the line's path in it.
package struct FlowLineRef: Sendable, Hashable, Codable {
    package var flow: String
    package var line: String

    package init(flow: String, line: String) {
        self.flow = flow
        self.line = line
    }
}
