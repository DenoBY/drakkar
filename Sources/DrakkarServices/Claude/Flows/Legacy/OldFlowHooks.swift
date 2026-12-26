import DrakkarModel
import Foundation

/// The checks and commands of the old flow format as folders of Claude Code's own hooks.
///
/// Drakkar's checks failed on any exit code and the agent got what they printed, so each comes with `run.sh`, which
/// answers Claude Code as that check did; the command itself is the file next to it, as the user wrote it.
enum OldFlowHooks {
    /// The `hook.json` of a line and the files next to it.
    struct Hook {
        var text: String
        var files: [FlowLineFile] = []
    }

    /// The hooks of `line` in the folder `name`; `nil` for a line that is no hook.
    ///
    /// | old line | event | a failure |
    /// |---|---|---|
    /// | tool-check | `PreToolUse`, `PostToolUse`, `PostToolUseFailure` | exit 2, a timeout too |
    /// | message-command | `UserPromptSubmit` | exit 0: 2 would erase the user's prompt |
    /// | finish-check, role-done | `Stop`, `SubagentStop` | exit 2 once a reply: red tests would hold the agent without end |
    /// | a reminder | the same events | `additionalContext`, once a reply before finishing |
    /// | raw-hook | its own | as written |
    static func hook(of line: OldFlowLine, named name: String) -> Hook? {
        switch line.kind {
        case .messageCommand(let command):
            return check(command.command, .message, of: line, at: .prompt, named: name)
        case .roleDone(let done):
            return check(
                done.command,
                .finish,
                of: line,
                at: .roleDone,
                filters: [.init(matcher: "^\(FlowPluginLayout.pluginName):\(done.role)$")],
                named: name
            )
        case .toolCheck(let check):
            return hook(of: check, of: line, named: name)
        case .finishCheck(let check):
            switch check.action {
            case .command(let command):
                return Self.check(command, .finish, of: line, at: .beforeFinish, named: name)
            case .reminder(let text):
                return finishReminder(text, named: name)
            case .handTo(let role, let message):
                let subagent = "\(FlowPluginLayout.pluginName):\(role)"
                return finishReminder("Hand the work to the \(subagent) subagent: \(message)", named: name)
            }
        case .rawHook(let hook):
            let handler = (try? JSONDecoder().decode(JSONValue.self, from: Data(hook.handler.utf8))) ?? .null
            let filter = ClaudeToolFilters.Filter(matcher: hook.matcher.isEmpty ? nil : hook.matcher)
            return Hook(text: hooks(at: hook.event, [group(filter, handler)]))
        case .rule, .ruleWhenFits, .skill, .role, .plugin:
            return nil
        }
    }

    private static func hook(of check: OldToolCheck, of line: OldFlowLine, named name: String) -> Hook {
        let filters = ClaudeToolFilters.filters(check.tools)
        let moment = check.timing.moment
        switch check.action {
        case .command(let command):
            let mode: Mode = check.timing == .before ? .before : .after
            return Self.check(
                command,
                mode,
                of: line,
                at: moment,
                filters: filters,
                named: name
            )
        case .reminder(let text):
            let handler: JSONValue = [
                "type": "command", "command": .string(#"cat "\#(folder(name))/\#(reminderFile)""#),
            ]
            return Hook(
                text: hooks(at: event(of: moment), filters.map { group($0, handler) }),
                files: [reminder(text, at: moment)]
            )
        }
    }

    /// Returns the hook event of `moment`.
    private static func event(of moment: OldCheckMoment) -> String {
        let event: ClaudeHookEvent.Name =
            switch moment {
            case .beforeTool: .preToolUse
            case .afterTool: .postToolUse
            case .afterToolFailure: .postToolUseFailure
            case .prompt: .userPromptSubmit
            case .beforeFinish: .stop
            case .roleDone: .subagentStop
            }
        return event.rawName
    }

    // MARK: - hook.json

    private static let runFile = "run.sh"
    private static let reminderFile = "reminder.json"

    private static func folder(_ name: String) -> String {
        ClaudeFlowDialect().hookFolder(name)
    }

    private static func check(
        _ command: String,
        _ mode: Mode,
        of line: OldFlowLine,
        at moment: OldCheckMoment,
        filters: [ClaudeToolFilters.Filter] = [.init()],
        named name: String
    ) -> Hook {
        var handler: [String: JSONValue] = [
            "type": "command", "command": .string(#"sh "\#(folder(name))/\#(runFile)""#),
            "timeout": .number(Double(line.timeLimit.components.seconds)),
        ]
        if mode == .before || mode == .after { handler["onFailure"] = "block" }
        let script = FlowLineFile(path: fileName(of: command), data: Data((command + "\n").utf8))
        let run = FlowLineFile(path: runFile, data: Data(runScript(mode, script, title: line.title).utf8))
        return Hook(
            text: hooks(at: event(of: moment), filters.map { group($0, .object(handler)) }),
            files: [script, run]
        )
    }

    private static func group(_ filter: ClaudeToolFilters.Filter, _ handler: JSONValue) -> JSONValue {
        var handler = handler
        if let rule = filter.rule, var fields = handler.objectValue {
            fields["if"] = .string(rule)
            handler = .object(fields)
        }
        var group: [String: JSONValue] = ["hooks": .array([handler])]
        if let matcher = filter.matcher { group["matcher"] = .string(matcher) }
        return .object(group)
    }

    private static func hooks(at event: String, _ groups: [JSONValue]) -> String {
        json(["hooks": .object([event: .array(groups)])])
    }

    private static func json(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // Plain values: encoding cannot fail.
        return (String(bytes: (try? encoder.encode(value)) ?? Data(), encoding: .utf8) ?? "{}") + "\n"
    }

    // MARK: - Files

    /// The name of the file of `command`, by the program its `#!` names; a command without one is a script of `sh`.
    private static func fileName(of command: String) -> String {
        guard command.hasPrefix("#!") else { return "check.sh" }
        let line = command.prefix { !$0.isNewline }
        let endings = [("python", ".py"), ("node", ".js"), ("ruby", ".rb"), ("perl", ".pl"), ("sh", ".sh")]
        return "check" + (endings.first { line.contains($0.0) }?.1 ?? "")
    }

    private static func reminder(_ text: String, at moment: OldCheckMoment) -> FlowLineFile {
        let output: JSONValue = [
            "hookSpecificOutput": [
                "hookEventName": .string(event(of: moment)), "additionalContext": .string(text),
            ]
        ]
        return FlowLineFile(path: reminderFile, data: Data(json(output).utf8))
    }

    private static func finishReminder(_ text: String, named name: String) -> Hook {
        let handler: JSONValue = ["type": "command", "command": .string(#"sh "\#(folder(name))/\#(runFile)""#)]
        let run = #"""
            #!/bin/sh
            # Reminds the agent as it wants to finish, once a reply.
            input=$(cat)
            printf '%s' "$input" | \#(wasHeld) && exit 0
            cat "$(dirname "$0")/\#(reminderFile)"

            """#
        return Hook(
            text: hooks(at: event(of: .beforeFinish), [group(.init(), handler)]),
            files: [reminder(text, at: .beforeFinish), FlowLineFile(path: runFile, data: Data(run.utf8))]
        )
    }

    /// Whether the hook's JSON says that a hook held the agent already.
    private static let wasHeld =
        #"LC_ALL=C grep -qE '"stop_hook_active"[[:space:]]*:[[:space:]]*true'"#

    /// How `run.sh` answers Claude Code.
    private enum Mode {
        /// A failure denies the tool call.
        case before
        /// A failure goes to the agent with the call's result; the check gets the edited file in `$FILE`.
        case after
        /// A failure sends the agent back to work, once a reply.
        case finish
        /// The output is context for the agent, whatever the check's status.
        case message

        var intro: String {
            switch self {
            case .before: "any failure denies the tool call, and the agent sees the output"
            case .after: "$FILE is the edited file; on a failure the agent sees the output"
            case .finish: "a failure sends the agent back to work with the output, once a reply"
            case .message: "the output goes to the agent with the message; exit 2 would erase the message"
            }
        }
    }

    /// `run.sh` of a check: runs `script` where the session started and answers by exit code, as `mode` says.
    ///
    /// The input and output are files, not pipes: a server the check leaves running would hold a pipe open until the
    /// hook's time limit.
    private static func runScript(_ mode: Mode, _ script: FlowLineFile, title: String) -> String {
        let name = ShellQuote.quoted("\(mode == .message ? "Flow line" : "Check") \u{201C}\(title)\u{201D}")
        let command = script.executable ? #""$here/\#(script.path)""# : #"sh "$here/\#(script.path)""#
        let noFolder =
            mode == .message ? "exit 0" : #"{ echo "The check could not run: no temporary folder." >&2; exit 2; }"#
        return #"""
            #!/bin/sh
            # Runs \#(script.path): \#(mode.intro).
            here=$(cd "$(dirname "$0")" && pwd)
            files=$(mktemp -d "${TMPDIR:-/tmp}/flow-check.XXXXXX") || \#(noFolder)
            trap 'rm -rf "$files"' EXIT
            trap 'exit 1' HUP INT TERM
            cat >"$files/in"
            \#(preparation(mode))unset \#(DrakkarEnvironment.token)
            cd "${CLAUDE_PROJECT_DIR:-.}" 2>/dev/null
            \#(command) <"$files/in" >"$files/out" 2>&1
            status=$?
            shown=$(tail -c 8192 "$files/out")
            if [ "$(wc -c <"$files/out")" -gt 8192 ]; then
                # The cut may fall inside a line or a character: go on from the next line.
                rest=$(printf '%s\n' "$shown" | tail -n +2)
                shown=${rest:-$shown}
            fi
            name=\#(name)
            \#(answer(mode))
            """#
    }

    private static func preparation(_ mode: Mode) -> String {
        switch mode {
        case .before, .message:
            ""
        case .finish:
            #"\#(wasHeld) "$files/in" && exit 0"# + "\n"
        case .after:
            #"""
            # The file of the call itself, not one its response names.
            FILE=$(LC_ALL=C sed 's/"tool_response".*//' "$files/in" |
                LC_ALL=C grep -oE '"file_path"[[:space:]]*:[[:space:]]*"([^"\\]|\\.)*"' | head -n 1 |
                LC_ALL=C sed -E 's/^"file_path"[[:space:]]*:[[:space:]]*"//; s/"$//; s/\\(["\\/])/\1/g')
            export FILE

            """#
        }
    }

    private static func answer(_ mode: Mode) -> String {
        guard mode == .message else {
            return #"""
                [ "$status" -eq 0 ] && exit 0
                printf '%s failed (exit status %s).\n' "$name" "$status" >&2
                [ -z "$shown" ] || printf '\n%s\n' "$shown" >&2
                exit 2

                """#
        }
        return #"""
            [ "$status" -eq 0 ] || name="$name (exit status $status)"
            if [ -n "$shown" ]; then
                printf 'Output of %s:\n%s\n' "$name" "$shown"
            elif [ "$status" -ne 0 ]; then
                printf 'Output of %s.\n' "$name"
            fi
            exit 0

            """#
    }
}
