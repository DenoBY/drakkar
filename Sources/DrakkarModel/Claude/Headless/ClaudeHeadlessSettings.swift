#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `--settings` of a run without a terminal, which ``ClaudeHeadlessProgram/minimumVersion`` is the first
/// version to know whole.
///
/// Permission rules hold `claude`'s own file tools, not what a command writes: `echo > <project>/f`, or
/// `git log --output=<path>` under the rule of `git log`, goes anywhere. So a run with commands also runs them in
/// `claude`'s sandbox, which lets them write only in the data folder and temporary folders.
package enum ClaudeHeadlessSettings {
    /// What `claude` may read from its working directory, which a command must not create mid-run either.
    private static let claudeOwnNames = ["CLAUDE.md", ".claude", "AGENTS.md"]
    /// Characters a sandbox path does not keep as they are: glob characters make it a pattern that may not match
    /// itself, and quotes or line breaks go into the sandbox's profile.
    static let unusableCharacters = ScalarSet(charactersIn: "*?[]{}\"\\").union(.controlCharacters)

    /// Returns the settings of `request` as JSON text.
    ///
    /// - Parameters:
    ///   - request: What the agent gets.
    ///   - place: The folders of `request`.
    ///   - folderEntries: The names in `place.folder`, `nil` when it can't be read.
    ///   - env: The variables the settings put over the run's environment: the proxy Drakkar sets, its password in,
    ///     so the text then goes into a file, never on the command line; empty for none.
    /// - Returns: The text for `--settings`.
    /// - Throws: ``AgentHeadlessRefusal`` with `.unusableFolder` when commands are on and the folders can't be
    ///   named to the sandbox exactly.
    package static func text(
        for request: AgentHeadlessRequest,
        place: ClaudeHeadlessPlace,
        folderEntries: [String]?,
        env: [String: String] = [:]
    ) throws(AgentHeadlessRefusal) -> String {
        var settings = Settings()
        if !env.isEmpty { settings.env = env }
        if request.tools.contains(where: \.runsCommands) {
            settings.sandbox = try sandbox(of: place, folderEntries: folderEntries)
        }
        return try encoded(settings)
    }

    /// `settings` as JSON text for `--settings`.
    static func encoded(_ settings: Settings) throws(AgentHeadlessRefusal) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(settings), let text = String(bytes: data, encoding: .utf8) else {
            throw AgentHeadlessRefusal(cause: .filesNotWritten, description: "The run's settings could not be written.")
        }
        return text
    }

    /// A sandbox that lets commands write in `place.data` and nowhere else of the folder and the project.
    ///
    /// A denied folder beats an allowed one inside it, and so does a pattern for the folder's entries: so the deny
    /// names each entry but the data folder, and the automation's own files even before they exist, which the next
    /// run would read. Another new file at the folder's root stays writable; it changes the folder's hash, so the
    /// next step waits for Allow.
    private static func sandbox(of place: ClaudeHeadlessPlace, folderEntries: [String]?) throws(AgentHeadlessRefusal)
        -> Sandbox
    {
        guard PathText.parent(of: place.data) == place.folder else {
            throw refusal(
                "The agent's commands can't be limited to its data folder: it is not right inside the folder."
            )
        }
        let dataName = PathText.lastPart(of: place.data)
        let reserved = [Automation.fileName, Automation.promptFileName, AgentHeadlessRequest.skillsFolderName]
        guard let names = folderEntries else { throw refusal("The automation's folder can't be read.") }
        var denied = Set(names + reserved + claudeOwnNames)
        denied.remove(dataName)
        var deniedPaths = denied.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
            .map { PathText.appending($0, to: place.folder) }
        if let project = place.project { deniedPaths.append(project) }
        for path in deniedPaths + [place.data] where path.unicodeScalars.contains(where: unusableCharacters.contains) {
            throw refusal(
                "The agent's commands can't be limited to its data folder: this path has one of * ? [ ] { } \" \\ "
                    + "or a line break: \(path)"
            )
        }
        return Sandbox(filesystem: .init(denyWrite: deniedPaths, allowWrite: [place.data]))
    }

    private static func refusal(_ description: String) -> AgentHeadlessRefusal {
        AgentHeadlessRefusal(cause: .unusableFolder, description: description)
    }

    struct Settings: Encodable {
        var permissions = Permissions()
        var sandbox: Sandbox?
        var env: [String: String]?
    }

    /// Reading and writing outside the run's folders, blocked for the tools of `claude` and inside the sandbox.
    struct Permissions: Encodable {
        var blockReadsOutsideWorkingDirectories = true
        var blockWritesOutsideWorkingDirectories = true
    }

    struct Sandbox: Encodable {
        var enabled = true
        /// A run with commands and no sandbox would run them unconfined: it fails to start instead.
        var failIfUnavailable = true
        /// No retry outside the sandbox.
        var allowUnsandboxedCommands = false
        /// `true` would allow every command, and widen `bash(<command>)` to any.
        var autoAllowBashIfSandboxed = false
        var filesystem: Filesystem
        /// Commands reach any address, as without the sandbox; `ssh` and what goes over it ignore the proxy and
        /// fail, so a host is reached through a connection.
        ///
        /// `nil` leaves `claude`'s own default.
        var network: Network? = Network()
    }

    /// Plain absolute paths, not the `//` of permission rules.
    struct Filesystem: Encodable {
        var denyWrite: [String]
        var allowWrite: [String]
    }

    struct Network: Encodable {
        var allowedDomains = ["*"]
    }
}
