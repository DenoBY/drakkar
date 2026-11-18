import DrakkarModel
import Foundation

/// A command an agent's adapter puts in Drakkar's shells, such as `claude`, so that a run typed there
/// reports to its pane.
package struct ShellCommand: Sendable, Hashable {
    /// The command's name: the file name of its shim in the shim folder and the name of its shell function.
    package var name: String
    /// Variables a shell pane empties: a Drakkar started from inside the agent inherits them, and the
    /// shim would take every run for a nested one. libghostty cannot unset, so they are emptied.
    package var emptiedVariables: [String]

    package init(name: String, emptiedVariables: [String] = []) {
        self.name = name
        self.emptiedVariables = emptiedVariables
    }
}

/// Makes an agent the user types in a Drakkar shell report to its pane, as Drakkar's own panes do.
///
/// A shim script per agent command, `bin/<command>` in the Application Support folder, runs the
/// user's program with the hook settings; the agent's adapter writes it. The shell reaches it through
/// a function of the command's name, not `PATH` alone: rc files rebuild `PATH` (and macOS
/// `path_helper` reorders it), but a function defined before them wins over any `PATH` entry. zsh
/// gets the functions from a `.zshenv` found through `ZDOTDIR`, which then hands over to Ghostty's
/// own zsh integration; bash imports them from the environment. Other shells only get the shims first
/// on `PATH`.
package struct ShellIntegration: Sendable, Hashable {
    /// Folder of the shims; also put first on the shell's `PATH`.
    package var binDirectory: URL
    /// `ZDOTDIR` of zsh panes, holding Drakkar's `.zshenv`.
    package var zshDirectory: URL
    /// The commands the agents' adapters put in shells.
    package var commands: [ShellCommand]

    /// The integration files inside `folder`, for `commands`.
    package init(folder: AppSupportFolder, commands: [ShellCommand] = AgentAdapters.shellCommands) {
        binDirectory = folder.url.appending(path: "bin", directoryHint: .isDirectory)
        zshDirectory = folder.url.appending(path: "shell/zsh", directoryHint: .isDirectory)
        self.commands = commands
    }

    /// Path of the shim of `command`.
    package func shim(of command: ShellCommand) -> URL {
        binDirectory.appending(path: command.name, directoryHint: .notDirectory)
    }

    // MARK: - Pane environment

    /// Id of the pane a shell runs in; a shim passes it on to the agent it runs.
    package static let paneID = ShellVariables.paneID
    /// Folder of the shim, for the shell functions.
    package static let binVariable = "DRAKKAR_BIN"
    /// The folders the agent reads beside its own, one per line; a shim passes each on to the agent.
    package static let addDirsVariable = ShellVariables.addDirs
    /// The project's folder of flow plugins; a shim passes it on to the agent while it exists.
    package static let flowPluginsVariable = ShellVariables.flowPlugins
    /// Shim paths a run already went through, so two Drakkars' shims never call each other forever.
    static let visitedShims = ShellVariables.visitedShims
    /// Ghostty's zsh integration restores `ZDOTDIR` from this variable.
    static let ghosttyZdotdir = "GHOSTTY_ZSH_ZDOTDIR"

    /// The variable bash imports the function `name` from, in every mode, `--posix` included.
    static func bashFunction(_ name: String) -> String {
        "BASH_FUNC_\(name)%%"
    }

    /// The name of the function that wraps ssh.
    static let ssh = "ssh"

    /// The shell function behind `ssh`, which goes out with `xterm-256color` for Ghostty's `TERM`.
    ///
    /// A server rarely has terminfo for Ghostty's `TERM`, and its shell then can't erase or move the cursor. Ghostty's own `ssh-env` runs
    /// `ghostty +ssh`, which libghostty doesn't have.
    static let sshFunctionBody =
        #"if [ "${TERM-}" = xterm-ghostty ]; then TERM=xterm-256color command ssh "$@"; else command ssh "$@"; fi"#

    /// The shell function behind `name`: its shim while it exists, the plain command otherwise.
    static func functionBody(_ name: String) -> String {
        #"if [ -x "${DRAKKAR_BIN-}/\#(name)" ]; then "$DRAKKAR_BIN/\#(name)" "$@"; else command \#(name) "$@"; fi"#
    }

    /// Variables to set on a shell pane.
    ///
    /// - Parameters:
    ///   - paneID: The pane's `agentID`, which hook requests carry back.
    ///   - shell: The shell command line, `nil` for the login shell from `SHELL`.
    ///   - inherited: The environment the pane would get otherwise.
    ///   - additionalDirectories: The projects the workspace of a folder of several the pane runs in left out.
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
            // Emptied when not linked: a Drakkar started from a linked pane has it, and libghostty
            // cannot unset.
            Self.addDirsVariable: additionalDirectories.map { $0.path(percentEncoded: false) }.joined(separator: "\n"),
            // Emptied without one, like the list above.
            Self.flowPluginsVariable: flowPlugins?.path(percentEncoded: false) ?? "",
        ]
        for command in commands {
            variables[Self.bashFunction(command.name)] = "() { \(Self.functionBody(command.name)); }"
            for name in command.emptiedVariables { variables[name] = "" }
        }
        variables[Self.bashFunction(Self.ssh)] = "() { \(Self.sshFunctionBody); }"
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
    /// The shims of an earlier launch are removed: they carry that launch's token, which the new hook
    /// server refuses, until the agents' adapters write them for the new one.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    package func installShellFiles() throws(PersistenceError) {
        for command in commands {
            try? FileManager.default.removeItem(at: shim(of: command))
        }
        try Self.write(zshenv, to: zshDirectory.appending(path: ".zshenv"), permissions: 0o644)
    }

    /// zsh startup file in `ZDOTDIR`: defines a function per command and `ssh`, then goes on as zsh would have; the
    /// user's rc files come later, so an alias or function of theirs of the same name wins.
    ///
    /// libghostty applies the pane's variables after its shell integration, so this `ZDOTDIR`
    /// replaces Ghostty's. The file points `ZDOTDIR` back at Ghostty's folder and sources its
    /// `.zshenv`, which restores the user's `ZDOTDIR` from `GHOSTTY_ZSH_ZDOTDIR` and reads the user's
    /// `.zshenv`. Without Ghostty's folder it does the same itself.
    var zshenv: String {
        let names = commands.map(\.name).joined(separator: ", ")
        let functions =
            commands.map { "  \($0.name)() { \(Self.functionBody($0.name)) }\n" }.joined()
            + "  \(Self.ssh)() { \(Self.sshFunctionBody) }\n"
        return """
            # Written by Drakkar; do not edit. Defines \(names) for Drakkar's hooks and ssh with a TERM servers
            # know, then hands over to Ghostty's shell integration or to your own .zshenv.
            if [[ -o interactive ]]; then
            \(functions)fi
            'builtin' 'typeset' _drakkar_ghostty="${GHOSTTY_RESOURCES_DIR-}/shell-integration/zsh"
            if [[ -n "${GHOSTTY_RESOURCES_DIR-}" && -r "$_drakkar_ghostty/.zshenv" ]]; then
              'builtin' 'export' ZDOTDIR="$_drakkar_ghostty"
              'builtin' 'unset' '_drakkar_ghostty'
              'builtin' 'source' '--' "$ZDOTDIR/.zshenv"
            else
              'builtin' 'unset' '_drakkar_ghostty'
              if [[ -n "${\(Self.ghosttyZdotdir)+X}" ]]; then
                'builtin' 'export' ZDOTDIR="$\(Self.ghosttyZdotdir)"
                'builtin' 'unset' '\(Self.ghosttyZdotdir)'
              else
                'builtin' 'unset' 'ZDOTDIR'
              fi
              [[ ! -r "${ZDOTDIR-$HOME}/.zshenv" ]] || 'builtin' 'source' '--' "${ZDOTDIR-$HOME}/.zshenv"
            fi

            """
    }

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
