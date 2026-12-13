#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension FlowLine {
    /// Whether the line runs something on this Mac and so needs the user's Allow before Drakkar runs it.
    ///
    /// Commands (on each message, when a role finishes, around tools, before finishing) and raw hooks
    /// run. So does a skill (or a "when the task fits" rule, which the agent loads as a skill) whose
    /// text runs a command as it loads, as `loading` reads it, or whose folder holds an executable
    /// file. Other rules and skills, roles, reminders and plugin references do not.
    ///
    /// - Parameter loading: What the agents run as they load a skill's text.
    /// - Returns: Whether the line waits for Allow until the user gives it.
    package func needsApproval(loading: any FlowLoadCommands) -> Bool {
        approvalParts(loading: loading) != nil
    }

    /// The exact text the user approves for this line in `flow`, `nil` when it runs nothing.
    ///
    /// It covers the flow, the line id, the kind and everything that decides what runs and when: a
    /// changed command, hook or trigger gives a different text and needs Allow again, and so does a check turned to
    /// block once, which lets the agent past it; back to always, it is the text allowed before. The title, `enabled`
    /// and time limit are not part of it. Fields are length-prefixed, so text moved from
    /// one field to the next does not give the same result.
    ///
    /// - Parameters:
    ///   - flow: The slug of the flow the line belongs to.
    ///   - loading: What the agents run as they load a skill's text; it decides only whether a skill
    ///     or a "when the task fits" rule runs anything, and is never part of the text.
    /// - Returns: The text an approval is keyed by.
    package func approvalText(inFlow flow: String, loading: any FlowLoadCommands) -> String? {
        guard let parts = approvalParts(loading: loading) else { return nil }
        return ([flow, id, FlowFile.kindName(of: kind)] + parts).map { "\($0.utf8.count):\($0)" }.joined(
            separator: "\n"
        )
    }

    // The fields that decide what the line runs and when, `nil` when it runs nothing; one case per
    // kind keeps what each approval covers side by side.
    // swiftlint:disable:next cyclomatic_complexity
    private func approvalParts(loading: any FlowLoadCommands) -> [String]? {
        switch kind {
        case .rule, .role, .plugin:
            return nil
        case .ruleWhenFits(let when, let text):
            guard !loading.loadCommands(in: text).isEmpty else { return nil }
            return [when, text]
        case .skill(let skill):
            guard skill.runsSomething(loading: loading) else { return nil }
            // Every file of the folder by path, permission and content: any change asks again.
            let files = skill.files.flatMap { [$0.path, $0.executable ? "executable" : "", $0.digest] }
            return [skill.name, skill.when, skill.body] + files
        case .roleDone(let done):
            return [done.role, done.command]
        case .messageCommand(let command):
            return [command.command]
        case .toolCheck(let check):
            guard case .command(let command) = check.action else { return nil }
            return [check.timing.rawValue, check.tools, command] + Self.approvalParts(of: check.blocking)
        case .finishCheck(let check):
            guard case .command(let command) = check.action else { return nil }
            return [check.condition.rawValue, command] + Self.approvalParts(of: check.blocking)
        case .rawHook(let hook):
            return [hook.event, hook.matcher, hook.handler]
        }
    }

    private static func approvalParts(of blocking: FlowBlocking) -> [String] {
        blocking == .once ? ["block-once"] : []
    }
}

extension FlowLine {
    /// What a skill or a "when the task fits" rule runs by itself, for the line waiting for Allow.
    ///
    /// Every executable file of the folder, then every command its text runs as it loads, as
    /// `loading` lists them. Empty for other kinds, whose command is their own field.
    package func runsByItself(loading: any FlowLoadCommands) -> [String] {
        switch kind {
        case .skill(let skill):
            return skill.files.filter(\.executable).map { "\($0.path) (executable)" }
                + loading.loadCommands(in: skill.body)
        case .ruleWhenFits(_, let text):
            return loading.loadCommands(in: text)
        default:
            return []
        }
    }

    /// Whether the line runs a command as the agent loads it, not only a script next to it.
    package func runsLoadCommand(loading: any FlowLoadCommands) -> Bool {
        switch kind {
        case .skill(let skill): !loading.loadCommands(in: skill.body).isEmpty
        case .ruleWhenFits(_, let text): !loading.loadCommands(in: text).isEmpty
        default: false
        }
    }
}

/// Who wrote the text of a line waiting for Allow, as `flow-approvals.json` remembers it; it only
/// names the change on the page, it never approves anything.
package enum FlowChange: Sendable, Hashable {
    /// An agent's tool call.
    case agent(AgentKind)
    /// The user added it from the agent's home folder; the sheet did not show what it runs.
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

/// A line of a flow, by the flow's slug and the line's id.
package struct FlowLineRef: Sendable, Hashable, Codable {
    package var flow: String
    package var line: String

    package init(flow: String, line: String) {
        self.flow = flow
        self.line = line
    }
}
