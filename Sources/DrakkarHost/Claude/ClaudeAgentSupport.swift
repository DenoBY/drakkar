import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The files a server's agents start with, in the host's `support/` folder: the settings file of `--settings` with
/// Drakkar's status hooks, and the status line command it names.
///
/// Written each time the daemon starts listening for hooks: the port may have changed. They hold no secret: the
/// token reaches the hooks through `DRAKKAR_TOKEN`.
package enum ClaudeAgentSupport {
    /// The settings file of `claude --settings`.
    package static let settingsName = "claude-hooks.json"
    /// The status line command.
    package static let statusLineName = "statusline"
    /// How long the status line waits for the host's line, in seconds: Claude Code waits for the line.
    static let answerLimit = 2

    /// Writes both files into `support`.
    ///
    /// - Parameters:
    ///   - hookURL: Where the hooks post, `http://127.0.0.1:<port>/hook`.
    ///   - support: The host's `support/` folder.
    ///   - user: The user's own Claude Code on the server, found as it finds itself: a `statusLine` command in its
    ///     `settings.json` is what the line runs, as Mine does on the Mac; without one it prints Drakkar's line.
    /// - Returns: The settings file, for `--settings`.
    /// - Throws: When a file cannot be written, in the C library's words.
    @discardableResult
    package static func write(hookURL: String, in support: URL, user: ClaudeFolders) throws -> URL {
        let statusLine = support.appending(path: statusLineName, directoryHint: .notDirectory)
        let own = (try? StoredFile.read(user.settings)).flatMap { $0 }.flatMap(Self.statusLineCommand(in:))
        try StoredFile.write(Data(script(own: own).utf8), to: statusLine, mode: 0o700)
        let file = ClaudeHookSettings.File(
            hooks: ClaudeHookSettings.statusHooks(hookURL: hookURL),
            statusLine: ClaudeHookSettings.StatusLine(
                command: ClaudeHookSettings.command(statusLine.path(percentEncoded: false))
            )
        )
        let settings = support.appending(path: settingsName, directoryHint: .notDirectory)
        try StoredFile.write(file.json, to: settings)
        return settings
    }

    /// The `statusLine.command` of a Claude Code settings file, `nil` when it names none.
    static func statusLineCommand(in data: Data) -> String? {
        guard let settings = try? JSONDecoder().decode(JSONValue.self, from: data),
            let command = settings.value(atPath: "statusLine.command")?.stringValue, !command.isEmpty
        else { return nil }
        return command
    }

    /// The status line script, in POSIX `sh` and `curl` as the hooks.
    ///
    /// It posts its input to the host's `/statusline` and prints the answer, or runs `own` with the same input and
    /// posts in the background; headers go on descriptor 3.
    static func script(own: String?) -> String {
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
            if [ -n "$own" ]; then
              post >/dev/null 2>&1 &
              \#(DrakkarEnvironment.statusLineNested)=1
              export \#(DrakkarEnvironment.statusLineNested)
              printf '%s\n' "$input" | /bin/sh -c "$own"
            elif line=$(post); then
              printf '%s\n' "$line"
            fi
            exit 0

            """#
    }
}
