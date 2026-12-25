#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The hooks of a flow's Claude Code plugin: Claude Code runs every check itself, Drakkar takes no part.
///
/// Layout inside the plugin, which a built and an exported one share:
///
///     hooks/hooks.json       one `command` hook per enabled line that runs at a hook event
///     scripts/check.sh       runs a line's command and answers as its moment needs (``checkScript``)
///     checks/<line>          the command as the user wrote it, executable when it starts with `#!`
///     checks/<line>.name     what the agent reads the check is called
///     checks/<line>.json     the output of a reminder
///
/// No text of the user's goes into a hook's command line. Which event and filter each kind gets:
///
/// - on each message → `UserPromptSubmit`;
/// - around tools → `PreToolUse` / `PostToolUse` / `PostToolUseFailure`; plain tool names become one `matcher`
///   (`Edit, Write` → `Edit|Write`), a tool with a pattern (`Bash: git commit*`) its own hook with `matcher: Bash` and
///   `if: Bash(git commit *)`, as `if` holds exactly one rule;
/// - before finishing → `Stop`;
/// - when a role finishes → `SubagentStop` with `matcher: ^<plugin>:<role>$` (it matches `agent_type`);
/// - other hooks → their event, matcher and handler as written.
///
/// `onFailure: "block"` makes a check around tools that ran out of time stop the agent as a failing one does. Claude
/// Code has no such answer for `Stop` and `SubagentStop`, and at `UserPromptSubmit` it would erase the user's prompt.
package struct ClaudeFlowHooks: Sendable {
    /// The name of the plugin the hooks are in, which its subagents carry.
    private let plugin: String
    /// What the plugin's flow, checks and messages go by in what the agent reads.
    private let maker: String
    /// The variables no command of a line sees.
    private let hiddenVariables: [String]

    /// The hooks of the plugin Drakkar builds for its own agents.
    package static let built = ClaudeFlowHooks(
        plugin: ClaudeFlowPlugin.pluginName,
        maker: "Drakkar ",
        hiddenVariables: [DrakkarEnvironment.token]
    )

    /// The hooks of a plugin that works without Drakkar and names neither it nor its variables.
    package static func exported(as plugin: String) -> ClaudeFlowHooks {
        ClaudeFlowHooks(plugin: plugin, maker: "", hiddenVariables: [])
    }

    /// Returns the hook files of `flow`.
    ///
    /// - Parameters:
    ///   - flow: The flow, with the lines that may not run already disabled.
    ///   - extra: Matcher groups of other hooks, by event, which come first.
    ///   - log: Where a hook left out is told.
    /// - Returns: The files by path inside the plugin; none when no line needs a hook.
    package func files(
        of flow: Flow,
        extra: [String: [JSONValue]] = [:],
        log: DrakkarLog? = nil
    ) -> [String: ClaudeFlowPlugin.PluginFile] {
        var events = extra
        var files: [String: ClaudeFlowPlugin.PluginFile] = [:]
        for line in flow.lines where line.enabled {
            for (event, group) in groups(for: line, log: log) {
                events[event, default: []].append(group)
            }
            files.merge(checkFiles(of: line)) { _, new in new }
        }
        guard !events.isEmpty else { return [:] }
        if !files.isEmpty { files["scripts/check.sh"] = Self.text(checkScript) }
        let hooks = JSONValue.object([
            "description": .string("Checks of the \(maker)flow \u{201C}\(flow.name)\u{201D}."),
            "hooks": .object(events.mapValues { .array($0) }),
        ])
        files["hooks/hooks.json"] = Self.text(Self.json(hooks, pretty: true))
        return files
    }

    /// Returns the hook event of `moment`.
    package static func event(of moment: FlowCheckMoment) -> ClaudeHookEvent.Name {
        switch moment {
        case .beforeTool: .preToolUse
        case .afterTool: .postToolUse
        case .afterToolFailure: .postToolUseFailure
        case .prompt: .userPromptSubmit
        case .beforeFinish: .stop
        case .roleDone: .subagentStop
        }
    }

    // MARK: - Hooks

    /// What `scripts/check.sh` does with a line, its first argument.
    private enum Mode: String {
        /// A failure denies the tool call.
        case before
        /// A failure goes to the agent with the call's result; the command gets the edited file in `$FILE`.
        case after
        /// A failure sends the agent back to work, once per reply.
        case finish
        /// The output is context for the agent, whatever the command's status.
        case message
        /// Prints a reminder.
        case say
        /// Prints a reminder, once per reply.
        case sayAtFinish = "say-at-finish"
    }

    /// The matcher groups of one line, by event.
    private func groups(for line: FlowLine, log: DrakkarLog?) -> [(String, JSONValue)] {
        switch line.kind {
        case .messageCommand:
            return [group(at: .prompt, handler(.message, line))]
        case .toolCheck(let check):
            return ClaudeToolFilters.filters(check.tools).map { filter in
                var hook = toolHandler(check, line)
                if let rule = filter.rule { hook["if"] = .string(rule) }
                return group(at: check.timing.moment, hook, matcher: filter.matcher)
            }
        case .finishCheck(let check):
            switch check.action {
            case .command: return [group(at: .beforeFinish, handler(.finish, line))]
            case .reminder: return [group(at: .beforeFinish, handler(.sayAtFinish, line))]
            case .handTo: return []
            }
        case .roleDone(let done):
            return [group(at: .roleDone, handler(.finish, line), matcher: "^\(plugin):\(done.role)$")]
        case .rawHook(let hook):
            return rawGroup(hook, log: log).map { [(hook.event, $0)] } ?? []
        case .rule, .ruleWhenFits, .skill, .role, .plugin:
            return []
        }
    }

    private func toolHandler(_ check: FlowToolCheck, _ line: FlowLine) -> [String: JSONValue] {
        guard case .command = check.action else { return handler(.say, line) }
        var hook = handler(check.timing == .before ? .before : .after, line)
        hook["onFailure"] = "block"
        return hook
    }

    private func group(
        at moment: FlowCheckMoment,
        _ handler: [String: JSONValue],
        matcher: String? = nil
    ) -> (String, JSONValue) {
        var group: [String: JSONValue] = ["hooks": .array([.object(handler)])]
        if let matcher { group["matcher"] = .string(matcher) }
        return (Self.event(of: moment).rawName, .object(group))
    }

    private func handler(_ mode: Mode, _ line: FlowLine) -> [String: JSONValue] {
        let limit = line.timeLimit ?? FlowLine.defaultTimeLimit
        return [
            "type": "command",
            "command": .string(#"sh "${CLAUDE_PLUGIN_ROOT}/scripts/check.sh" \#(mode.rawValue) \#(line.id)"#),
            "timeout": .number(Double(limit.components.seconds)),
        ]
    }

    /// An other hook's matcher group as written; `nil` when its handler is not a JSON object.
    private func rawGroup(_ hook: FlowRawHook, log: DrakkarLog?) -> JSONValue? {
        guard let handler = try? JSONDecoder().decode(JSONValue.self, from: Data(hook.handler.utf8)),
            case .object = handler
        else {
            log?.error("A flow hook's handler is not a JSON object; the hook is left out")
            return nil
        }
        var group: [String: JSONValue] = ["hooks": .array([handler])]
        if !hook.matcher.isEmpty { group["matcher"] = .string(hook.matcher) }
        return .object(group)
    }

    // MARK: - Files

    private func checkFiles(of line: FlowLine) -> [String: ClaudeFlowPlugin.PluginFile] {
        switch line.kind {
        case .messageCommand(let message):
            return commandFiles(message.command, line, name: "\(maker)flow line")
        case .roleDone(let done):
            return commandFiles(done.command, line, name: "\(maker)check")
        case .toolCheck(let check):
            switch check.action {
            case .command(let command): return commandFiles(command, line, name: "\(maker)check")
            case .reminder(let text): return reminderFiles(text, line, at: check.timing.moment)
            }
        case .finishCheck(let check):
            switch check.action {
            case .command(let command): return commandFiles(command, line, name: "\(maker)check")
            case .reminder(let text): return reminderFiles(text, line, at: .beforeFinish)
            case .handTo: return [:]
            }
        case .rule, .ruleWhenFits, .skill, .role, .rawHook, .plugin:
            return [:]
        }
    }

    private func commandFiles(
        _ command: String,
        _ line: FlowLine,
        name: String
    ) -> [String: ClaudeFlowPlugin.PluginFile] {
        [
            "checks/\(line.id)": ClaudeFlowPlugin.PluginFile(
                data: Data((command + "\n").utf8),
                executable: command.hasPrefix("#!")
            ),
            "checks/\(line.id).name": Self.text("\(name) \u{201C}\(line.title)\u{201D}"),
        ]
    }

    private func reminderFiles(
        _ text: String,
        _ line: FlowLine,
        at moment: FlowCheckMoment
    ) -> [String: ClaudeFlowPlugin.PluginFile] {
        let output = JSONValue.object([
            "hookSpecificOutput": [
                "hookEventName": .string(Self.event(of: moment).rawName), "additionalContext": .string(text),
            ]
        ])
        return ["checks/\(line.id).json": Self.text(Self.json(output, pretty: false))]
    }

    private static func text(_ text: String) -> ClaudeFlowPlugin.PluginFile {
        ClaudeFlowPlugin.PluginFile(data: Data(text.utf8))
    }

    private static func json(_ value: JSONValue, pretty: Bool) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if pretty { encoder.outputFormatting.insert(.prettyPrinted) }
        // Strings, numbers, arrays and objects only: encoding cannot fail.
        return (String(bytes: (try? encoder.encode(value)) ?? Data(), encoding: .utf8) ?? "{}") + "\n"
    }

    /// `sh check.sh <mode> <line>`, the hook's JSON on stdin: runs the line's command where the session started and
    /// answers Claude Code by exit code.
    ///
    /// Only 2 stops the agent, with what stderr says, so any failure of the command becomes 2 but on a message, where 2
    /// would erase the user's prompt. A check before finishing lets go once a hook held the agent
    /// (`stop_hook_active`), or red tests would hold it without end.
    ///
    /// A command that starts with `#!` is a program and runs by that line: `sh` would read a Python script as shell and
    /// exit 2, which denies every edit. The input and output are files, not pipes: a server the command leaves running
    /// would hold a pipe open until the hook's time limit.
    private var checkScript: String {
        let hidden = hiddenVariables.isEmpty ? "" : "unset \(hiddenVariables.joined(separator: " "))\n"
        return #"""
            #!/bin/sh
            # Runs a check of this plugin: sh check.sh before|after|finish|message|say|say-at-finish <line>
            mode=$1
            check=$(cd "$(dirname "$0")/../checks" && pwd)/$2
            files=$(mktemp -d "${TMPDIR:-/tmp}/flow-check.XXXXXX") || {
                [ "$mode" = message ] && exit 0
                echo "The check $2 could not run: no temporary folder." >&2
                exit 2
            }
            trap 'rm -rf "$files"' EXIT
            trap 'exit 1' HUP INT TERM
            cat >"$files/in"
            case $mode in
            finish | say-at-finish)
                LC_ALL=C grep -qE '"stop_hook_active"[[:space:]]*:[[:space:]]*true' "$files/in" && exit 0
                ;;
            esac
            case $mode in
            say*)
                cat "$check.json"
                exit
                ;;
            after)
                # The file of the call itself, not one its response names.
                FILE=$(LC_ALL=C sed 's/"tool_response".*//' "$files/in" |
                    LC_ALL=C grep -oE '"file_path"[[:space:]]*:[[:space:]]*"([^"\\]|\\.)*"' | head -n 1 |
                    LC_ALL=C sed -E 's/^"file_path"[[:space:]]*:[[:space:]]*"//; s/"$//; s/\\(["\\/])/\1/g')
                export FILE
                ;;
            esac
            \#(hidden)cd "${CLAUDE_PROJECT_DIR:-.}" 2>/dev/null
            case $(head -c 2 "$check") in
            '#!') "$check" <"$files/in" >"$files/out" 2>&1 ;;
            *) sh "$check" <"$files/in" >"$files/out" 2>&1 ;;
            esac
            status=$?
            shown=$(tail -c 8192 "$files/out")
            if [ "$(wc -c <"$files/out")" -gt 8192 ]; then
                # The cut may fall inside a line or a character: go on from the next line.
                rest=$(printf '%s\n' "$shown" | tail -n +2)
                shown=${rest:-$shown}
            fi
            name=$(cat "$check.name")
            if [ "$mode" = message ]; then
                [ "$status" -eq 0 ] || name="$name (exit status $status)"
                if [ -n "$shown" ]; then
                    printf 'Output of %s:\n%s\n' "$name" "$shown"
                elif [ "$status" -ne 0 ]; then
                    printf 'Output of %s.\n' "$name"
                fi
                exit 0
            fi
            [ "$status" -eq 0 ] && exit 0
            printf '%s failed (exit status %s).\n' "$name" "$status" >&2
            [ -z "$shown" ] || printf '\n%s\n' "$shown" >&2
            exit 2

            """#
    }
}
