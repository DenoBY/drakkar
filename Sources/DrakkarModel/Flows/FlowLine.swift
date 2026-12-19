#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// One line of a flow: a rule, a skill, a role, a check or a hook, stored as one Markdown file.
///
/// Single-line fields (`title`, `when`, `callItFor`, `tools`, `matcher`, names) hold no line breaks;
/// long text (rule text, skill body, role instructions, commands, reminders, hook JSON) has no
/// leading or trailing blank lines. ``FlowFile`` writes values in that shape.
package struct FlowLine: Sendable, Hashable, Identifiable, Codable {
    /// The file name without `.md`, a ``FlowSlug``.
    package var id: String
    package var title: String
    /// A disabled line stays in the flow but does nothing.
    package var enabled: Bool
    /// The id of the ``FlowSet`` the line is in, `nil` for none; see ``Flow/setOf(_:)``.
    package var set: String?
    /// One line on what the line does, shown under its name; empty for none.
    ///
    /// Not part of ``approvalText(inFlow:loading:)``: like the title, it changes what the user reads, not what runs.
    package var about: String
    package var kind: Kind

    package init(
        id: String,
        title: String,
        enabled: Bool = true,
        set: String? = nil,
        about: String = "",
        kind: Kind
    ) {
        self.id = id
        self.title = title
        self.enabled = enabled
        self.set = set
        self.about = about
        self.kind = kind
    }

    /// The time limit of a command line whose file does not set one.
    package static let defaultTimeLimit = Duration.seconds(120)
    /// The longest time limit a line may set.
    package static let maxTimeLimit = Duration.seconds(3600)

    /// The time limit of a line that runs at a hook event, `nil` for one that does not.
    package var timeLimit: Duration? {
        switch kind {
        case .roleDone(let done): done.timeLimit
        case .messageCommand(let command): command.timeLimit
        case .toolCheck(let check): check.timeLimit
        case .finishCheck(let check): check.timeLimit
        case .rule, .ruleWhenFits, .skill, .role, .rawHook, .plugin: nil
        }
    }

    /// How often the failing command of a check stops the agent; `nil` for a line whose check runs no command now, such
    /// as a reminder, which stops nothing.
    package var commandBlocking: FlowBlocking? {
        switch kind {
        case .toolCheck(let check):
            guard case .command = check.action else { return nil }
            return check.blocking
        case .finishCheck(let check):
            guard case .command = check.action else { return nil }
            return check.blocking
        case .rule, .ruleWhenFits, .skill, .role, .roleDone, .messageCommand, .rawHook, .plugin:
            return nil
        }
    }

    /// Sets how often a check's failing command stops the agent, kept while the check is a reminder; a line that is
    /// not a check stays as it is.
    package mutating func setBlocking(_ blocking: FlowBlocking) {
        switch kind {
        case .toolCheck(var check):
            check.blocking = blocking
            kind = .toolCheck(check)
        case .finishCheck(var check):
            check.blocking = blocking
            kind = .finishCheck(check)
        case .rule, .ruleWhenFits, .skill, .role, .roleDone, .messageCommand, .rawHook, .plugin:
            break
        }
    }

    /// How long the snapshot of the working copies for "files changed in this reply" may take, all
    /// folders together; past it the reply counts as changed.
    package static let snapshotLimit = Duration.seconds(30)

    /// The longest time a line's check may take: its time limit, plus ``snapshotLimit`` for a check
    /// on files changed in the reply, which snapshots before its command runs. `nil` for a line that
    /// does not run at a hook event.
    package var checkBudget: Duration? {
        guard let timeLimit else { return nil }
        if case .finishCheck(let check) = kind, check.condition == .filesChanged {
            return timeLimit + Self.snapshotLimit
        }
        return timeLimit
    }

    /// Everything the hook of a line that runs at a hook event stands for, `nil` for one that does not.
    ///
    /// The line id, the kind, what it runs or says, the tools, timing, condition or role that decide
    /// when, and its budget, length-prefixed like ``approvalText(inFlow:loading:)``. A session's hooks
    /// keep the line as it was when the agent started: a check runs only while the line still reads the same,
    /// in whichever flow it is.
    package var checkText: String? {
        let parts: [String]
        switch kind {
        case .messageCommand(let command):
            parts = [command.command]
        case .toolCheck(let check):
            parts = [check.timing.rawValue, check.tools] + Self.parts(of: check.action)
        case .finishCheck(let check):
            parts = [check.condition.rawValue] + Self.parts(of: check.action)
        case .roleDone(let done):
            parts = [done.role, done.command]
        case .rule, .ruleWhenFits, .skill, .role, .rawHook, .plugin:
            return nil
        }
        guard let budget = checkBudget else { return nil }
        let fields = [id, FlowFile.kindName(of: kind)] + parts + [String(budget.components.seconds)]
        return fields.map { "\($0.utf8.count):\($0)" }.joined(separator: "\n")
    }

    /// The name the line reaches the agent's session under, `skill:<name>` for a skill or a "when the task fits" rule
    /// (both skills the agent calls by name) and `role:<id>` for a role; `nil` for a rule, a check or a hook, which
    /// have no name there.
    package var sessionName: String? {
        switch kind {
        case .skill(let skill): "skill:\(skill.name)"
        case .ruleWhenFits: "skill:\(id)"
        case .role: "role:\(id)"
        case .rule, .roleDone, .messageCommand, .toolCheck, .finishCheck, .rawHook, .plugin: nil
        }
    }

    private static func parts(of action: FlowCheckAction) -> [String] {
        switch action {
        case .command(let command): ["command", command]
        case .reminder(let text): ["reminder", text]
        }
    }

    private static func parts(of action: FlowFinishCheck.Action) -> [String] {
        switch action {
        case .command(let command): ["command", command]
        case .handTo(let role, let message): ["hand-to", role, message]
        case .reminder(let text): ["reminder", text]
        }
    }

    /// What the line does, with what only that kind of line has.
    package enum Kind: Sendable, Hashable, Codable {
        /// Always: text added to every session of the flow.
        case rule(text: String)
        /// When the task fits: text the agent loads when the task matches `when`.
        case ruleWhenFits(when: String, text: String)
        /// A skill the agent can call or load when the task matches.
        case skill(FlowSkill)
        /// A subagent the main agent hands work to.
        case role(FlowRole)
        /// A command run when a role finishes.
        case roleDone(FlowRoleDone)
        /// A command run on each message the user sends.
        case messageCommand(FlowCommand)
        /// A command or reminder around tool calls.
        case toolCheck(FlowToolCheck)
        /// A check before the agent finishes a reply.
        case finishCheck(FlowFinishCheck)
        /// Any hook of the agent, as its JSON.
        case rawHook(FlowRawHook)
        /// An imported plugin, by its folder name.
        case plugin(name: String)
    }
}

/// A skill of a flow: a folder `<id>/` with `SKILL.md` and the files next to it.
package struct FlowSkill: Sendable, Hashable, Codable {
    /// The skill's kebab-case name, as the agent calls it.
    package var name: String
    /// When the agent should use it.
    package var when: String
    /// The `SKILL.md` text below its header.
    package var body: String
    /// The other files of the skill's folder, sorted by path; empty for a skill kept as one file.
    ///
    /// Read from disk; a save writes only `SKILL.md`. Creating the skill (from the page, an import, an
    /// Undo), duplicating its flow, deleting it and the page's own file edits write or remove them.
    package var files: [FlowSkillFile]
    /// Whether the skill is a folder; `false` for a skill written as one `<id>.md` file before skills
    /// were folders, which is still read and saved where it is.
    package var isFolder: Bool

    package init(name: String, when: String, body: String, files: [FlowSkillFile] = [], isFolder: Bool = true) {
        self.name = name
        self.when = when
        self.body = body
        self.files = files
        self.isFolder = isFolder
    }

    /// Whether the skill runs something by itself: its text runs a command as the agent loads it, as
    /// `loading` reads it, or a file next to it is executable.
    package func runsSomething(loading: any FlowLoadCommands) -> Bool {
        !loading.loadCommands(in: body).isEmpty || files.contains(where: \.executable)
    }
}

/// A file of a skill's folder besides `SKILL.md`: a script, a template, a reference.
package struct FlowSkillFile: Sendable, Hashable, Codable {
    /// The path inside the skill's folder, such as `scripts/collect.sh`.
    package var path: String
    package var data: Data
    /// The SHA-256 of `data` in hex; the line's approval covers it.
    package var digest: String
    /// Whether the file has an execute permission, so it can be run as it is.
    package var executable: Bool

    package init(path: String, data: Data, digest: String, executable: Bool = false) {
        self.path = path
        self.data = data
        self.digest = digest
        self.executable = executable
    }

    /// Whether `path` stays inside the skill's folder, is not hidden and is not `SKILL.md` in any case, which a disk
    /// that ignores case would write over the skill's own.
    package static func isSafe(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !path.hasPrefix("/") && !parts.isEmpty
            && parts.allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
            && !path.equalsIgnoringCase(FlowFile.skillFileName)
    }
}

/// A subagent the main agent hands work to; its name is the line's id.
package struct FlowRole: Sendable, Hashable, Codable {
    /// The model a role runs on.
    package enum Model: String, Sendable, Hashable, CaseIterable, Codable {
        case sameAsMain = "same-as-main"
        case opus, sonnet, haiku
    }

    /// What a role may do to files.
    package enum Access: String, Sendable, Hashable, CaseIterable, Codable {
        case readOnly = "read-only"
        case canEdit = "can-edit"
    }

    /// When the main agent should call the role.
    package var callItFor: String
    package var instructions: String
    package var model: Model
    package var access: Access

    package init(callItFor: String, instructions: String, model: Model = .sameAsMain, access: Access = .readOnly) {
        self.callItFor = callItFor
        self.instructions = instructions
        self.model = model
        self.access = access
    }
}

/// A command run when a role finishes.
package struct FlowRoleDone: Sendable, Hashable, Codable {
    /// The id of the role line.
    package var role: String
    package var command: String
    package var timeLimit: Duration

    package init(role: String, command: String, timeLimit: Duration = FlowLine.defaultTimeLimit) {
        self.role = role
        self.command = command
        self.timeLimit = timeLimit
    }
}

/// A shell command with a time limit.
package struct FlowCommand: Sendable, Hashable, Codable {
    package var command: String
    package var timeLimit: Duration

    package init(command: String, timeLimit: Duration = FlowLine.defaultTimeLimit) {
        self.command = command
        self.timeLimit = timeLimit
    }
}

/// What a check does: run a command or remind the agent of something.
package enum FlowCheckAction: Sendable, Hashable, Codable {
    case command(String)
    case reminder(String)
}

/// A command or reminder around tool calls.
package struct FlowToolCheck: Sendable, Hashable, Codable {
    /// When the check runs relative to the tool call.
    package enum Timing: String, Sendable, Hashable, CaseIterable, Codable {
        case before, after
        case afterFailure = "after-failure"
    }

    package var timing: Timing
    /// The tools it applies to as the user wrote them, in the agent's names (``FlowDialect/fileEditTools``, or
    /// ``FlowDialect/shellTool`` and a pattern); empty for every tool.
    package var tools: String
    package var action: FlowCheckAction
    package var timeLimit: Duration
    /// ``FlowBlocking/once`` lets a failing command through when the agent saw each line of its output before; kept
    /// for a reminder too, which stops nothing, so a switch back to a command keeps it.
    package var blocking: FlowBlocking

    package init(
        timing: Timing,
        tools: String,
        action: FlowCheckAction,
        timeLimit: Duration = FlowLine.defaultTimeLimit,
        blocking: FlowBlocking = .always
    ) {
        self.timing = timing
        self.tools = tools
        self.action = action
        self.timeLimit = timeLimit
        self.blocking = blocking
    }
}

/// A check before the agent finishes a reply.
package struct FlowFinishCheck: Sendable, Hashable, Codable {
    /// When the check applies.
    package enum Condition: String, Sendable, Hashable, CaseIterable, Codable {
        case always
        /// Only when the reply changed files.
        case filesChanged = "files-changed"
    }

    /// What the check does.
    package enum Action: Sendable, Hashable, Codable {
        case command(String)
        /// Hands the work to the role with id `role`, asking it `message`.
        case handTo(role: String, message: String)
        case reminder(String)
    }

    package var condition: Condition
    package var action: Action
    package var timeLimit: Duration
    /// As ``FlowToolCheck/blocking``; only a command stops the agent.
    package var blocking: FlowBlocking

    package init(
        condition: Condition = .always,
        action: Action,
        timeLimit: Duration = FlowLine.defaultTimeLimit,
        blocking: FlowBlocking = .always
    ) {
        self.condition = condition
        self.action = action
        self.timeLimit = timeLimit
        self.blocking = blocking
    }
}

/// How often a check's failing command stops the agent.
package enum FlowBlocking: String, Sendable, Hashable, CaseIterable, Codable {
    /// Each time it fails.
    case always
    /// Once: a failure whose every output line this line already showed the agent in its session lets it through, as
    /// the agent knows those objections and chose to go on.
    case once
}

/// A hook of the agent kept as written; the agent's adapter reads its event, matcher and handler.
package struct FlowRawHook: Sendable, Hashable, Codable {
    /// The hook event in the agent's words, such as `PreToolUse`.
    package var event: String
    /// The event's matcher, empty for none.
    package var matcher: String
    /// The hook handler as a JSON object, such as `{"type": "command", "command": "…"}`.
    package var handler: String

    package init(event: String, matcher: String = "", handler: String) {
        self.event = event
        self.matcher = matcher
        self.handler = handler
    }
}
