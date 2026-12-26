/// The sandbox alone holds a run, on every start: a resumed session restores none of it.
package struct CodexRunFrame: Sendable, Hashable {
    /// A session keeps the name of its profile, and Codex opens it only where a profile of that name is.
    package static let profile = "drakkar"
    #if canImport(Darwin)
        /// Codex opens it to every command of a profile with `:minimal`, for writing too (`seatbelt_scratch.rs`).
        ///
        /// `/private/var/tmp`, which it opens as well, stays so: the `/bin/bash` of macOS keeps its here-documents only there.
        private static let sharedTemporary = [
            // swiftlint:disable:next path_private - the sandbox takes real paths
            "/private/tmp"
        ]
    #else
        private static let sharedTemporary: [String] = []
    #endif

    package var readable: [String] = []
    package var writable: [String] = []
    package var hidden: [String] = []
    package var reachesNetwork = false
    package var hiddenVariables: [String] = []
    package var featuresOff: [String] = []
    /// The options of the hook that checks each command (``CodexCommandCheck``); `nil` lets the sandbox alone hold them.
    package var commandCheck: [String]?

    package init(
        readable: [String] = [],
        writable: [String] = [],
        hidden: [String] = [],
        reachesNetwork: Bool = false,
        hiddenVariables: [String] = [],
        featuresOff: [String] = [],
        commandCheck: [String]? = nil
    ) {
        self.readable = readable
        self.writable = writable
        self.hidden = hidden
        self.reachesNetwork = reachesNetwork
        self.hiddenVariables = hiddenVariables
        self.featuresOff = featuresOff
        self.commandCheck = commandCheck
    }

    /// The options of the server of a tab that goes on with a session of a run: the same frame, but out of it the agent
    /// may ask the user.
    package var sessionOptions: [String] {
        access + CodexConfig.option("approval_policy", CodexConfig.text("on-request"))
            // Codex may let a subagent of its own answer otherwise.
            + CodexConfig.option("approvals_reviewer", CodexConfig.text("user"))
    }

    package var options: [String] {
        access + CodexConfig.option("approval_policy", CodexConfig.text("never"))
            + ["--ignore-user-config", "--ignore-rules"] + Self.commands(without: hiddenVariables)
            + features(hooks: commandCheck != nil) + (commandCheck ?? [])
    }

    package var sandboxOptions: [String] { access + ["--permission-profile", Self.profile] }

    private var access: [String] {
        // Codex refuses a table with the same path twice.
        var named: Set<String> = []
        let opened = (writable.map { ($0, "write") } + readable.map { ($0, "read") })
            .filter { named.insert($0.0).inserted }
        let closed = hidden + Self.sharedTemporary.filter { !named.contains($0) }
        let access = [(":minimal", "read")] + opened + closed.map { ($0, "deny") }
        let files = access.map { "\(CodexConfig.text($0.0))=\(CodexConfig.text($0.1))" }.joined(separator: ",")
        return CodexConfig.option(
            "permissions",
            "{\(Self.profile)={filesystem={\(files)},network={enabled=\(reachesNetwork)}}}"
        )
            + CodexConfig.option("default_permissions", CodexConfig.text(Self.profile))
            // For a login shell Codex first reads its snapshot of the user's shell, which the frame closes: `sh` ends
            // there with no word, and the command never runs.
            + CodexConfig.option("allow_login_shell", "false")
    }

    static func commands(without hiddenVariables: [String]) -> [String] {
        CodexConfig.option(
            "shell_environment_policy",
            "{exclude=\(CodexConfig.list(hiddenVariables.sorted()))}"
        )
    }

    /// `-c features.<name>` refuses even some of the names Codex lists itself; `--disable` takes them all.
    func features(hooks runsHooks: Bool) -> [String] {
        CodexConfig.option("features.\(CodexRunFeatures.hooks)", "\(runsHooks)")
            + featuresOff.flatMap { ["--disable", $0] }
    }
}
