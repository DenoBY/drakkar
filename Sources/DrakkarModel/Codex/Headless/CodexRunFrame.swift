/// The sandbox alone holds a run, on every start: a resumed session restores none of it.
package struct CodexRunFrame: Sendable, Hashable {
    private static let profile = "drakkar"
    private static let hooks = "hooks"
    /// Codex's own ways past the frame, or into a run nobody watches.
    private static let featuresOff = [
        "apps", "plugins", "goals", "browser_use", "computer_use", "image_generation", "daemon_auto_start",
    ]

    package var readable: [String] = []
    package var writable: [String] = []
    package var hidden: [String] = []
    package var reachesNetwork = false
    package var hiddenVariables: [String] = []
    /// The options of the hook that checks each command (``CodexCommandCheck``); `nil` lets the sandbox alone hold them.
    package var commandCheck: [String]?

    package init(
        readable: [String] = [],
        writable: [String] = [],
        hidden: [String] = [],
        reachesNetwork: Bool = false,
        hiddenVariables: [String] = [],
        commandCheck: [String]? = nil
    ) {
        self.readable = readable
        self.writable = writable
        self.hidden = hidden
        self.reachesNetwork = reachesNetwork
        self.hiddenVariables = hiddenVariables
        self.commandCheck = commandCheck
    }

    /// The options of the server of a tab that goes on with a session of a run: the same frame, but out of it the agent
    /// may ask the user.
    ///
    /// The session opens only with a profile of the name it was saved with. Drakkar's own hooks tell of the tab.
    package var sessionOptions: [String] {
        access + CodexConfig.option("approval_policy", CodexConfig.text("on-request"))
            // Codex may let a subagent of its own answer otherwise.
            + CodexConfig.option("approvals_reviewer", CodexConfig.text("user"))
            + Self.commands(without: hiddenVariables) + Self.features(hooks: true)
    }

    package var options: [String] {
        access + CodexConfig.option("approval_policy", CodexConfig.text("never"))
            + Self.apart(hiddenVariables: hiddenVariables, runsHooks: commandCheck != nil)
            + (commandCheck ?? [])
    }

    private var access: [String] {
        let access =
            [(":minimal", "read")] + readable.map { ($0, "read") } + writable.map { ($0, "write") }
            + hidden.map { ($0, "deny") }
        let files = access.map { "\(CodexConfig.text($0.0))=\(CodexConfig.text($0.1))" }.joined(separator: ",")
        return CodexConfig.option(
            "permissions",
            "{\(Self.profile)={filesystem={\(files)},network={enabled=\(reachesNetwork)}}}"
        )
            + CodexConfig.option("default_permissions", CodexConfig.text(Self.profile))
    }

    /// The options of a run whose commands only read this machine, for a session a terminal may go on with.
    ///
    /// The session keeps its permissions: a terminal could not open one with a profile of its own, and in one that never
    /// asks it could not change a file. `codex exec` itself refuses whatever would be asked.
    package static func readOnly(hiddenVariables: [String]) -> [String] {
        CodexPermissionMode.manual.serverOptions + ["--approvals-reviewer", "user"]
            + apart(hiddenVariables: hiddenVariables, runsHooks: false)
    }

    private static func apart(hiddenVariables: [String], runsHooks: Bool) -> [String] {
        ["--ignore-user-config", "--ignore-rules"] + commands(without: hiddenVariables) + features(hooks: runsHooks)
    }

    private static func commands(without hiddenVariables: [String]) -> [String] {
        CodexConfig.option(
            "shell_environment_policy",
            "{exclude=\(CodexConfig.list(hiddenVariables.sorted()))}"
        )
    }

    private static func features(hooks runsHooks: Bool) -> [String] {
        CodexConfig.option("features.\(hooks)", "\(runsHooks)")
            + featuresOff.flatMap { CodexConfig.option("features.\($0)", "false") }
    }
}
