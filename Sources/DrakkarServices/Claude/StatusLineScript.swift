import DrakkarCore
import Foundation

/// The `statusLine` command in Drakkar's `--settings`: a proxy that follows Settings › Agents › STATUS
/// LINE on every update, so a new choice reaches running agents at once.
///
/// It reads the mode from Drakkar's `settings.json` (key `claudeStatusLine`; absent means Mine when
/// Claude Code's own `settings.json` names a `statusLine` command, Drakkar otherwise) and:
/// - **drakkar** prints the line `POST /statusline` answers; without an answer, the model name alone;
/// - **mine** runs the user's command with the same stdin and prints its output unchanged;
/// - **off** prints nothing.
///
/// In every mode the input also goes to `POST /statusline`, for the context meter in the sidebar: in
/// the background for Mine and Off, so it never holds up the user's line. Requests carry the token
/// and pane like the `SessionStart` hook (a curl config on descriptor 3, never in the argument list)
/// and give up after ``answerLimit`` seconds; a Drakkar that is gone or stuck costs nothing but the
/// Drakkar line. POSIX `sh`; JSON is read with `/usr/bin/plutil`. The user's `~/.claude` is only read.
package enum StatusLineScript {
    /// Name of the script in the hooks folder.
    static let fileName = "statusline"
    /// Set while the user's command runs, so a user's line that is this proxy cannot call itself.
    static let nestedVariable = "DRAKKAR_STATUS_LINE_NESTED"

    /// The script inside `folder`.
    package static func path(in folder: AppSupportFolder) -> URL {
        folder.url.appending(path: WorktreeHooks.folderName, directoryHint: .isDirectory)
            .appending(path: fileName, directoryHint: .notDirectory)
    }

    /// How long the proxy waits for Drakkar's answer, in seconds: Claude Code waits for the line, and
    /// Drakkar answers within milliseconds unless it is stuck.
    static let answerLimit = 2

    /// Writes the script into `folder`, replacing the one of an earlier launch.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's data folder.
    ///   - seconds: How long the proxy waits for Drakkar's answer.
    /// - Returns: Its path.
    /// - Throws: `PersistenceError.writeFailed`.
    package static func write(
        in folder: AppSupportFolder,
        answerWithin seconds: Int = answerLimit
    ) throws(PersistenceError) -> URL {
        let file = path(in: folder)
        try ShellIntegration.write(script(answerWithin: seconds), to: file, permissions: 0o700)
        return file
    }

    /// The script, waiting `seconds` for Drakkar's answer; it finds Drakkar's `settings.json` one
    /// folder up from itself.
    static func script(answerWithin seconds: Int) -> String {
        #"""
        #!/bin/sh
        # Drakkar's statusLine for claude, written on every launch: Settings > Agents > STATUS LINE picks
        # what it prints, read on every update.
        [ -z "${\#(nestedVariable)-}" ] || exit 0
        input=$(cat)
        here=$(dirname "$0")
        own=$(/usr/bin/plutil -extract statusLine.command raw -o - \
          "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json" 2>/dev/null) || own=
        mode=$(/usr/bin/plutil -extract \#(modeKey) raw -o - "$here/../\#(FileSettingsStore.fileName)" 2>/dev/null) || mode=
        case $mode in
          drakkar|off) ;;
          *) if [ -n "$own" ]; then mode=mine; else mode=drakkar; fi ;;
        esac

        post() {
          [ -n "${\#(ClaudeEnvironment.hookURL)-}" ] || return 1
          printf '%s' "$input" | curl -s -f --connect-timeout 1 -m \#(seconds) -X POST -H 'Content-Type: application/json' \
            -K /dev/fd/3 --data-binary @- "${\#(ClaudeEnvironment.hookURL)%/*}\#(Route.statusLine.rawValue)" 2>/dev/null 3<<DRAKKAR_HEADERS
        header = "\#(HookSettings.tokenHeader): ${\#(ClaudeEnvironment.token)-}"
        header = "\#(HookSettings.agentHeader): ${\#(ClaudeEnvironment.agentID)-}"
        DRAKKAR_HEADERS
        }

        case $mode in
          mine)
            post >/dev/null 2>&1 &
            \#(nestedVariable)=1
            export \#(nestedVariable)
            printf '%s\n' "$input" | /bin/sh -c "$own"
            ;;
          off)
            post >/dev/null 2>&1 &
            ;;
          *)
            if line=$(post); then
              printf '%s\n' "$line"
            else
              printf '%s' "$input" | /usr/bin/plutil -extract model.display_name raw -o - - 2>/dev/null
            fi
            ;;
        esac
        exit 0
        """#
    }

    /// The key of the mode in Drakkar's `settings.json`.
    static let modeKey = Settings.statusLineKey(of: .claude)

    /// The `statusLine` entry of the settings file: the script's path quoted for the shell.
    static func command(_ script: URL) -> String {
        WorktreeHooks.command(script)
    }
}
