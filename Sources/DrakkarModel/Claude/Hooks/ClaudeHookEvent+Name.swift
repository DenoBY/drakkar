#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension ClaudeHookEvent {
    /// Hook event names Drakkar reacts to; the rest are kept by name.
    package enum Name: Sendable, Hashable {
        case sessionStart
        case sessionEnd
        case userPromptSubmit
        case preToolUse
        case postToolUse
        case postToolUseFailure
        case permissionRequest
        case notification
        case elicitation
        case elicitationResult
        case stop
        case stopFailure
        case subagentStart
        case subagentStop
        case other(String)

        private static let known: [String: Name] = [
            "SessionStart": .sessionStart,
            "SessionEnd": .sessionEnd,
            "UserPromptSubmit": .userPromptSubmit,
            "PreToolUse": .preToolUse,
            "PostToolUse": .postToolUse,
            "PostToolUseFailure": .postToolUseFailure,
            "PermissionRequest": .permissionRequest,
            "Notification": .notification,
            "Elicitation": .elicitation,
            "ElicitationResult": .elicitationResult,
            "Stop": .stop,
            "StopFailure": .stopFailure,
            "SubagentStart": .subagentStart,
            "SubagentStop": .subagentStop,
        ]

        /// The name from `hook_event_name`.
        package init(_ raw: String) {
            self = Self.known[raw] ?? .other(raw)
        }

        /// The name as `hook_event_name` and `hookSpecificOutput.hookEventName` spell it.
        package var rawName: String {
            if case .other(let raw) = self { return raw }
            return Self.known.first { $0.value == self }?.key ?? ""
        }
    }
}

/// A hook or status line input from Claude Code that Drakkar could not read.
package enum ClaudeHookEventError: Error, Sendable, Hashable {
    case invalidJSON
    case missingField(String)
    /// A field with a value Drakkar does not take, such as a session id that is not a UUID.
    case invalidField(String)
}
