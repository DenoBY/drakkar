import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// The settings file passed to `claude --settings` that reports agent status to Drakkar.
///
/// The file holds the hooks and `worktree.baseRef: "head"`, so worktrees of subagents and
/// `--worktree` branch from the workspace HEAD instead of `origin/<default>`, and
/// `permissions.allow` for Drakkar's MCP tools: without it Claude Code refuses their calls in its
/// default permission mode, and the tools themselves never do anything destructive. `statusLine` is
/// Drakkar's proxy (``StatusLineScript``): it overrides the user's own, which it runs itself. `env` holds the proxy
/// Drakkar sets, when it sets one, the only way the agent gets it: settings of the command line win over the user's
/// and the project's, so it overrides the proxy of their `env`, and they are read even with `--setting-sources ""`.
/// Everything else stays with the user's `~/.claude/settings.json`, which Claude Code merges with this file.
///
/// A clean start (``AgentLaunchProfile/clean(permissionMode:)``) has a file of its own that only reports
/// status: no reports of workspaces, no copies of subagents, no `worktree` and no rule for tools, so the user's own
/// settings decide those; the launcher allows Drakkar's tools on the command line.
package enum HookSettings {
    /// Name of the file in the folder of the agents' files.
    package static let fileName = "claude-hooks.json"
    /// Name of the file of a clean start in the folder of the agents' files.
    package static let cleanFileName = "claude-hooks-clean.json"

    /// Events sent over HTTP (``ClaudeHookSettings/httpEvents``).
    package static let httpEvents = ClaudeHookSettings.httpEvents

    /// Seconds Claude Code waits for Drakkar before going on (``ClaudeHookSettings/timeoutSeconds``).
    static let timeoutSeconds = ClaudeHookSettings.timeoutSeconds

    /// Seconds the `Stop` hook waits in the background for reports of the workspaces the agent created;
    /// by then Drakkar answers with none, and the reports wait for the next `Stop`.
    static let reportWaitSeconds = HookAddress.reportWaitSeconds

    /// The settings JSON for `address`: the status hooks of ``ClaudeHookSettings`` and the rest.
    ///
    /// `WorktreeCreate` and `WorktreeRemove` run `WorktreeHooks` scripts: they work without Drakkar
    /// and its hook server, and a failed create would fail the subagent. `Stop` also runs
    /// ``reportsCommand`` with `asyncRewake` (Claude Code 2.1.310): in the background, and its exit
    /// status 2 wakes the agent with what it wrote to stderr.
    ///
    /// - Parameters:
    ///   - address: The hook server.
    ///   - worktreeHooks: The scripts `WorktreeHooks.write(in:)` wrote; `nil` leaves Claude Code's
    ///     own worktrees.
    ///   - statusLine: The status line script (``StatusLineScript``); `nil` leaves the user's own line.
    ///   - env: The variables over the user's, such as the proxy's; empty for none.
    /// - Returns: The JSON of the settings file.
    package static func json(
        for address: HookAddress,
        worktreeHooks: WorktreeHooks.Paths? = nil,
        statusLine: URL? = nil,
        env: [String: String] = [:]
    ) -> Data {
        var hooks = ClaudeHookSettings.statusHooks(hookURL: address.hookURL)
        let http = Handler.http(url: address.hookURL, timeout: timeoutSeconds)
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
            statusLine: statusLine.map { StatusLine(command: StatusLineScript.command($0)) },
            env: env.isEmpty ? nil : env
        )
        .json
    }

    /// The settings JSON of a clean start for `address`: only the hooks that report its status.
    ///
    /// - Parameters:
    ///   - address: The hook server.
    ///   - statusLine: The status line script (``StatusLineScript``); `nil` leaves the user's own line.
    ///   - env: The variables over the user's, such as the proxy's; empty for none.
    /// - Returns: The JSON of the settings file.
    package static func cleanJSON(for address: HookAddress, statusLine: URL? = nil, env: [String: String] = [:]) -> Data
    {
        File(
            hooks: ClaudeHookSettings.statusHooks(hookURL: address.hookURL),
            statusLine: statusLine.map { StatusLine(command: StatusLineScript.command($0)) },
            env: env.isEmpty ? nil : env
        )
        .json
    }

    /// Posts the hook input to `DRAKKAR_HOOK_URL` and prints the reply
    /// (``ClaudeHookSettings/sessionStartCommand``).
    static let sessionStartCommand = ClaudeHookSettings.sessionStartCommand

    /// Waits for the reports of the workspaces the agent created and messages of other agents, and wakes the agent with
    /// them.
    ///
    /// Claude Code runs it in the background once the agent's turn ends. Drakkar answers once a report is
    /// in, or with nothing once none can come or its next turn starts: a reply with
    /// reports goes to stderr with exit status 2, which wakes the agent with it as feedback of its `Stop`.
    /// No reports, a failed request or a dropped connection exit 0 silently; the reports wait for the
    /// next `Stop`. Headers go as in ``sessionStartCommand``.
    static let reportsCommand = [
        #"[ -n "${\#(DrakkarEnvironment.hookURL)}" ] || exit 0"#,
        #"reports=$(curl -s -f -m \#(reportWaitSeconds + 30) -X POST -H 'Content-Type: application/json' -K /dev/fd/3"#
            + #" --data-binary @- "${\#(DrakkarEnvironment.hookURL)%\#(HookRoute.hook.rawValue)}\#(HookRoute.reports.rawValue)" 2>/dev/null 3<<DRAKKAR_HEADERS"#,
        #"header = "\#(HookHeader.token): \#(HookGate.unexpandedToken)""#,
        #"header = "\#(HookHeader.agent): ${\#(DrakkarEnvironment.agentID)}""#,
        "DRAKKAR_HEADERS",
        ") || exit 0",
        #"[ -n "$reports" ] || exit 0"#,
        #"printf '%s\n' "$reports" >&2"#,
        "exit 2",
    ].joined(separator: "\n")

    /// Writes the settings for `address` into `folder`, naming the scripts that were written, replacing the file
    /// of an earlier launch.
    ///
    /// - Parameters:
    ///   - address: The hook server.
    ///   - folder: The folder of the agents' files.
    ///   - worktreeHooks: The worktree hook scripts; `nil` leaves Claude Code's own worktrees.
    ///   - statusLine: The status line proxy; `nil` leaves the user's own line.
    ///   - env: The variables over the user's, such as the proxy's, its password in; the file is then 0600.
    ///   - mode: The file's permissions; `nil`, as the app always wrote it, gives what the umask gives: the token is
    ///     in the agents' environment only.
    /// - Returns: The path to pass to `claude --settings`.
    /// - Throws: ``AgentFileFailure`` when the file cannot be written.
    package static func write(
        for address: HookAddress,
        in folder: URL,
        worktreeHooks: WorktreeHooks.Paths? = nil,
        statusLine: URL? = nil,
        env: [String: String] = [:],
        mode: mode_t? = nil
    ) throws(AgentFileFailure) -> URL {
        let file = folder.appending(path: fileName, directoryHint: .notDirectory)
        try AgentFileFailure.write(
            json(for: address, worktreeHooks: worktreeHooks, statusLine: statusLine, env: env),
            to: file,
            mode: env.isEmpty ? mode : 0o600
        )
        return file
    }

    /// Writes the settings of a clean start for `address` into `folder`, replacing the file of an earlier launch.
    ///
    /// - Parameters:
    ///   - address: The hook server.
    ///   - folder: The folder of the agents' files.
    ///   - statusLine: The status line proxy; `nil` leaves the user's own line.
    ///   - env: The variables over the user's, such as the proxy's, its password in; the file is then 0600.
    ///   - mode: The file's permissions; `nil` gives what the umask gives.
    /// - Returns: The path to pass to `claude --settings`.
    /// - Throws: ``AgentFileFailure`` when the file cannot be written.
    package static func writeClean(
        for address: HookAddress,
        in folder: URL,
        statusLine: URL? = nil,
        env: [String: String] = [:],
        mode: mode_t? = nil
    ) throws(AgentFileFailure) -> URL {
        let file = folder.appending(path: cleanFileName, directoryHint: .notDirectory)
        try AgentFileFailure.write(
            cleanJSON(for: address, statusLine: statusLine, env: env),
            to: file,
            mode: env.isEmpty ? mode : 0o600
        )
        return file
    }

    private typealias File = ClaudeHookSettings.File
    private typealias StatusLine = ClaudeHookSettings.StatusLine
    private typealias Matcher = ClaudeHookSettings.Matcher
    private typealias Handler = ClaudeHookSettings.Handler
}
