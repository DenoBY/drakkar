import DrakkarModel
import Foundation

/// A line of a flow in the format before flows were folders of the agents' own files.
///
/// Its `flow.json` has no version. Read only to take it over (``ClaudeOldFlows``). Frozen: it says what that format was.
struct OldFlowLine: Sendable, Hashable {
    /// The file name without `.md`, a ``FlowSlug``.
    var id: String
    var title: String
    var enabled: Bool
    var set: String?
    var about: String
    var kind: Kind

    /// The time limit of a command line whose file does not set one.
    static let defaultTimeLimit = Duration.seconds(120)
    /// The longest time limit a line may set.
    static let maxTimeLimit = Duration.seconds(3600)

    var timeLimit: Duration {
        switch kind {
        case .roleDone(let done): done.timeLimit
        case .messageCommand(let command): command.timeLimit
        case .toolCheck(let check): check.timeLimit
        case .finishCheck(let check): check.timeLimit
        case .rule, .ruleWhenFits, .skill, .role, .rawHook, .plugin: Self.defaultTimeLimit
        }
    }

    /// What it had that no agent's hooks have.
    var loss: FlowLoss? {
        switch kind {
        case .toolCheck(let check):
            guard case .command = check.action else { return nil }
            return check.blocking == .once ? .blockOnce : nil
        case .finishCheck(let check):
            switch check.action {
            case .handTo: return .handTo
            case .command:
                return check.condition == .filesChanged ? .filesChanged : check.blocking == .once ? .blockOnce : nil
            case .reminder: return check.condition == .filesChanged ? .filesChanged : nil
            }
        case .plugin: return .plugin
        case .rule, .ruleWhenFits, .skill, .role, .roleDone, .messageCommand, .rawHook: return nil
        }
    }

    enum Kind: Sendable, Hashable {
        /// Always: text added to every session of the flow.
        case rule(text: String)
        /// When the task fits: text the agent loads when the task matches `when`.
        case ruleWhenFits(when: String, text: String)
        case skill(OldSkill)
        case role(OldRole)
        case roleDone(OldRoleDone)
        /// A command run on each message the user sends.
        case messageCommand(OldCommand)
        case toolCheck(OldToolCheck)
        case finishCheck(OldFinishCheck)
        case rawHook(OldRawHook)
        /// An imported plugin, by its folder name.
        case plugin(name: String)
    }
}

/// A skill of a flow: a folder `<id>/` with `SKILL.md` and the files next to it.
struct OldSkill: Sendable, Hashable {
    /// The skill's kebab-case name, as the agent calls it.
    var name: String
    /// When the agent should use it.
    var when: String
    /// The `SKILL.md` text below its header.
    var body: String
    /// The other files of the skill's folder, sorted by path; empty for a skill kept as one file.
    ///
    var files: [FlowLineFile] = []
}

/// A subagent the main agent hands work to; its name is the line's id.
struct OldRole: Sendable, Hashable {
    /// The model a role runs on.
    enum Model: String, Sendable, Hashable, CaseIterable, Codable {
        case sameAsMain = "same-as-main"
        case opus, sonnet, haiku
    }

    /// What a role may do to files.
    enum Access: String, Sendable, Hashable, CaseIterable, Codable {
        case readOnly = "read-only"
        case canEdit = "can-edit"
    }

    /// When the main agent should call the role.
    var callItFor: String
    var instructions: String
    var model = Model.sameAsMain
    var access = Access.readOnly
}

/// A command run when a role finishes.
struct OldRoleDone: Sendable, Hashable {
    /// The id of the role line.
    var role: String
    var command: String
    var timeLimit = OldFlowLine.defaultTimeLimit
}

/// A shell command with a time limit.
struct OldCommand: Sendable, Hashable {
    var command: String
    var timeLimit = OldFlowLine.defaultTimeLimit
}

/// What a check does: run a command or remind the agent of something.
enum OldCheckAction: Sendable, Hashable {
    case command(String)
    case reminder(String)
}

/// A command or reminder around tool calls.
struct OldToolCheck: Sendable, Hashable {
    /// When the check runs relative to the tool call.
    enum Timing: String, Sendable, Hashable, CaseIterable, Codable {
        case before, after
        case afterFailure = "after-failure"
    }

    var timing: Timing
    /// The tools it applies to as the user wrote them, in the agent's names (``FlowDialect/fileEditTools``, or
    /// ``FlowDialect/shellTool`` and a pattern); empty for every tool.
    var tools: String
    var action: OldCheckAction
    var timeLimit = OldFlowLine.defaultTimeLimit
    /// ``OldBlocking/once`` lets a failing command through when the agent saw each line of its output before; kept
    /// for a reminder too, which stops nothing, so a switch back to a command keeps it.
    var blocking = OldBlocking.always
}

/// A check before the agent finishes a reply.
struct OldFinishCheck: Sendable, Hashable {
    /// When the check applies.
    enum Condition: String, Sendable, Hashable, CaseIterable, Codable {
        case always
        /// Only when the reply changed files.
        case filesChanged = "files-changed"
    }

    /// What the check does.
    enum Action: Sendable, Hashable {
        case command(String)
        /// Hands the work to the role with id `role`, asking it `message`.
        case handTo(role: String, message: String)
        case reminder(String)
    }

    var condition = Condition.always
    var action: Action
    var timeLimit = OldFlowLine.defaultTimeLimit
    /// As ``OldToolCheck/blocking``; only a command stops the agent.
    var blocking = OldBlocking.always
}

/// How often a check's failing command stops the agent.
enum OldBlocking: String, Sendable, Hashable, CaseIterable, Codable {
    /// Each time it fails.
    case always
    /// Once: a failure whose every output line this line already showed the agent in its session lets it through, as
    /// the agent knows those objections and chose to go on.
    case once
}

/// A hook of the agent kept as written; the agent's adapter reads its event, matcher and handler.
struct OldRawHook: Sendable, Hashable {
    /// The hook event in the agent's words, such as `PreToolUse`.
    var event: String
    /// The event's matcher, empty for none.
    var matcher = ""
    /// The hook handler as a JSON object, such as `{"type": "command", "command": "…"}`.
    var handler: String
}
