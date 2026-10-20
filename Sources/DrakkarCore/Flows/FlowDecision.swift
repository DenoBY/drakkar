import Foundation

/// What a flow check tells Claude Code, turned into the hook's JSON output for the event it ran on.
///
/// Output shapes, checked against https://code.claude.com/docs/en/hooks (Claude Code 2.1.301):
///
/// - `Stop`, `SubagentStop`: `{"decision": "block", "reason": …}` keeps claude going with the reason;
///   context goes to `hookSpecificOutput.additionalContext`, which also continues the conversation.
///   Neither is sent when `stop_hook_active` is true, so a check holds claude at most once.
/// - `PreToolUse`: `hookSpecificOutput.permissionDecision: "deny"` with `permissionDecisionReason`
///   (the top-level `decision` is deprecated there).
/// - `PostToolUse`, `PostToolUseFailure`: `{"decision": "block", "reason": …}`.
/// - `UserPromptSubmit`: only `hookSpecificOutput.additionalContext`; Drakkar never blocks the
///   user's own prompt, so a block becomes context.
package enum FlowDecision: Sendable, Hashable {
    /// Nothing to say: the check passed or did not apply.
    case proceed
    /// Stop claude, deny the tool call or hold the finish, with the reason claude reads.
    case block(reason: String)
    /// Text added to claude's context.
    case context(String)

    /// Returns the hook's JSON output for the event of `input`.
    ///
    /// - Parameter input: The hook input the decision answers.
    /// - Returns: The reply body, `nil` for an empty reply that changes nothing.
    package func output(for input: FlowHookInput) -> Data? {
        let name = input.event.rawName
        switch (self, input.event) {
        case (.proceed, _):
            return nil
        case (.block, .stop), (.block, .subagentStop), (.context, .stop), (.context, .subagentStop):
            guard !input.stopHookActive else { return nil }
            if case .block(let reason) = self {
                return Self.encode(["decision": "block", "reason": reason])
            }
            return context(event: name)
        case (.block(let reason), .preToolUse):
            return Self.encode([
                "hookSpecificOutput": [
                    "hookEventName": name,
                    "permissionDecision": "deny",
                    "permissionDecisionReason": reason,
                ]
            ])
        case (.block(let reason), .postToolUse), (.block(let reason), .postToolUseFailure):
            return Self.encode(["decision": "block", "reason": reason])
        case (_, .userPromptSubmit), (.context, .preToolUse), (.context, .postToolUse),
            (.context, .postToolUseFailure):
            return context(event: name)
        default:
            return nil
        }
    }

    /// `hookSpecificOutput.additionalContext` with the text of a block or a context.
    private func context(event: String) -> Data? {
        let text: String
        switch self {
        case .proceed: return nil
        case .block(let reason): text = reason
        case .context(let context): text = context
        }
        return Self.encode(["hookSpecificOutput": ["hookEventName": event, "additionalContext": text]])
    }

    private static func encode(_ object: [String: Any]) -> Data? {
        // Only strings in dictionaries: serialization cannot fail.
        try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}

// MARK: - Checks

/// How a flow check's command ended.
package enum FlowCommandResult: Sendable, Hashable {
    /// The command exited; `output` is the tail of its stdout and stderr.
    case finished(status: Int32, output: String)
    /// The command ran past its line's time limit and was stopped.
    case timedOut(after: Duration)
    /// The command could not be started.
    case notStarted(reason: String)

    /// The most output a decision carries; claude needs the end of a test run, not all of it.
    package static let outputLimit = 8 * 1024

    /// The last ``outputLimit`` bytes of `stdout` followed by `stderr`, as text.
    ///
    /// A cut never starts in the middle of a UTF-8 character.
    package static func tail(stdout: Data, stderr: Data, limit: Int = outputLimit) -> String {
        var data = stdout
        if !stdout.isEmpty, !stderr.isEmpty, stdout.last != UInt8(ascii: "\n") {
            data.append(UInt8(ascii: "\n"))
        }
        data.append(stderr)
        var tail = data.suffix(limit)
        // Continuation bytes are 10xxxxxx: drop them until a character starts.
        while let first = tail.first, first & 0xC0 == 0x80 {
            tail = tail.dropFirst()
        }
        // swiftlint:disable:next optional_data_string_conversion
        let text = String(decoding: tail, as: UTF8.self)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension FlowDecision {
    /// The decision of a check command: passes on status 0, blocks with what went wrong otherwise.
    ///
    /// The reason names the line by its title and leaves the command out: a script of many lines
    /// would bury the output that tells what to fix.
    ///
    /// - Parameters:
    ///   - title: The line's title, so claude can tell checks apart.
    ///   - result: How the command ended.
    /// - Returns: `.proceed` or `.block`.
    package static func check(title: String, result: FlowCommandResult) -> FlowDecision {
        let name = "Drakkar check \u{201C}\(title)\u{201D}"
        switch result {
        case .finished(0, _):
            return .proceed
        case .finished(let status, let output):
            let head = "\(name) failed (exit status \(status))."
            return .block(reason: output.isEmpty ? head : "\(head)\n\n\(output)")
        case .timedOut(let limit):
            return .block(reason: "\(name) timed out after \(seconds(limit)) s.")
        case .notStarted(let reason):
            return .block(reason: "\(name) could not run: \(reason)")
        }
    }

    /// The context a command run on each message adds: its output, and how it ended when that was
    /// not a clean exit; like a check, it names the line by its title and leaves the command out.
    ///
    /// - Returns: `.context`, or `.proceed` when a clean run printed nothing.
    package static func messageOutput(title: String, result: FlowCommandResult) -> FlowDecision {
        let name = "Drakkar flow line \u{201C}\(title)\u{201D}"
        switch result {
        case .finished(0, let output):
            return output.isEmpty ? .proceed : .context("Output of \(name):\n\(output)")
        case .finished(let status, let output):
            let note = "Output of \(name) (exit status \(status))"
            return .context(output.isEmpty ? "\(note)." : "\(note):\n\(output)")
        case .timedOut(let limit):
            return .context("\(name) timed out after \(seconds(limit)) s.")
        case .notStarted(let reason):
            return .context("\(name) could not run: \(reason)")
        }
    }

    /// Holds the finish and asks claude to hand the reply's changes to the role `role`.
    ///
    /// - Parameters:
    ///   - role: The role line's id; its subagent is `<plugin>:<role>`.
    ///   - message: What to ask the role, empty for nothing more.
    ///   - plugin: The plugin the role is in: `drakkar`, or the flow's slug in an exported plugin.
    /// - Returns: A block with the request to run the role.
    package static func handTo(role: String, message: String, plugin: String = "drakkar") -> FlowDecision {
        let base = "Run the \(plugin):\(role) subagent on the changes in this reply, fix what it finds, then finish."
        let ask = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return .block(reason: ask.isEmpty ? base : "\(base) Ask it: \(ask)")
    }

    private static func seconds(_ duration: Duration) -> Int64 {
        duration.components.seconds
    }
}
