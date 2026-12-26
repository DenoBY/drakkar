/// The sandbox alone holds a run, on every start: a resumed session restores none of it.
package struct CodexRunFrame: Sendable, Hashable {
    private static let profile = "drakkar"
    /// Codex's own ways past the frame, or into a run nobody watches.
    private static let featuresOff = [
        "hooks", "apps", "plugins", "goals", "browser_use", "computer_use", "image_generation", "daemon_auto_start",
    ]

    package var writable: [String] = []
    package var hidden: [String] = []
    package var reachesNetwork = false
    package var hiddenVariables: [String] = []

    package init(
        writable: [String] = [],
        hidden: [String] = [],
        reachesNetwork: Bool = false,
        hiddenVariables: [String] = []
    ) {
        self.writable = writable
        self.hidden = hidden
        self.reachesNetwork = reachesNetwork
        self.hiddenVariables = hiddenVariables
    }

    package var options: [String] {
        let access = [(":root", "read")] + writable.map { ($0, "write") } + hidden.map { ($0, "deny") }
        let files = access.map { "\(CodexConfig.text($0.0))=\(CodexConfig.text($0.1))" }.joined(separator: ",")
        return CodexConfig.option(
            "permissions",
            "{\(Self.profile)={filesystem={\(files)},network={enabled=\(reachesNetwork)}}}"
        )
            + CodexConfig.option("default_permissions", CodexConfig.text(Self.profile))
            + CodexConfig.option("approval_policy", CodexConfig.text("never"))
            + Self.apart(hiddenVariables: hiddenVariables)
    }

    /// The options of a run whose commands only read this machine, for a session a terminal may go on with.
    ///
    /// The session keeps its permissions: a terminal could not open one with a profile of its own, and in one that never
    /// asks it could not change a file. `codex exec` itself refuses whatever would be asked.
    package static func readOnly(hiddenVariables: [String]) -> [String] {
        CodexPermissionMode.manual.serverOptions + ["--approvals-reviewer", "user"]
            + apart(hiddenVariables: hiddenVariables)
    }

    private static func apart(hiddenVariables: [String]) -> [String] {
        ["--ignore-user-config", "--ignore-rules"]
            + CodexConfig.option(
                "shell_environment_policy",
                "{exclude=\(CodexConfig.list(hiddenVariables.sorted()))}"
            )
            + featuresOff.flatMap { CodexConfig.option("features.\($0)", "false") }
    }
}
