import DrakkarCore
import Foundation

/// A flow as a standalone Claude Code plugin that works without Drakkar (⋯ › Export as Claude plugin…).
///
/// The plugin is named after the flow's slug, so its skills are `/<slug>:<skill>` and its roles
/// `<slug>:<role>`. Layout:
///
///     .claude-plugin/plugin.json
///     skills/<name>/SKILL.md, agents/<role>.md    as Drakkar builds them, skill folders whole
///     rules.md                                    Always rules, printed by a SessionStart hook
///     hooks/hooks.json                            plain `command` hooks
///     scripts/check.sh, scripts/changed.sh        the fixed scripts the hooks call
///     checks/<line>.sh                            each command as the user wrote it
///     checks/<line>.json                          the output of a reminder or a hand-to
///     README.md                                   what it holds, imported plugins it does not
///
/// User text never goes into a hook's command line: commands are files a fixed script runs with
/// `sh`, prepared JSON is printed with `cat`. Checks keep their events, matchers, `if` and time
/// limits; a failing command exits 2 with its output, which Claude Code shows claude, and a check on
/// changed files compares `git status --porcelain` and `git diff` with a snapshot taken when the
/// user's message came. Lines waiting for Allow come disabled and are left out, like all disabled
/// lines; imported plugins are listed in the README, not copied in, and so are roles its checks hand
/// work to that it does not hold.
///
/// A set exports as a plugin of its own: ``part(ofSet:in:)`` is the flow it is built from, named
/// after the set's id.
package enum FlowPluginExport {
    /// What an exported plugin says about itself: its `plugin.json` description and, in its README,
    /// what it was made from.
    package struct Label: Sendable, Hashable {
        /// The `description` of `plugin.json`.
        package var description: String
        /// What the plugin was made from, such as `the Drakkar flow “Default”`.
        package var origin: String

        package init(description: String, origin: String) {
            self.description = description
            self.origin = origin
        }

        /// The label of a whole flow.
        package static func flow(_ flow: Flow) -> Label {
            Label(
                description: "Rules, skills, roles and checks of the flow \u{201C}\(flow.name)\u{201D}.",
                origin: "the Drakkar flow \u{201C}\(flow.name)\u{201D}"
            )
        }

        /// The label of `set` of `flow`: the set's About, or its name without one.
        package static func set(_ set: FlowSet, of flow: Flow) -> Label {
            let about = set.about.trimmingCharacters(in: .whitespacesAndNewlines)
            return Label(
                description: about.isEmpty
                    ? "Rules, skills, roles and checks of the set \u{201C}\(set.name)\u{201D}." : about,
                origin: "the set \u{201C}\(set.name)\u{201D} of the Drakkar flow \u{201C}\(flow.name)\u{201D}"
            )
        }
    }

    /// The flow a set exports as: the lines of set `id` (``Flow/setOf(_:)``), out of any set, as their
    /// own switches say whether the set is on or off; named after the set, with its id as the slug.
    ///
    /// - Parameters:
    ///   - id: The set.
    ///   - flow: The flow, lines waiting for Allow already disabled.
    /// - Returns: The flow, `nil` when `flow` has no set `id`.
    package static func part(ofSet id: String, in flow: Flow) -> Flow? {
        guard let set = flow.set(id) else { return nil }
        let lines = flow.lines.filter { flow.setOf($0) == id }.map { line in
            var free = line
            free.set = nil
            return free
        }
        // A "when the role finishes" line of a role that is off still does nothing.
        return Flow(slug: id, name: set.name, lines: lines).runnable
    }

    /// Every file of the exported plugin, by path inside its folder: ``files(of:imported:label:)`` and
    /// the files of its skill folders, whole.
    ///
    /// - Parameters:
    ///   - flow: The flow, lines waiting for Allow already disabled; its slug names the plugin.
    ///   - imported: Imported plugins, to name the ones the flow loads.
    ///   - label: The plugin's description and origin; `nil` for those of the whole flow.
    /// - Returns: Relative paths and their bytes.
    package static func allFiles(
        of flow: Flow,
        imported: [ImportedFlowPlugin],
        label: Label? = nil
    ) -> [String: FlowPluginWriter.PluginFile] {
        let text = files(of: flow, imported: imported, label: label).mapValues {
            FlowPluginWriter.PluginFile(data: Data($0.utf8))
        }
        return text.merging(FlowPluginWriter.skillFiles(of: flow)) { text, _ in text }
    }

    /// The text files of the exported plugin, by path inside its folder.
    ///
    /// - Parameters:
    ///   - flow: The flow, lines waiting for Allow already disabled; its slug names the plugin.
    ///   - imported: Imported plugins, to name the ones the flow loads.
    ///   - label: The plugin's description and origin; `nil` for those of the whole flow.
    /// - Returns: Relative paths and their text.
    package static func files(of flow: Flow, imported: [ImportedFlowPlugin], label: Label? = nil) -> [String: String] {
        let label = label ?? .flow(flow)
        var files = FlowPluginWriter.files(of: flow, hooks: nil)
        files[".claude-plugin/plugin.json"] = manifest(of: flow, description: label.description)
        var events: [String: [[String: Any]]] = [:]
        var needsChecks = false
        var needsSnapshot = false
        if let rules = rules(of: flow) {
            files["rules.md"] = rules
            events["SessionStart", default: []].append(["hooks": [command(#"cat "${CLAUDE_PLUGIN_ROOT}/rules.md""#)]])
        }
        for line in flow.lines where line.enabled {
            for entry in entries(for: line, flow: flow) {
                events[entry.event, default: []].append(entry.group)
                switch entry.extra {
                case .run(let text):
                    files["checks/\(line.id).sh"] = text + "\n"
                    needsChecks = true
                case .say(let json):
                    files["checks/\(line.id).json"] = json + "\n"
                    needsChecks = true
                case .none:
                    break
                }
            }
            if case .finishCheck(let check) = line.kind, check.condition == .filesChanged {
                needsSnapshot = true
            }
        }
        if needsSnapshot {
            events["UserPromptSubmit", default: []].append([
                "hooks": [command(#"sh "${CLAUDE_PLUGIN_ROOT}/scripts/changed.sh" snapshot"#)]
            ])
            files["scripts/changed.sh"] = changedScript(slug: flow.slug)
        }
        if needsChecks {
            files["scripts/check.sh"] = checkScript
        }
        if !events.isEmpty {
            files["hooks/hooks.json"] = json([
                "description": "Checks of the flow \u{201C}\(flow.name)\u{201D}.", "hooks": events,
            ])
        }
        files["README.md"] = readme(of: flow, imported: imported, origin: label.origin, hasHooks: !events.isEmpty)
        return files
    }

    /// What a hook of a line needs besides hooks.json.
    private enum Extra {
        case none
        /// The command for `checks/<line>.sh`.
        case run(String)
        /// The JSON for `checks/<line>.json`.
        case say(String)
    }

    /// One matcher group of hooks.json with what it needs besides.
    private struct Entry {
        var event: String
        var group: [String: Any]
        var extra: Extra
    }

    private static func entries(for line: FlowLine, flow: Flow) -> [Entry] {
        switch line.kind {
        case .messageCommand(let run):
            return [
                Entry(event: "UserPromptSubmit", group: ["hooks": [check("context", line)]], extra: .run(run.command))
            ]
        case .roleDone(let done):
            let group: [String: Any] = ["matcher": "^\(flow.slug):\(done.role)$", "hooks": [check("block", line)]]
            return [Entry(event: "SubagentStop", group: group, extra: .run(done.command))]
        case .toolCheck(let tool):
            return toolEntries(tool, line: line)
        case .finishCheck(let finish):
            return [finishEntry(finish, line: line, flow: flow)]
        case .rawHook(let hook):
            guard let data = hook.handler.data(using: .utf8),
                let handler = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            else { return [] }
            var group: [String: Any] = ["hooks": [handler]]
            if !hook.matcher.isEmpty { group["matcher"] = hook.matcher }
            return [Entry(event: hook.event, group: group, extra: .none)]
        case .rule, .ruleWhenFits, .skill, .role, .plugin:
            return []
        }
    }

    private static func toolEntries(_ tool: FlowToolCheck, line: FlowLine) -> [Entry] {
        let event = toolEvent(tool.timing)
        let (mode, extra): (String, Extra) =
            switch tool.action {
            case .command(let text): ("block", .run(text))
            case .reminder(let text): ("say", .say(say(.context(text), event: event)))
            }
        return FlowHooks.toolFilters(tool.tools).map { filter in
            var hook = check(mode, line)
            if let rule = filter.rule { hook["if"] = rule }
            var group: [String: Any] = ["hooks": [hook]]
            if let matcher = filter.matcher { group["matcher"] = matcher }
            return Entry(event: event, group: group, extra: extra)
        }
    }

    private static func finishEntry(_ finish: FlowFinishCheck, line: FlowLine, flow: Flow) -> Entry {
        let changed = finish.condition == .filesChanged
        let (mode, extra): (String, Extra) =
            switch finish.action {
            case .command(let text):
                ("block", .run(text))
            case .handTo(let role, let message):
                ("say", .say(say(FlowDecision.handTo(role: role, message: message, plugin: flow.slug), event: "Stop")))
            case .reminder(let text):
                ("say", .say(say(.context(text), event: "Stop")))
            }
        return Entry(event: "Stop", group: ["hooks": [check(mode, line, changed: changed)]], extra: extra)
    }

    /// The hook that runs `check.sh` for `line`, with its time limit; a check on changed files gets
    /// 30 s more for `git status` and `git diff`.
    private static func check(_ mode: String, _ line: FlowLine, changed: Bool = false) -> [String: Any] {
        let seconds = line.timeLimit?.components.seconds ?? FlowLine.defaultTimeLimit.components.seconds
        var hook = command(
            #"sh "${CLAUDE_PLUGIN_ROOT}/scripts/check.sh" \#(mode) \#(line.id)\#(changed ? " changed" : "")"#
        )
        hook["timeout"] = seconds + (changed ? 30 : 0)
        return hook
    }

    private static func toolEvent(_ timing: FlowToolCheck.Timing) -> String {
        switch timing {
        case .before: "PreToolUse"
        case .after: "PostToolUse"
        case .afterFailure: "PostToolUseFailure"
        }
    }

    /// The hook output of `decision` on `event`, as Drakkar would answer it.
    private static func say(_ decision: FlowDecision, event: String) -> String {
        let output = decision.output(for: FlowHookInput(event: HookEvent.Name(event))) ?? Data()
        return String(bytes: output, encoding: .utf8) ?? ""
    }

    private static func command(_ line: String) -> [String: Any] {
        ["type": "command", "command": line]
    }

    /// The Always rules for a starting session, `nil` without any.
    static func rules(of flow: Flow) -> String? {
        let rules: [String] = flow.lines.compactMap { line in
            guard line.enabled, case .rule(let text) = line.kind else { return nil }
            let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return nil }
            let title = line.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return "## \(title.isEmpty ? line.id : title)\n\(body)"
        }
        guard !rules.isEmpty else { return nil }
        return (["Rules of the flow \"\(flow.name)\" for this project; follow them."] + rules)
            .joined(separator: "\n\n") + "\n"
    }

    private static func manifest(of flow: Flow, description: String) -> String {
        json(["name": flow.slug, "version": "1.0.0", "description": description])
    }

    private static func readme(
        of flow: Flow,
        imported: [ImportedFlowPlugin],
        origin: String,
        hasHooks: Bool
    ) -> String {
        var text = """
            # \(flow.name)

            A Claude Code plugin made from \(origin). It works without Drakkar:

                claude --plugin-dir <this folder>

            Skills are `/\(flow.slug):<skill>`, roles `\(flow.slug):<role>`.
            """
        if hasHooks {
            text += """


                Rules come from `rules.md` at the start of each session; checks are in `hooks/hooks.json`, \
                their commands in `checks/`. The checks need `sh` and, for “files changed”, `git`.
                """
        }
        let used = Set(
            flow.lines.compactMap { line -> String? in
                guard line.enabled, case .plugin(let name) = line.kind else { return nil }
                return name
            }
        )
        let plugins = used.sorted().map { slug in
            guard let plugin = imported.first(where: { $0.slug == slug }) else { return "- \(slug)" }
            return "- \(plugin.contents.name) — \(plugin.source.text(home: FlowPluginImporter.home))"
        }
        if !plugins.isEmpty {
            text += "\n\nThe flow also loads these plugins; they are not part of this one, install them yourself:\n\n"
            text += plugins.joined(separator: "\n")
        }
        let roles = rolesOutside(flow)
        if !roles.isEmpty {
            // The hand-off names `<slug>:<role>`, so only an agent of this plugin answers to it.
            text += "\n\nChecks hand work to these roles, which are not part of this plugin; add each yourself as "
            text += "`agents/<role>.md` in this folder, so it is `\(flow.slug):<role>`:\n\n"
            text += roles.map { "- \($0)" }.joined(separator: "\n")
        }
        return text + "\n"
    }

    /// The roles the enabled checks of `flow` hand work to that it holds no enabled role for, by name.
    private static func rolesOutside(_ flow: Flow) -> [String] {
        let held = Set(
            flow.lines.compactMap { line -> String? in
                guard line.enabled, case .role = line.kind else { return nil }
                return line.id
            }
        )
        let wanted = flow.lines.compactMap { line -> String? in
            guard line.enabled, case .finishCheck(let check) = line.kind, case .handTo(let role, _) = check.action
            else { return nil }
            return role
        }
        return Set(wanted).subtracting(held).sorted()
    }

    private static func json(_ object: [String: Any]) -> String {
        // Only strings, numbers, arrays and dictionaries: serialization cannot fail.
        let data =
            (try? JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )) ?? Data()
        return (String(bytes: data, encoding: .utf8) ?? "{}") + "\n"
    }

    // MARK: - Scripts

    /// Runs a check: `sh check.sh <mode> <line> [changed]`, the hook input on stdin.
    ///
    /// `block` runs `checks/<line>.sh`; a failure exits 2 with the output, which claude reads.
    /// `context` runs it and prints its output for claude's context. `say` prints `checks/<line>.json`.
    /// A Stop that a hook already held (`stop_hook_active`) is let go, so a check holds claude once.
    static let checkScript = #"""
        #!/bin/sh
        # Runs a check of this plugin: sh check.sh block|context|say <line> [changed]
        root="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
        mode="$1"
        line="$2"
        input=$(cat)
        case "$input" in
        *'"stop_hook_active":true'* | *'"stop_hook_active": true'*) exit 0 ;;
        esac
        if [ "$3" = changed ] && printf '%s' "$input" | sh "$root/scripts/changed.sh" same; then
            exit 0
        fi
        if [ "$mode" = say ]; then
            cat "$root/checks/$line.json"
            exit 0
        fi
        FILE=$(printf '%s' "$input" | sed -n 's/.*"file_path"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
        export FILE
        output=$(printf '%s' "$input" | sh "$root/checks/$line.sh" 2>&1)
        status=$?
        output=$(printf '%s' "$output" | tail -c 8192)
        if [ "$mode" = context ]; then
            [ -n "$output" ] && printf '%s\n' "$output"
            exit 0
        fi
        [ "$status" -eq 0 ] && exit 0
        printf 'Check %s failed with status %s.\n%s\n' "$line" "$status" "$output" >&2
        exit 2

        """#

    /// `sh changed.sh snapshot|same`, the hook input on stdin: keeps a hash of `git status
    /// --porcelain` and `git diff` per session in a temporary file, and says whether it is the same.
    static func changedScript(slug: String) -> String {
        #"""
        #!/bin/sh
        # Whether files changed in this reply: sh changed.sh snapshot|same, the hook input on stdin.
        input=$(cat)
        session=$(printf '%s' "$input" | sed -n 's/.*"session_id"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
        state="${TMPDIR:-/tmp}/\#(slug)-changed-$(printf '%s' "$session" | tr -c 'A-Za-z0-9-' '_')"
        now=$({ git status --porcelain; git diff; } 2>/dev/null | cksum)
        case "$1" in
        snapshot) printf '%s\n' "$now" >"$state" ;;
        same) [ -f "$state" ] && [ "$(cat "$state")" = "$now" ] ;;
        esac

        """#
    }
}
