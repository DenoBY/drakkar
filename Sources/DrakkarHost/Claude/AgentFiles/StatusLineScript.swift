import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `statusLine` command in Drakkar's `--settings`: a proxy that hands every update to Drakkar's status bar and
/// follows Settings › Agents › STATUS LINE for what shows under the prompt, so a new choice reaches running agents at
/// once.
///
/// On this Mac it reads the mode from Drakkar's `settings.json` (``ModeSetting``) and:
/// - **mine** runs the user's command from Claude Code's own `settings.json` with the same stdin and prints its
///   output unchanged;
/// - **off**, absent, or Mine without a command of the user's prints nothing.
///
/// In every mode the input goes to `POST /statusline` in the background, so it never holds up the user's line.
/// Requests carry the token and pane like the `SessionStart` hook (a curl config on descriptor 3, never in the
/// argument list) and give up after ``answerLimit`` seconds. POSIX `sh`; JSON is read with `/usr/bin/plutil`. The
/// user's `~/.claude` is only read.
///
/// A server's line (``serverScript(own:)``) has no `plutil` and no settings of Drakkar: the user's own command is
/// written into it, and it runs that or prints nothing.
package enum StatusLineScript {
    /// Name of the script in the hooks folder.
    static let fileName = "statusline"

    /// Where this Mac's line reads its mode on every update: a key of Drakkar's settings file one folder up from
    /// the script.
    package struct ModeSetting: Sendable, Hashable {
        /// The name of Drakkar's settings file.
        package var file: String
        /// The key of the mode in it.
        package var key: String

        package init(file: String, key: String) {
            self.file = file
            self.key = key
        }
    }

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
    ///   - mode: Where the line reads its mode.
    ///   - seconds: How long a post to Drakkar may take.
    /// - Returns: Its path.
    /// - Throws: ``AgentFileFailure`` when the script cannot be written.
    package static func write(
        in folder: URL,
        mode: ModeSetting,
        answerWithin seconds: Int = answerLimit
    ) throws(AgentFileFailure) -> URL {
        let file = path(in: folder)
        try AgentFileFailure.write(Data(script(mode: mode, answerWithin: seconds).utf8), to: file, mode: 0o700)
        return file
    }

    /// The script, its post taking at most `seconds`; it finds Drakkar's settings file one folder up from itself.
    package static func script(mode setting: ModeSetting, answerWithin seconds: Int) -> String {
        #"""
        #!/bin/sh
        # Drakkar's statusLine for claude, written on every launch: the input goes to Drakkar's status bar;
        # Settings > Agents > STATUS LINE picks whether your own line runs, read on every update.
        [ -z "${\#(DrakkarEnvironment.statusLineNested)-}" ] || exit 0
        input=$(cat)
        here=$(dirname "$0")
        mode=$(/usr/bin/plutil -extract \#(setting.key) raw -o - "$here/../\#(setting.file)" 2>/dev/null) || mode=
        own=
        if [ "$mode" = mine ]; then
          own=$(/usr/bin/plutil -extract statusLine.command raw -o - \
            "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json" 2>/dev/null) || own=
        fi

        post() {
          [ -n "${\#(DrakkarEnvironment.hookURL)-}" ] || return 1
          printf '%s' "$input" | curl -s -f --connect-timeout 1 -m \#(seconds) -X POST -H 'Content-Type: application/json' \
            -K /dev/fd/3 --data-binary @- "${\#(DrakkarEnvironment.hookURL)%/*}\#(HookRequest.Route.statusLine.rawValue)" 2>/dev/null 3<<DRAKKAR_HEADERS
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

    /// A server's line, in POSIX `sh` and `curl` as the hooks.
    ///
    /// It posts its input to the host's `/statusline` in the background and runs `own` with the same input, or prints
    /// nothing; headers go on descriptor 3.
    ///
    /// - Parameter own: The `statusLine` command of the user's own Claude Code there, `nil` without one.
    /// - Returns: The script.
    static func serverScript(own: String?) -> String {
        let quotedOwn = own.map(ClaudeHookSettings.command) ?? "''"
        return #"""
            #!/bin/sh
            # Drakkar's statusLine for claude on this server, written by drakkar-host.
            [ -z "${\#(DrakkarEnvironment.statusLineNested)-}" ] || exit 0
            input=$(cat)
            own=\#(quotedOwn)
            post() {
              [ -n "${\#(DrakkarEnvironment.hookURL)-}" ] || return 1
              printf '%s' "$input" | curl -s -f --connect-timeout 1 -m \#(answerLimit) -X POST -H 'Content-Type: application/json' \
                -K /dev/fd/3 --data-binary @- "${\#(DrakkarEnvironment.hookURL)%/*}/statusline" 2>/dev/null 3<<DRAKKAR_HEADERS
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
}
