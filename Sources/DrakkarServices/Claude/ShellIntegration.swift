import Foundation

/// Makes a `claude` the user types in a Drakkar shell report to its pane, as Drakkar's own panes do.
///
/// A shim script `bin/claude` in the Application Support folder runs the user's `claude` with the
/// hook settings. The shell reaches it through a `claude` function, not `PATH` alone: rc files
/// rebuild `PATH` (and macOS `path_helper` reorders it), but a function defined before them wins
/// over any `PATH` entry. zsh gets the function from a `.zshenv` found through `ZDOTDIR`, which then
/// hands over to Ghostty's own zsh integration; bash imports it from the environment. Other shells
/// only get the shim first on `PATH`.
package struct ShellIntegration: Sendable, Hashable {
    /// Folder of the `claude` shim; also put first on the shell's `PATH`.
    package var binDirectory: URL
    /// `ZDOTDIR` of zsh panes, holding Drakkar's `.zshenv`.
    package var zshDirectory: URL

    /// The integration files inside `folder`.
    package init(folder: AppSupportFolder) {
        binDirectory = folder.url.appending(path: "bin", directoryHint: .isDirectory)
        zshDirectory = folder.url.appending(path: "shell/zsh", directoryHint: .isDirectory)
    }

    /// Path of the shim.
    package var shim: URL {
        binDirectory.appending(path: "claude", directoryHint: .notDirectory)
    }

    // MARK: - Pane environment

    /// Id of the pane a shell runs in; the shim passes it to `claude` as `DRAKKAR_AGENT_ID`.
    package static let paneID = "DRAKKAR_PANE_ID"
    /// Folder of the shim, for the shell functions.
    package static let binVariable = "DRAKKAR_BIN"
    /// The other worktrees of a linked workspace, one per line; the shim passes each with `--add-dir`.
    package static let addDirsVariable = "DRAKKAR_ADD_DIRS"
    /// The project's folder of flow plugins; the shim passes it with `--plugin-dir` while it exists.
    package static let flowPluginsVariable = "DRAKKAR_FLOW_PLUGINS"
    /// Shim paths a run already went through, so two Drakkars' shims never call each other forever.
    static let visitedShims = "DRAKKAR_SHIMS"
    /// bash imports a function `claude` from this variable in every mode, `--posix` included.
    static let bashFunction = "BASH_FUNC_claude%%"
    /// Set by Claude Code for the commands it runs, such as its Bash tool's shells.
    static let insideClaude = "CLAUDECODE"
    /// Ghostty's zsh integration restores `ZDOTDIR` from this variable.
    static let ghosttyZdotdir = "GHOSTTY_ZSH_ZDOTDIR"

    /// The shell function behind `claude`: the shim while it exists, the plain command otherwise.
    static let functionBody =
        #"if [ -x "${DRAKKAR_BIN-}/claude" ]; then "$DRAKKAR_BIN/claude" "$@"; else command claude "$@"; fi"#

    /// Variables to set on a shell pane.
    ///
    /// - Parameters:
    ///   - paneID: The pane's `agentID`, which hook requests carry back.
    ///   - shell: The shell command line, `nil` for the login shell from `SHELL`.
    ///   - inherited: The environment the pane would get otherwise.
    ///   - additionalDirectories: The other worktrees of the linked workspace the pane runs in, or the
    ///     projects the workspace of a folder of several left out.
    ///   - flowPlugins: The folder of flow plugins of the pane's project, `nil` for none.
    /// - Returns: Variables that libghostty sets on top of everything else, its own zsh `ZDOTDIR`
    ///   included; `.zshenv` here passes control back to Ghostty's integration.
    package func environment(
        paneID: String,
        shell: String?,
        inherited: [String: String],
        additionalDirectories: [URL] = [],
        flowPlugins: URL? = nil
    ) -> [String: String] {
        let bin = binDirectory.path(percentEncoded: false).trimmingSuffix("/")
        var variables = [
            Self.paneID: paneID,
            Self.binVariable: bin,
            "PATH": Self.path(prepending: bin, to: inherited["PATH"]),
            Self.bashFunction: "() { \(Self.functionBody); }",
            // A Drakkar started from a claude pane inherits that pane's id; the shim would take the
            // shell for a nested run and skip the hooks. libghostty cannot unset, so it is emptied.
            ClaudeEnvironment.agentID: "",
            // A Drakkar started from a claude session has it too; the shim would take every run for a nested one.
            Self.insideClaude: "",
            // Emptied when not linked, for the same reason: a Drakkar started from a linked pane has it.
            Self.addDirsVariable: additionalDirectories.map { $0.path(percentEncoded: false) }.joined(separator: "\n"),
            // Emptied without one, like the list above.
            Self.flowPluginsVariable: flowPlugins?.path(percentEncoded: false) ?? "",
        ]
        if Self.isZsh(shell ?? inherited["SHELL"]) {
            variables["ZDOTDIR"] = zshDirectory.path(percentEncoded: false).trimmingSuffix("/")
            if let original = inherited["ZDOTDIR"] { variables[Self.ghosttyZdotdir] = original }
        }
        return variables
    }

    /// `PATH` with `directory` first and nowhere else.
    static func path(prepending directory: String, to path: String?) -> String {
        let rest = (path ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":", omittingEmptySubsequences: false)
            .filter { $0 != directory && $0 != directory + "/" }
        return ([directory] + rest.map(String.init)).joined(separator: ":")
    }

    /// True when the first word of `shell` names zsh.
    static func isZsh(_ shell: String?) -> Bool {
        guard let command = shell?.split(separator: " ").first else { return false }
        return command.split(separator: "/").last.map { $0.hasPrefix("zsh") } ?? false
    }

    // MARK: - Files

    /// Writes the zsh startup file; before any shell starts, as zsh reads its rc files from `ZDOTDIR`.
    ///
    /// A shim of an earlier launch is removed: it carries that launch's token, which the new hook
    /// server refuses, until ``writeShim(endpoint:settingsFile:mcpConfigFile:home:)`` replaces it.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    package func installShellFiles() throws(PersistenceError) {
        try? FileManager.default.removeItem(at: shim)
        try Self.write(Self.zshenv, to: zshDirectory.appending(path: ".zshenv"), permissions: 0o644)
    }

    /// Writes the shim for the running hook server.
    ///
    /// - Parameters:
    ///   - endpoint: The hook server; its token goes into the script, never into the shell's environment.
    ///   - settingsFile: The file `HookSettings.write(for:in:)` wrote.
    ///   - mcpConfigFile: The file `MCPConfig.write(for:in:)` wrote; `nil` adds no MCP server.
    ///   - home: Home folder, for the install folders tried when `claude` is not on `PATH`.
    ///   - claude: The program the shim runs whatever `PATH` holds, such as a scenario's stand-in;
    ///     `nil` looks for the user's `claude`.
    /// - Throws: `PersistenceError.writeFailed`.
    package func writeShim(
        endpoint: HookEndpoint,
        settingsFile: URL,
        mcpConfigFile: URL? = nil,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        claude: URL? = nil
    ) throws(PersistenceError) {
        let script = shimScript(
            endpoint: endpoint,
            settingsFile: settingsFile,
            mcpConfigFile: mcpConfigFile,
            fallbacks: LoginShellClaudeLocator.knownPaths(home: home),
            claude: claude
        )
        // Owner-only from the start: the script holds the token.
        try Self.write(script, to: shim, permissions: 0o700)
    }

    /// The shim: finds the user's `claude` and runs it with the hook settings and the pane's id.
    ///
    /// The real `claude` is the first one on `PATH` that is not a Drakkar shim, as the shell would
    /// have found it, then the install folders `LoginShellClaudeLocator` knows. Hooks are added only
    /// to runs that can be a session in this pane: not to `-p`/`--print`, not when the user passes
    /// `--settings` (several are not merged), not outside a Drakkar pane, and not inside a `claude`
    /// that already reports. A `claude` that Claude Code runs (an agent calling `claude -p` through its
    /// Bash tool) gets only the user's arguments and no pane id, so its events never reach the pane of
    /// the session that runs it. Subcommands such as `mcp` or `--version` accept `--settings` and ignore it.
    /// In a linked workspace a session also gets the other worktrees with `--add-dir`, unless the
    /// user passes `--add-dir` themselves. Drakkar's MCP server comes with the hooks, next to any
    /// `--mcp-config` of the user's, and so do the project's flow plugins (`--plugin-dir`, which may be
    /// given more than once) while their folder exists. A shim given its `claude` runs that one and
    /// looks for no other.
    func shimScript(
        endpoint: HookEndpoint,
        settingsFile: URL,
        mcpConfigFile: URL? = nil,
        fallbacks: [String],
        claude: URL? = nil
    ) -> String {
        let quote = ShellQuote.word
        // Before `--settings`, which ends the values of `--mcp-config`.
        let mcpConfig =
            mcpConfigFile.map {
                "\(ClaudeLauncher.mcpConfigOption) \(quote($0.path(percentEncoded: false))) "
            } ?? ""
        let loopback = ClaudeLauncher.loopbackHosts.joined(separator: ",")
        let addDir = ClaudeLauncher.addDirOption
        let lookup =
            claude.map { "real=\(quote($0.path(percentEncoded: false)))" } ?? Self.pathLookup(fallbacks: fallbacks)
        return """
            #!/bin/sh
            # Written by Drakkar on every launch; do not edit. Runs your claude with Drakkar's hooks
            # so a claude typed in a Drakkar shell shows its status in the pane.
            shim=\(quote(shim.path(percentEncoded: false)))
            shims=$shim${\(Self.visitedShims):+:$\(Self.visitedShims)}
            old_ifs=$IFS
            \(lookup)
            if [ -z "$real" ] || [ ! -x "$real" ]; then
              echo "claude: command not found" >&2
              exit 127
            fi
            export \(Self.visitedShims)="$shims"
            if [ -n "${\(Self.insideClaude)-}" ]; then
              unset \(ClaudeEnvironment.agentID) \(ClaudeEnvironment.token) \(ClaudeEnvironment.hookURL)
              exec "$real" "$@"
            fi
            if [ -z "${\(Self.paneID)-}" ] || [ -n "${\(ClaudeEnvironment.agentID)-}" ]; then
              exec "$real" "$@"
            fi
            add_dirs=${\(Self.addDirsVariable)-}
            for arg in "$@"; do
              case $arg in
                --) break ;;
                --settings | --settings=* | -p | --print) exec "$real" "$@" ;;
                \(addDir) | \(addDir)=*) add_dirs= ;;
              esac
            done
            export \(ClaudeEnvironment.agentID)="$\(Self.paneID)"
            export \(ClaudeEnvironment.token)=\(quote(endpoint.token))
            export \(ClaudeEnvironment.hookURL)=\(quote(endpoint.url.absoluteString))
            # Claude Code sends http hooks through HTTPS_PROXY unless loopback is excepted.
            no_proxy_hosts=${NO_PROXY:-${no_proxy-}}
            no_proxy_hosts=${no_proxy_hosts:+$no_proxy_hosts,}\(loopback)
            export NO_PROXY="$no_proxy_hosts" no_proxy="$no_proxy_hosts"
            set -- \(mcpConfig)--settings \(quote(settingsFile.path(percentEncoded: false))) "$@"
            flow_plugins=${\(Self.flowPluginsVariable)-}
            if [ -n "$flow_plugins" ] && [ -d "$flow_plugins" ]; then
              set -- \(ClaudeLauncher.pluginDirOption) "$flow_plugins" "$@"
            fi
            if [ -n "$add_dirs" ]; then
              export \(ClaudeEnvironment.additionalDirectoriesClaudeMD)=1
              kept=$#
              set -f
              IFS='\n'
              for dir in $add_dirs; do set -- "$@" \(addDir) "$dir"; done
              IFS=$old_ifs
              set +f
              # The folders go first: --add-dir takes several values, and the option after them ends the list.
              while [ "$kept" -gt 0 ]; do set -- "$@" "$1"; shift; kept=$((kept - 1)); done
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

    /// zsh startup file in `ZDOTDIR`: defines `claude`, then goes on as zsh would have.
    ///
    /// libghostty applies the pane's variables after its shell integration, so this `ZDOTDIR`
    /// replaces Ghostty's. The file points `ZDOTDIR` back at Ghostty's folder and sources its
    /// `.zshenv`, which restores the user's `ZDOTDIR` from `GHOSTTY_ZSH_ZDOTDIR` and reads the user's
    /// `.zshenv`. Without Ghostty's folder it does the same itself.
    static let zshenv = """
        # Written by Drakkar; do not edit. Defines claude for Drakkar's hooks, then hands over to
        # Ghostty's shell integration or to your own .zshenv.
        if [[ -o interactive ]]; then
          claude() { \(functionBody) }
        fi
        'builtin' 'typeset' _drakkar_ghostty="${GHOSTTY_RESOURCES_DIR-}/shell-integration/zsh"
        if [[ -n "${GHOSTTY_RESOURCES_DIR-}" && -r "$_drakkar_ghostty/.zshenv" ]]; then
          'builtin' 'export' ZDOTDIR="$_drakkar_ghostty"
          'builtin' 'unset' '_drakkar_ghostty'
          'builtin' 'source' '--' "$ZDOTDIR/.zshenv"
        else
          'builtin' 'unset' '_drakkar_ghostty'
          if [[ -n "${\(ghosttyZdotdir)+X}" ]]; then
            'builtin' 'export' ZDOTDIR="$\(ghosttyZdotdir)"
            'builtin' 'unset' '\(ghosttyZdotdir)'
          else
            'builtin' 'unset' 'ZDOTDIR'
          fi
          [[ ! -r "${ZDOTDIR-$HOME}/.zshenv" ]] || 'builtin' 'source' '--' "${ZDOTDIR-$HOME}/.zshenv"
        fi

        """

    /// Writes `text` through a temporary file renamed over `file`, created with `permissions` so a
    /// script never exists with wider ones.
    static func write(_ text: String, to file: URL, permissions: Int) throws(PersistenceError) {
        let path = file.path(percentEncoded: false)
        let temporary = path + ".tmp"
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? FileManager.default.removeItem(atPath: temporary)
            guard
                FileManager.default.createFile(
                    atPath: temporary,
                    contents: Data(text.utf8),
                    attributes: [.posixPermissions: permissions]
                )
            else { throw CocoaError(.fileWriteUnknown) }
            guard rename(temporary, path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            throw .writeFailed(path: path, reason: error.localizedDescription)
        }
    }
}

extension String {
    fileprivate func trimmingSuffix(_ suffix: String) -> String {
        hasSuffix(suffix) && count > suffix.count ? String(dropLast(suffix.count)) : self
    }
}
