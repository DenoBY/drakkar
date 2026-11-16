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
    /// Seconds the shim waits for the secrets of the pane before it runs `claude` without them.
    static let environmentWaitSeconds = 10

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
    ///   - fallbacks: The install folders' `claude` tried when `claude` is not on `PATH`.
    ///   - claude: The program the shim runs whatever `PATH` holds, such as a scenario's stand-in;
    ///     `nil` looks for the user's `claude`.
    /// - Throws: ``AgentFileFailure`` when the shim cannot be written.
    package func write(
        address: HookAddress,
        settingsFile: URL,
        mcpConfigFile: URL? = nil,
        fallbacks: [String],
        claude: URL? = nil
    ) throws(AgentFileFailure) {
        let script = script(
            address: address,
            settingsFile: settingsFile,
            mcpConfigFile: mcpConfigFile,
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
    /// `--mcp-config` of the user's, and so do the project's flow plugins (`--plugin-dir`, which may be
    /// given more than once) while their folder exists, and the plain secrets bound to the pane's project in
    /// its environment, as Drakkar's `/env` gives them; a Drakkar that does not answer gives none. A shim given its
    /// `claude` runs that one and looks for no other.
    package func script(
        address: HookAddress,
        settingsFile: URL,
        mcpConfigFile: URL? = nil,
        fallbacks: [String],
        claude: URL? = nil
    ) -> String {
        let quote = ShellQuote.word
        // Before `--settings`, which ends the values of `--mcp-config`.
        let mcpConfig =
            mcpConfigFile.map {
                "\(ClaudeCommandLine.mcpConfigOption) \(quote($0.path(percentEncoded: false))) "
            } ?? ""
        let loopback = ClaudeCommandLine.loopbackHosts.joined(separator: ",")
        let addDir = ClaudeCommandLine.addDirOption
        let lookup =
            claude.map { "real=\(quote($0.path(percentEncoded: false)))" } ?? Self.pathLookup(fallbacks: fallbacks)
        let shell = ShellVariables.self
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
            if [ -z "${\(shell.paneID)-}" ] || [ -n "${\(DrakkarEnvironment.agentID)-}" ]; then
              exec "$real" "$@"
            fi
            add_dirs=${\(shell.addDirs)-}
            for arg in "$@"; do
              case $arg in
                --) break ;;
                --settings | --settings=* | -p | --print | --bg | --background) exec "$real" "$@" ;;
                \(addDir) | \(addDir)=*) add_dirs= ;;
              esac
            done
            export \(DrakkarEnvironment.agentID)="$\(shell.paneID)"
            export \(DrakkarEnvironment.token)=\(quote(address.token))
            export \(DrakkarEnvironment.hookURL)=\(quote(address.hookURL))
            # Claude Code sends http hooks through HTTPS_PROXY unless loopback is excepted.
            no_proxy_hosts=${NO_PROXY:-${no_proxy-}}
            no_proxy_hosts=${no_proxy_hosts:+$no_proxy_hosts,}\(loopback)
            export NO_PROXY="$no_proxy_hosts" no_proxy="$no_proxy_hosts"
            # The plain secrets bound to the pane's project, as `export NAME='value'` lines; the token stays off
            # the command line.
            secrets=$(curl -s -f -m \(Self.environmentWaitSeconds) -d '' -K /dev/fd/3 \\
              "${\(DrakkarEnvironment.hookURL)%/hook}/env" 2>/dev/null 3<<DRAKKAR_HEADERS
            header = "\(HookHeader.token): $\(DrakkarEnvironment.token)"
            header = "\(HookHeader.agent): $\(DrakkarEnvironment.agentID)"
            DRAKKAR_HEADERS
            ) || secrets=
            set -- \(mcpConfig)--settings \(quote(settingsFile.path(percentEncoded: false))) "$@"
            flow_plugins=${\(shell.flowPlugins)-}
            if [ -n "$flow_plugins" ] && [ -d "$flow_plugins" ]; then
              set -- \(ClaudeCommandLine.pluginDirOption) "$flow_plugins" "$@"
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
            if [ -n "$secrets" ]; then
              # Set where they can't change the shim's own variables.
              exec /bin/sh -c 'eval "$1"; shift; exec "$@"' sh "$secrets" "$real" "$@"
            fi
            exec "$real" "$@"

            """
    }

    /// The part of the shim that sets `real` to the first `claude` on `PATH` that is not a Drakkar shim,
    /// else to the first of `fallbacks` there is.
    private static func pathLookup(fallbacks: [String]) -> String {
        """
        real=
        set -f
        IFS=:
        for candidate in $PATH; do
          candidate=${candidate:-.}/claude
          [ -f "$candidate" ] && [ -x "$candidate" ] || continue
          for seen in $shims; do
            if [ "$candidate" -ef "$seen" ]; then continue 2; fi
          done
          real=$candidate
          break
        done
        IFS=$old_ifs
        set +f
        if [ -z "$real" ]; then
          for candidate in \(fallbacks.map(ShellQuote.word).joined(separator: " ")); do
            if [ -f "$candidate" ] && [ -x "$candidate" ]; then real=$candidate; break; fi
          done
        fi
        """
    }
}
