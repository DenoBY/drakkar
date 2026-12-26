import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `claude` of Drakkar's shells: a shim in the shim folder of the shell integration that runs the user's
/// `claude` with Drakkar's hooks and the pane's id, so a `claude` typed in a shell reports to its pane.
package struct ClaudeShim: Sendable, Hashable {
    /// Set by Claude Code for the commands it runs, such as its Bash tool's shells.
    static let insideClaude = ClaudeCommandLine.insideClaude
    /// The file of the proxy variables beside the settings file, which the runs without those settings take.
    package static let proxyFileName = "proxy.env"
    /// The commands of `claude` that start no session: they take no settings of the command line, and several are
    /// commands only as the first word, else a message to the model.
    static let subcommands = [
        "accept-program", "attach", "auth", "auto-mode", "config", "doctor", "gateway", "import", "install", "kill",
        "logs", "mcp", "migrate-installer", "plugin", "plugins", "purge", "rc", "remote-control", "respawn", "rm",
        "setup-token", "stop", "ultrareview", "update", "upgrade",
    ]

    /// Path of the shim.
    package var file: URL

    package init(file: URL) {
        self.file = file
    }

    /// Writes the shim for the running hook server.
    ///
    /// - Parameters:
    ///   - address: The hook server; its token goes into the script, never into the shell's environment.
    ///   - settingsFile: The file `HookSettings.write(for:in:worktreeHooks:statusLine:)` wrote.
    ///   - mcpConfigFile: The file `MCPConfig.write(for:in:)` wrote; `nil` adds no MCP server.
    ///   - proxyFile: The proxy variables of the settings file as `export` lines (``writeProxy(_:to:)``), which the
    ///     runs without that file take; `nil` gives them none.
    ///   - fallbacks: The install folders' `claude` tried when `claude` is not on `PATH`.
    ///   - claude: The program the shim runs whatever `PATH` holds, such as a scenario's stand-in;
    ///     `nil` looks for the user's `claude`.
    /// - Throws: ``AgentFileFailure`` when the shim cannot be written.
    package func write(
        address: HookAddress,
        settingsFile: URL,
        mcpConfigFile: URL? = nil,
        proxyFile: URL? = nil,
        fallbacks: [String],
        claude: URL? = nil
    ) throws(AgentFileFailure) {
        let script = script(
            address: address,
            settingsFile: settingsFile,
            mcpConfigFile: mcpConfigFile,
            proxyFile: proxyFile,
            fallbacks: fallbacks,
            claude: claude
        )
        // Owner-only from the start: the script holds the token.
        try AgentFileFailure.write(Data(script.utf8), to: file, mode: 0o700)
    }

    /// The shim: finds the user's `claude` and runs it with the hook settings and the pane's id.
    ///
    /// The real `claude` is the first one on `PATH` that is not a Drakkar shim, as the shell would
    /// have found it, then the install folders it is given. Hooks are added only
    /// to runs that can be a session in this pane: not to `-p`/`--print`, not to `--bg`/`--background` (the
    /// session runs on in Claude Code's background service, not in the pane), not when the user passes
    /// `--settings` (several are not merged), not outside a Drakkar pane, and not inside a `claude`
    /// that already reports. A `claude` that Claude Code runs (an agent calling `claude -p` through its
    /// Bash tool) gets only the user's arguments and no pane id, so its events never reach the pane of
    /// the session that runs it. Subcommands such as `mcp` or `--version` accept `--settings` and ignore it.
    /// In a workspace of a folder of several a session also gets the projects it left out with `--add-dir`,
    /// unless the user passes `--add-dir` themselves. Drakkar's MCP server comes with the hooks, next to any
    /// `--mcp-config` of the user's, and so do the project's flow plugins (a `--plugin-dir`
    /// each, with the built folder its link leads to as `claude` starts), and the plain secrets bound to the pane's project in
    /// its environment, as Drakkar's `/env` gives them; a Drakkar that does not answer gives none. A shim given its
    /// `claude` runs that one and looks for no other.
    ///
    /// A run that gets no settings file of Drakkar's, a print or background run, one with the user's own `--settings`,
    /// a command such as `mcp` that ignores them, a nested run or one outside a pane, takes Drakkar's proxy from
    /// `proxyFile` into its environment instead, the password never in the shell's; a `claude` that Claude Code runs
    /// has it from the session already.
    package func script(
        address: HookAddress,
        settingsFile: URL,
        mcpConfigFile: URL? = nil,
        proxyFile: URL? = nil,
        fallbacks: [String],
        claude: URL? = nil
    ) -> String {
        let quote = ShellQuote.word
        // Before `--settings`, which ends the values of `--mcp-config`.
        let mcpConfig =
            mcpConfigFile.map {
                "\(ClaudeCommandLine.mcpConfigOption) \(quote($0.path(percentEncoded: false))) "
            } ?? ""
        let addDir = ClaudeCommandLine.addDirOption
        let lookup =
            claude.map { "real=\(quote($0.path(percentEncoded: false)))" }
            ?? ShellShim.programLookup("claude", fallbacks: fallbacks)
        let shell = ShellVariables.self
        let loadProxy =
            proxyFile.map {
                "proxy_env=\(quote($0.path(percentEncoded: false)))\n  if [ -r \"$proxy_env\" ]; then . \"$proxy_env\"; fi\n  "
            } ?? ""
        return """
            #!/bin/sh
            # Written by Drakkar on every launch; do not edit. Runs your claude with Drakkar's hooks
            # so a claude typed in a Drakkar shell shows its status in the pane.
            shim=\(quote(file.path(percentEncoded: false)))
            shims=$shim${\(shell.visitedShims):+:$\(shell.visitedShims)}
            old_ifs=$IFS
            \(lookup)
            if [ -z "$real" ] || [ ! -x "$real" ]; then
              echo "claude: command not found" >&2
              exit 127
            fi
            export \(shell.visitedShims)="$shims"
            if [ -n "${\(Self.insideClaude)-}" ]; then
              unset \(DrakkarEnvironment.agentID) \(DrakkarEnvironment.token) \(DrakkarEnvironment.hookURL)
              exec "$real" "$@"
            fi
            # Runs without Drakkar's settings file, whose env carries its proxy, take it from the environment.
            run_alone() {
              \(loadProxy)exec "$real" "$@"
            }
            if [ -z "${\(shell.paneID)-}" ] || [ -n "${\(DrakkarEnvironment.agentID)-}" ]; then
              run_alone "$@"
            fi
            case ${1-} in
              \(Self.subcommands.joined(separator: " | "))) run_alone "$@" ;;
            esac
            add_dirs=${\(shell.addDirs)-}
            for arg in "$@"; do
              case $arg in
                --) break ;;
                --settings | --settings=* | -p | --print | --bg | --background) run_alone "$@" ;;
                \(addDir) | \(addDir)=*) add_dirs= ;;
              esac
            done
            export \(DrakkarEnvironment.agentID)="$\(shell.paneID)"
            export \(DrakkarEnvironment.token)=\(quote(address.token))
            export \(DrakkarEnvironment.hookURL)=\(quote(address.hookURL))
            # Claude Code sends http hooks through HTTPS_PROXY unless loopback is excepted.
            \(ShellShim.loopbackExceptions)
            # The plain secrets bound to the pane's project, as `export NAME='value'` lines; the token stays off
            # the command line.
            \(ShellShim.secretsRequest)
            set -- \(mcpConfig)--settings \(quote(settingsFile.path(percentEncoded: false))) "$@"
            flow_plugins=${\(shell.flowPlugins)-}
            if [ -n "$flow_plugins" ]; then
              for plugin in "$flow_plugins"/*; do
                [ -d "$plugin" ] || continue
                # The folder the link leads to now: the link moves on when the flow changes, and the session's hooks with it.
                plugin=$(cd -P "$plugin" && pwd -P) || continue
                set -- \(ClaudeCommandLine.pluginDirOption) "$plugin" "$@"
              done
            fi
            if [ -n "$add_dirs" ]; then
              export \(ClaudeCommandLine.additionalDirectoriesClaudeMD)=1
              kept=$#
              set -f
              IFS='\n'
              for dir in $add_dirs; do set -- "$@" \(addDir) "$dir"; done
              IFS=$old_ifs
              set +f
              # The folders go first: --add-dir takes several values, and the option after them ends the list.
              while [ "$kept" -gt 0 ]; do set -- "$@" "$1"; shift; kept=$((kept - 1)); done
            fi
            set -- "$real" "$@"
            \(ShellShim.startWithSecrets)

            """
    }
}
