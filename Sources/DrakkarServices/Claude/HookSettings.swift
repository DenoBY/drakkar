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

    /// Events sent over HTTP (``ClaudeHookSettings/httpEvents``).
    package static let httpEvents = ClaudeHookSettings.httpEvents

    /// Seconds Claude Code waits for Drakkar before going on (``ClaudeHookSettings/timeoutSeconds``).
    static let timeoutSeconds = ClaudeHookSettings.timeoutSeconds

    /// Seconds the `Stop` hook waits in the background for reports of the workspaces the agent created;
    /// by then Drakkar answers with none, and the reports wait for the next `Stop`.
    static let reportWaitSeconds = HookServerTiming.reportWaitSeconds

    /// The settings JSON for `endpoint`: the status hooks of ``ClaudeHookSettings`` and the rest.
    ///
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
        var hooks = ClaudeHookSettings.statusHooks(hookURL: endpoint.url.absoluteString)
        let http = Handler.http(url: endpoint.url.absoluteString, timeout: timeoutSeconds)
        hooks["Stop"] = [Matcher(hooks: [http, .rewaking(reportsCommand, timeout: reportWaitSeconds + 60)])]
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

        return File(
            hooks: hooks,
            worktree: ["baseRef": "head"],
            permissions: ["allow": [MCPConfig.permission]],
            statusLine: statusLine.map { StatusLine(command: StatusLineScript.command($0)) }
        )
        .json
    }

    /// The settings JSON of a clean start for `endpoint`: only the hooks that report its status.
    ///
    /// - Parameters:
    ///   - endpoint: The hook server.
    ///   - statusLine: The script `StatusLineScript.write(in:)` wrote; `nil` leaves the user's own line.
    /// - Returns: The JSON of the settings file.
    package static func cleanJSON(for endpoint: HookEndpoint, statusLine: URL? = nil) -> Data {
        File(
            hooks: ClaudeHookSettings.statusHooks(hookURL: endpoint.url.absoluteString),
            statusLine: statusLine.map { StatusLine(command: StatusLineScript.command($0)) }
        )
        .json
    }

    /// Posts the hook input to `DRAKKAR_HOOK_URL` and prints the reply
    /// (``ClaudeHookSettings/sessionStartCommand``).
    static let sessionStartCommand = ClaudeHookSettings.sessionStartCommand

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

    private typealias File = ClaudeHookSettings.File
    private typealias StatusLine = ClaudeHookSettings.StatusLine
    private typealias Matcher = ClaudeHookSettings.Matcher
    private typealias Handler = ClaudeHookSettings.Handler
}

/// Claude Code's own environment variables Drakkar sets for `claude` in a pane, besides ``DrakkarEnvironment``.
enum ClaudeEnvironment {
    /// Makes `claude` read the `CLAUDE.md` of the folders added with `--add-dir`, which it skips by default.
    static let additionalDirectoriesClaudeMD = "CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD"
}
