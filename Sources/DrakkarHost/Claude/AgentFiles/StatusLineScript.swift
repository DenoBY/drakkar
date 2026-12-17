import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `statusLine` command in Drakkar's `--settings`: a proxy that hands every update to Drakkar's status bar and
/// runs the user's own line under the prompt.
///
/// On this Mac it reads the `statusLine` command of Claude Code's own `settings.json` on every update, so a line the
/// user adds or removes reaches running agents at once: it runs that command with the same stdin and prints its
/// output unchanged, or prints nothing without one.
///
/// The input always goes to `POST /statusline` in the background, so it never holds up the user's line. Requests
/// carry the token and pane like the `SessionStart` hook (a curl config on descriptor 3, never in the argument list)
/// and give up after ``answerLimit`` seconds. POSIX `sh`; JSON is read with `/usr/bin/plutil`. The user's
/// `~/.claude` is only read.
///
/// A server's line (``serverScript(own:)``) has no `plutil`: the user's own command is written into it, and it runs
/// that or prints nothing.
package enum StatusLineScript {
    /// Name of the script in the hooks folder.
    static let fileName = "statusline"

    /// The script inside `folder`.
    package static func path(in folder: URL) -> URL {
        folder.appending(path: WorktreeHooks.folderName, directoryHint: .isDirectory)
            .appending(path: fileName, directoryHint: .notDirectory)
    }

    /// How long a post to Drakkar may take, in seconds: Drakkar answers within milliseconds unless it is stuck.
    static let answerLimit = 2

    /// Writes the script into `folder`, replacing the one of an earlier launch.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's data folder.
    ///   - seconds: How long a post to Drakkar may take.
    /// - Returns: Its path.
    /// - Throws: ``AgentFileFailure`` when the script cannot be written.
    package static func write(in folder: URL, answerWithin seconds: Int = answerLimit) throws(AgentFileFailure) -> URL {
        let file = path(in: folder)
        try AgentFileFailure.write(Data(script(answerWithin: seconds).utf8), to: file, mode: 0o700)
        return file
    }

    /// The script, its post taking at most `seconds`.
    package static func script(answerWithin seconds: Int) -> String {
        script(
            about: #"""
                # Drakkar's statusLine for claude, written on every launch: the input goes to Drakkar's status bar,
                # and the statusLine of your Claude Code settings, read on every update, runs under the prompt.
                """#,
            own: #"""
                own=$(/usr/bin/plutil -extract statusLine.command raw -o - \
                  "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json" 2>/dev/null) || own=

                """#,
            answerWithin: seconds
        )
    }

    /// A line that posts its input in the background and runs the user's own command with the same input, or prints
    /// nothing; headers go on descriptor 3.
    ///
    /// - Parameters:
    ///   - about: The comment lines under the shebang.
    ///   - own: The lines that set `own` to the user's command, empty without one.
    ///   - seconds: How long a post to Drakkar may take.
    /// - Returns: The script.
    private static func script(about: String, own: String, answerWithin seconds: Int) -> String {
        #"""
        #!/bin/sh
        \#(about)
        [ -z "${\#(DrakkarEnvironment.statusLineNested)-}" ] || exit 0
        input=$(cat)
        \#(own)
        post() {
          [ -n "${\#(DrakkarEnvironment.hookURL)-}" ] || return 1
          printf '%s' "$input" | curl -s -f --connect-timeout 1 -m \#(seconds) -X POST -H 'Content-Type: application/json' \
            -K /dev/fd/3 --data-binary @- "${\#(DrakkarEnvironment.hookURL)%/*}\#(HookRoute.statusLine.rawValue)" 2>/dev/null 3<<DRAKKAR_HEADERS
        header = "\#(HookHeader.token): ${\#(DrakkarEnvironment.token)-}"
        header = "\#(HookHeader.agent): ${\#(DrakkarEnvironment.agentID)-}"
        DRAKKAR_HEADERS
        }

        post >/dev/null 2>&1 &
        if [ -n "$own" ]; then
          \#(DrakkarEnvironment.statusLineNested)=1
          export \#(DrakkarEnvironment.statusLineNested)
          printf '%s\n' "$input" | /bin/sh -c "$own"
        fi
        exit 0
        """#
    }

    /// The `statusLine` entry of the settings file: the script's path quoted for the shell.
    static func command(_ script: URL) -> String {
        WorktreeHooks.command(script)
    }

    /// A server's line: `own` is written into it, as a server has no `plutil` to read the user's settings.
    ///
    /// - Parameter own: The `statusLine` command of the user's own Claude Code there, `nil` without one.
    /// - Returns: The script.
    static func serverScript(own: String?) -> String {
        script(
            about: "# Drakkar's statusLine for claude on this server, written by drakkar-host.",
            own: "own=\(own.map(ClaudeHookSettings.command) ?? "''")\n",
            answerWithin: answerLimit
        )
    }
}
