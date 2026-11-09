import DrakkarModel
import Foundation
import os

/// The settings file passed to `claude --settings` that reports agent status to Drakkar.
///
/// The file holds the hooks and `worktree.baseRef: "head"`, so worktrees of subagents and
/// `--worktree` branch from the workspace HEAD instead of `origin/<default>`, and
/// `permissions.allow` for Drakkar's MCP tools: without it Claude Code refuses their calls in its
/// default permission mode, and the tools themselves never do anything destructive. `statusLine` is
/// Drakkar's proxy (``StatusLineScript``): it overrides the user's own, which it runs itself in the
/// Mine mode. Everything else stays with the user's `~/.claude/settings.json`, which Claude Code
/// merges with this file.
///
/// A clean start (``AgentLaunchProfile/clean(permissionMode:)``) has a file of its own that only reports
/// status: no reports of workspaces, no copies of subagents, no `worktree` and no rule for tools, so the user's own
/// settings decide those; the launcher allows Drakkar's tools on the command line.
package enum HookSettings {
    /// Name of the file in the Application Support folder.
    package static let fileName = "claude-hooks.json"
    /// Name of the file of a clean start in the Application Support folder.
    package static let cleanFileName = "claude-hooks-clean.json"

    /// Events sent over HTTP: everything `ClaudeHookEvent.agentStatus` reads, plus `SessionEnd` and
    /// `SubagentStop`, after which Drakkar removes a subagent's clean copy.
    ///
    /// `Notification` is left out on purpose: it arrives 6–60 s late and would undo newer events.
    package static let httpEvents = [
        "UserPromptSubmit",
        "PreToolUse",
        "PostToolUse",
        "PostToolUseFailure",
        "PermissionRequest",
        "Elicitation",
        "ElicitationResult",
        "Stop",
        "StopFailure",
        "SessionEnd",
        "SubagentStop",
    ]

    /// Seconds Claude Code waits for Drakkar before going on; the default of 600 would freeze an
    /// agent for ten minutes if Drakkar hung.
    static let timeoutSeconds = 5

    /// Seconds the `Stop` hook waits in the background for reports of the workspaces the agent created;
    /// by then Drakkar answers with none, and the reports wait for the next `Stop`.
    static let reportWaitSeconds = HookServerTiming.reportWaitSeconds

    /// The settings JSON for `endpoint`.
    ///
    /// Schema of `type: "http"` hooks, checked against https://code.claude.com/docs/en/hooks
    /// (Claude Code 2.1.296): `url`, `headers` whose values interpolate only the variables named
    /// in `allowedEnvVars`, `timeout` in seconds. The JSON input is the POST body; an empty 2xx
    /// reply changes nothing, and a failed request is a non-blocking error. `SessionStart`
    /// supports only `command` and `mcp_tool` hooks, so it posts the same body with `curl`.
    /// `WorktreeCreate` and `WorktreeRemove` run `WorktreeHooks` scripts: they work without Drakkar
    /// and its hook server, and a failed create would fail the subagent. `Stop` also runs
    /// ``reportsCommand`` with `asyncRewake` (Claude Code 2.1.310): in the background, and its exit
    /// status 2 wakes the agent with what it wrote to stderr.
    ///
    /// - Parameters:
    ///   - endpoint: The hook server.
    ///   - worktreeHooks: The scripts `WorktreeHooks.write(in:)` wrote; `nil` leaves Claude Code's
    ///     own worktrees.
    ///   - statusLine: The script `StatusLineScript.write(in:)` wrote; `nil` leaves the user's own line.
    /// - Returns: The JSON of the settings file.
    package static func json(
        for endpoint: HookEndpoint,
        worktreeHooks: WorktreeHooks.Paths? = nil,
        statusLine: URL? = nil
    ) -> Data {
        var hooks = statusHooks(for: endpoint)
        let http = Handler.http(url: endpoint.url.absoluteString, timeout: timeoutSeconds)
        hooks["Stop"] = [Matcher(hooks: [http, .reports(reportsCommand, timeout: reportWaitSeconds + 60)])]
        if let worktreeHooks {
            let create = Handler.command(
                WorktreeHooks.command(worktreeHooks.create),
                timeout: WorktreeHooks.createTimeout
            )
            let remove = Handler.command(
                WorktreeHooks.command(worktreeHooks.remove),
                timeout: WorktreeHooks.removeTimeout
            )
            hooks["WorktreeCreate"] = [Matcher(hooks: [create])]
            hooks["WorktreeRemove"] = [Matcher(hooks: [remove])]
        }

        return encoded(
            File(
                hooks: hooks,
                worktree: Worktree(baseRef: "head"),
                permissions: Permissions(allow: [MCPConfig.permission]),
                statusLine: statusLine.map { StatusLine(command: StatusLineScript.command($0)) }
            )
        )
    }

    /// The settings JSON of a clean start for `endpoint`: only the hooks that report its status.
    ///
    /// - Parameters:
    ///   - endpoint: The hook server.
    ///   - statusLine: The script `StatusLineScript.write(in:)` wrote; `nil` leaves the user's own line.
    /// - Returns: The JSON of the settings file.
    package static func cleanJSON(for endpoint: HookEndpoint, statusLine: URL? = nil) -> Data {
        encoded(
            File(
                hooks: statusHooks(for: endpoint),
                statusLine: statusLine.map { StatusLine(command: StatusLineScript.command($0)) }
            )
        )
    }

    /// The hooks that tell Drakkar what an agent does, which every start has.
    private static func statusHooks(for endpoint: HookEndpoint) -> [String: [Matcher]] {
        var hooks: [String: [Matcher]] = [:]
        let http = Handler.http(url: endpoint.url.absoluteString, timeout: timeoutSeconds)
        for event in httpEvents {
            hooks[event] = [Matcher(hooks: [http])]
        }
        // `SubagentStart` takes the same command: its reply adds context to the subagent, which
        // does not inherit the `SessionStart` context of its parent.
        let contextHook = [Matcher(hooks: [.command(sessionStartCommand, timeout: timeoutSeconds)])]
        hooks["SessionStart"] = contextHook
        hooks["SubagentStart"] = contextHook
        return hooks
    }

    private static func encoded(_ file: File) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // The value holds only strings and integers; encoding cannot fail.
        return (try? encoder.encode(file)) ?? Data()
    }

    /// Posts the hook input to `DRAKKAR_HOOK_URL` and prints the reply.
    ///
    /// Claude Code adds what a `SessionStart` hook prints to Claude's context, so only the reply
    /// body reaches stdout: empty, or the hook's JSON output with `additionalContext` for a linked
    /// workspace. `-f` keeps an error reply out of it, curl's own messages go nowhere, and the exit
    /// status is always 0.
    ///
    /// The headers reach curl as a config on descriptor 3, written by a POSIX `sh` here-document,
    /// so the token never shows in the argument list `ps` prints. Stdin stays the hook input.
    static let sessionStartCommand = [
        #"[ -n "${\#(DrakkarEnvironment.hookURL)}" ] || exit 0"#,
        #"curl -s -f -m 2 -X POST -H 'Content-Type: application/json' -K /dev/fd/3"#
            + #" --data-binary @- "${\#(DrakkarEnvironment.hookURL)}" 2>/dev/null 3<<DRAKKAR_HEADERS"#,
        #"header = "\#(HookHeader.token): ${\#(DrakkarEnvironment.token)}""#,
        #"header = "\#(HookHeader.agent): ${\#(DrakkarEnvironment.agentID)}""#,
        "DRAKKAR_HEADERS",
        "exit 0",
    ].joined(separator: "\n")

    /// Waits for the reports of the workspaces the agent created, and wakes the agent with them.
    ///
    /// Claude Code runs it in the background once the agent's turn ends. Drakkar answers once a report is
    /// in, or with nothing once no workspace holds the agent or its next turn starts: a reply with
    /// reports goes to stderr with exit status 2, which wakes the agent with it as feedback of its `Stop`.
    /// No reports, a failed request or a dropped connection exit 0 silently; the reports wait for the
    /// next `Stop`. Headers go as in ``sessionStartCommand``.
    static let reportsCommand = [
        #"[ -n "${\#(DrakkarEnvironment.hookURL)}" ] || exit 0"#,
        #"reports=$(curl -s -f -m \#(reportWaitSeconds + 30) -X POST -H 'Content-Type: application/json' -K /dev/fd/3"#
            + #" --data-binary @- "${\#(DrakkarEnvironment.hookURL)%/hook}/reports" 2>/dev/null 3<<DRAKKAR_HEADERS"#,
        #"header = "\#(HookHeader.token): ${\#(DrakkarEnvironment.token)}""#,
        #"header = "\#(HookHeader.agent): ${\#(DrakkarEnvironment.agentID)}""#,
        "DRAKKAR_HEADERS",
        ") || exit 0",
        #"[ -n "$reports" ] || exit 0"#,
        #"printf '%s\n' "$reports" >&2"#,
        "exit 2",
    ].joined(separator: "\n")

    /// Writes the settings for `endpoint`, the worktree hook scripts and the status line proxy into
    /// `folder`, replacing the files of an earlier launch.
    ///
    /// When a script cannot be written the settings go without it: Claude Code makes its worktrees
    /// itself, and the user's own status line stays.
    ///
    /// - Returns: The path to pass to `claude --settings`.
    /// - Throws: `PersistenceError.writeFailed`.
    package static func write(for endpoint: HookEndpoint, in folder: AppSupportFolder) throws(PersistenceError) -> URL {
        let scripts: WorktreeHooks.Paths?
        do {
            scripts = try WorktreeHooks.write(in: folder)
        } catch {
            scripts = nil
            log.error("Worktree hooks not written: \(String(describing: error), privacy: .private)")
        }
        let statusLine = statusLineScript(in: folder)
        let file = folder.file(fileName)
        try JSONFile.write(json(for: endpoint, worktreeHooks: scripts, statusLine: statusLine), to: file)
        return file
    }

    /// Writes the settings of a clean start for `endpoint` into `folder`, replacing the file of an earlier
    /// launch; when the status line proxy cannot be written the user's own line stays.
    ///
    /// - Returns: The path to pass to `claude --settings`.
    /// - Throws: `PersistenceError.writeFailed`.
    package static func writeClean(
        for endpoint: HookEndpoint,
        in folder: AppSupportFolder
    ) throws(PersistenceError) -> URL {
        let statusLine = statusLineScript(in: folder)
        let file = folder.file(cleanFileName)
        try JSONFile.write(cleanJSON(for: endpoint, statusLine: statusLine), to: file)
        return file
    }

    /// Writes the status line proxy; `nil` when it cannot be written, and the user's own line, if any, stays.
    private static func statusLineScript(in folder: AppSupportFolder) -> URL? {
        do {
            return try StatusLineScript.write(in: folder)
        } catch {
            log.error("Status line script not written: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    private static let log = Logger(subsystem: "dev.drakkar", category: "claude")

    private struct File: Encodable {
        var hooks: [String: [Matcher]]
        var worktree: Worktree?
        var permissions: Permissions?
        var statusLine: StatusLine?
    }

    /// Claude Code's `statusLine`: a command that reads the session's state on stdin and prints the line.
    private struct StatusLine: Encodable {
        var type = "command"
        var command: String
    }

    /// Rules Claude Code adds to the user's own; `allow` runs a tool without asking.
    private struct Permissions: Encodable {
        var allow: [String]
    }

    /// Claude Code's `worktree` settings; `baseRef` is `fresh` (origin/<default>) or `head`.
    private struct Worktree: Encodable {
        var baseRef: String
    }

    /// A matcher group; without `matcher` it fires on every occurrence of the event.
    private struct Matcher: Encodable {
        var hooks: [Handler]
    }

    private enum Handler: Encodable {
        case http(url: String, timeout: Int)
        case command(String, timeout: Int)
        /// A command run in the background whose exit status 2 wakes the agent.
        case reports(String, timeout: Int)

        private enum CodingKeys: String, CodingKey {
            case type, url, headers, allowedEnvVars, timeout, command, async, asyncRewake
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .http(let url, let timeout):
                try container.encode("http", forKey: .type)
                try container.encode(url, forKey: .url)
                try container.encode(
                    [
                        HookHeader.token: "${\(DrakkarEnvironment.token)}",
                        HookHeader.agent: "${\(DrakkarEnvironment.agentID)}",
                    ],
                    forKey: .headers
                )
                try container.encode([DrakkarEnvironment.token, DrakkarEnvironment.agentID], forKey: .allowedEnvVars)
                try container.encode(timeout, forKey: .timeout)
            case .command(let command, let timeout):
                try container.encode("command", forKey: .type)
                try container.encode(command, forKey: .command)
                try container.encode(timeout, forKey: .timeout)
            case .reports(let command, let timeout):
                try container.encode("command", forKey: .type)
                try container.encode(command, forKey: .command)
                try container.encode(timeout, forKey: .timeout)
                try container.encode(true, forKey: .async)
                try container.encode(true, forKey: .asyncRewake)
            }
        }
    }
}

/// Claude Code's own environment variables Drakkar sets for `claude` in a pane, besides ``DrakkarEnvironment``.
enum ClaudeEnvironment {
    /// Makes `claude` read the `CLAUDE.md` of the folders added with `--add-dir`, which it skips by default.
    static let additionalDirectoriesClaudeMD = "CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD"
}
