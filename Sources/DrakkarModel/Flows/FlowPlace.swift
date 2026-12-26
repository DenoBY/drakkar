/// Where a line of a flow is in the flow's folder, which is also what the line is and whose.
///
///     rules/<name>.md              every agent's
///     skills/<name>/SKILL.md
///     <agent>/rules/<name>.md      only that agent's
///     <agent>/skills/<name>/SKILL.md
///     <agent>/agents/<name>.md
///     <agent>/hooks/<name>/hook.json
package struct FlowPlace: Sendable, Hashable, Codable {
    package enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        case rule
        case skill
        case subagent
        case hook

        package var folder: String {
            switch self {
            case .rule: "rules"
            case .skill: "skills"
            case .subagent: "agents"
            case .hook: "hooks"
            }
        }

        /// The file that makes a folder a line of this kind; `nil` for a line that is one file.
        package var mainFile: String? {
            switch self {
            case .skill: "SKILL.md"
            case .hook: "hook.json"
            case .rule, .subagent: nil
            }
        }

        /// Whether agents can share a line of this kind: only plain text and standard skills read the same everywhere.
        package var isShared: Bool { self == .rule || self == .skill }
    }

    /// The agent whose line it is; `nil` for a line of every agent.
    package var agent: AgentKind?
    package var kind: Kind
    package var name: String

    package init(agent: AgentKind? = nil, kind: Kind, name: String) {
        self.agent = agent
        self.kind = kind
        self.name = name
    }

    /// The folder it is in, inside the flow's: `rules`, `claude/hooks`.
    package var folder: String {
        Self.folder(of: kind, for: agent)
    }

    package static func folder(of kind: Kind, for agent: AgentKind?) -> String {
        (agent.map { "\($0.rawValue)/" } ?? "") + kind.folder
    }

    /// The path of its file or folder inside the flow's folder: `rules/tone.md`, `claude/hooks/gate`.
    package var path: String {
        kind.mainFile == nil ? "\(folder)/\(mainFileName)" : "\(folder)/\(name)"
    }

    /// The path of the file that holds its text: `rules/tone.md`, `claude/hooks/gate/hook.json`.
    package var mainPath: String {
        kind.mainFile.map { "\(path)/\($0)" } ?? path
    }

    /// The name of the file that holds its text: `tone.md`, `SKILL.md`.
    package var mainFileName: String {
        kind.mainFile ?? "\(name).\(Self.fileExtension(of: kind, for: agent))"
    }

    private static func fileExtension(of kind: Kind, for agent: AgentKind?) -> String {
        guard kind == .subagent, let dialect = agent?.definition?.flowDialect else { return "md" }
        return dialect.subagentFileExtension
    }

    /// What `path`, a path inside a flow's folder, names: a line, and the file of its folder when it goes further in.
    ///
    /// - Parameters:
    ///   - path: Such as `rules/tone.md`, `skills/plan`, `claude/hooks/gate/check.py`.
    ///   - agents: The agents a flow may have a folder for.
    /// - Returns: The line and the path inside its folder, `nil` for the line itself or the file with its text; `nil`
    ///   for a path no line can have.
    package static func parse(_ path: String, agents: [AgentKind]) -> (place: FlowPlace, file: String?)? {
        var parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var agent: AgentKind?
        if let first = parts.first, let named = agents.first(where: { $0.rawValue == first }) {
            agent = named
            parts.removeFirst()
        }
        guard parts.count >= 2, let kind = Kind.allCases.first(where: { $0.folder == parts[0] }),
            agent != nil || kind.isShared
        else { return nil }
        guard let mainFile = kind.mainFile else {
            let ending = "." + fileExtension(of: kind, for: agent)
            guard parts.count == 2, parts[1].hasSuffix(ending) else { return nil }
            return (FlowPlace(agent: agent, kind: kind, name: String(parts[1].dropLast(ending.count))), nil)
        }
        let place = FlowPlace(agent: agent, kind: kind, name: parts[1])
        let file = parts.dropFirst(2).joined(separator: "/")
        if parts.count == 2 || file == mainFile { return (place, nil) }
        return FlowLineFile.isSafe(file, besides: mainFile) ? (place, file) : nil
    }
}
