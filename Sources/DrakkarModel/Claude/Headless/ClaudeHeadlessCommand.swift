#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The folders of a run at their real paths, checked: permission rules compare real paths.
package struct ClaudeHeadlessPlace: Sendable, Hashable {
    package let folder: String
    package let data: String
    package let files: String
    package let project: String?

    /// Checks the folders of a run, given at their real paths.
    ///
    /// - Parameters:
    ///   - folder: The automation's folder.
    ///   - data: The folder the agent writes to.
    ///   - files: The folder of the run's own files.
    ///   - project: The folder the agent may read, `nil` for none.
    ///   - isFolder: Whether a path is a folder or a link to one.
    /// - Throws: ``AgentHeadlessRefusal`` with `.unusableFolder`.
    package init(
        folder: String,
        data: String,
        files: String,
        project: String?,
        isFolder: (String) -> Bool
    ) throws(AgentHeadlessRefusal) {
        self.folder = folder
        self.data = data
        self.files = files
        self.project = project
        guard isFolder(folder) else { throw Self.refusal("The automation's folder is gone.") }
        // A link in place of the folder fails here too: it resolves to somewhere else.
        guard PathKey.isStrictlyInside(data, folder) else {
            throw Self.refusal("The folder the agent writes to must be a real folder inside the automation's folder.")
        }
        guard !PathKey.isWithin(files, folder) else {
            throw Self.refusal("The files of a run must stay outside the automation's folder.")
        }
        // A rule reads the path as a pattern: a `*` would let the agent write in other folders.
        guard !data.unicodeScalars.contains(where: ScalarSet(charactersIn: "*?[]()\\").contains) else {
            throw Self.refusal("The agent can't be limited to its data folder: its path has one of * ? [ ] ( ) \\.")
        }
        if let project, !isFolder(project) {
            throw Self.refusal("The project's folder is gone: \(project)")
        }
    }

    private static func refusal(_ description: String) -> AgentHeadlessRefusal {
        AgentHeadlessRefusal(cause: .unusableFolder, description: description)
    }
}

/// The `claude` command line of a run without a terminal.
///
/// Every start names the whole set, resumes too: a resumed session restores none of it. The prompt goes through
/// stdin: a long one does not meet the limit of an argument list, one with a leading `-` is not read as an
/// option, and with nothing on stdin `claude` waits 3 s and warns.
package enum ClaudeHeadlessCommand {
    /// The tools of every run; only making them exist, what they may do is apart.
    ///
    /// `Glob` and `Grep` only read, and like `Read` only inside the run's folders: outside them the settings refuse
    /// them. `ToolSearch` only loads the description of a server's tool when the agent needs it: without it `claude`
    /// puts every tool of every server in the context up front, those the automation left off too. The rest exist
    /// only when the automation turns them on: once `Bash` exists, read-only commands run without any permission,
    /// even when only one command is turned on; `WebSearch` and `WebFetch` reach outside this Mac; `Agent` starts
    /// subagents, which get these same tools and rules.
    package static let baseTools = ["Read", "Edit", "Write", "Skill", "Glob", "Grep", "ToolSearch"]

    /// The `claude` name of the agent's own way to run commands.
    package static let shellTool = "Bash"
    /// The `claude` name of the tool that searches the web.
    package static let webSearchTool = "WebSearch"
    /// The `claude` name of the tool that fetches a web page.
    package static let webFetchTool = "WebFetch"
    /// The `claude` name of the tool that starts subagents.
    package static let subagentsTool = "Agent"

    /// Returns the arguments of a run.
    ///
    /// - Parameters:
    ///   - request: What the agent gets.
    ///   - place: The folders of `request`.
    ///   - folderEntries: The names in `place.folder`, `nil` when it can't be read; only a run with commands
    ///     needs them.
    ///   - mcpConfig: The path of the run's MCP config.
    ///   - plugin: The path of the run's plugin, `nil` when there are no skills.
    ///   - settingsFile: The run's settings in a file of its own, which a proxy's password keeps off the command line;
    ///     `nil` passes ``ClaudeHeadlessSettings/text(for:place:folderEntries:env:)`` without one as text.
    /// - Returns: The arguments.
    /// - Throws: ``AgentHeadlessRefusal`` with `.unusableValue` for a name that could read as an option.
    package static func arguments(
        for request: AgentHeadlessRequest,
        place: ClaudeHeadlessPlace,
        folderEntries: [String]?,
        mcpConfig: String,
        plugin: String?,
        settingsFile: String? = nil
    ) throws(AgentHeadlessRefusal) -> [String] {
        var arguments = ["-p", "--output-format", "stream-json", "--verbose", "--setting-sources", ""]
        arguments += ["--strict-mcp-config", ClaudeCommandLine.mcpConfigOption, mcpConfig]
        if let plugin { arguments += [ClaudeCommandLine.pluginDirOption, plugin] }
        arguments += ["--tools", tools(of: request).joined(separator: ",")]
        for rule in allowedTools(of: request, place: place) {
            arguments += [ClaudeCommandLine.allowedToolsOption, rule]
        }
        if let project = place.project { arguments += [ClaudeCommandLine.addDirOption, project] }
        arguments += [ClaudeCommandLine.permissionModeOption, "dontAsk", "--permission-prompts", "none"]
        if let settingsFile {
            arguments += [ClaudeCommandLine.settingsOption, settingsFile]
        } else {
            arguments += [
                ClaudeCommandLine.settingsOption,
                try ClaudeHeadlessSettings.text(for: request, place: place, folderEntries: folderEntries),
            ]
        }
        if let model = request.model { arguments += ["--model", try checkedModel(model)] }
        if let session = request.resumeSessionID { arguments += ["--resume", try checkedSession(session)] }
        return arguments
    }

    /// The tools that exist in a run.
    package static func tools(of request: AgentHeadlessRequest) -> [String] {
        tools(from: request.tools)
    }

    private static func tools(from tools: [AgentHeadlessTool]) -> [String] {
        var names = baseTools
        for name in tools.compactMap(ownTool(of:)) where !names.contains(name) {
            names.append(name)
        }
        return names
    }

    /// The `claude` tool `tool` needs to exist, `nil` for a server's tool, which its server brings.
    private static func ownTool(of tool: AgentHeadlessTool) -> String? {
        switch tool {
        case .shell, .command: shellTool
        case .webSearch: webSearchTool
        case .webFetch: webFetchTool
        case .subagents: subagentsTool
        case .mcp: nil
        }
    }

    /// Returns what a session in a terminal has of a run's arguments: nothing of the user's own settings, only the
    /// run's servers, skills and tools.
    ///
    /// It asks about permissions in the usual way, so it names no rule and no mode.
    ///
    /// - Parameters:
    ///   - tools: The tools the automation has on.
    ///   - files: The files the session's adapter wrote; `--mcp-config` takes several values, so an option must
    ///     follow.
    ///   - model: The model, which the adapter checked; `nil` for the agent's default.
    /// - Returns: The arguments.
    package static func sessionArguments(tools: [AgentHeadlessTool], files: AgentSessionFiles, model: String?)
        -> [String]
    {
        var arguments = ["--setting-sources", "", "--strict-mcp-config"]
        arguments += ["--tools", Self.tools(from: tools).joined(separator: ",")]
        if let model { arguments += ["--model", model] }
        if let plugin = files.plugin { arguments += [ClaudeCommandLine.pluginDirOption, plainPath(of: plugin)] }
        arguments += [ClaudeCommandLine.mcpConfigOption, plainPath(of: files.mcpConfig)]
        return arguments
    }

    /// The path without a trailing slash, as the agents record a folder.
    private static func plainPath(of url: URL) -> String {
        let path = url.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// The tools allowed without asking.
    ///
    /// Never a bare `Read` or `Edit`: a bare one allows every path.
    private static func allowedTools(of request: AgentHeadlessRequest, place: ClaudeHeadlessPlace) -> [String] {
        // Two slashes make the path absolute; `place.data` starts with the second.
        let dataRule = "Edit(/\(place.data)/**)"
        return request.tools.map(permissionName(of:)) + ["Skill", dataRule]
    }

    /// The `claude` rule that allows `tool`.
    private static func permissionName(of tool: AgentHeadlessTool) -> String {
        switch tool {
        case .shell: shellTool
        case .webSearch: webSearchTool
        // The bare name lets it fetch any address without asking.
        case .webFetch: webFetchTool
        case .subagents: subagentsTool
        // `<command> *` allows the bare command too. One glued on by `;`, `&&`, `|`, a redirect, `$( )` or a new
        // line is refused, as is reading outside the folders; the command's own options are not, such as
        // `git log --output=<any path>`.
        case .command(let command): "\(shellTool)(\(command) *)"
        case .mcp(let server, let tool): "mcp__\(mcpNamePart(server))__\(mcpNamePart(tool))"
        }
    }

    /// `name` as `claude` spells it in a tool's name: every character but letters, digits, `_` and `-` is `_`.
    ///
    /// A server's name goes in the `--mcp-config` this way too, so `primrose.landing` is `primrose_landing` there.
    package static func mcpNamePart(_ name: String) -> String {
        let allowed = ScalarSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        return String(String.UnicodeScalarView(name.unicodeScalars.map { allowed.contains($0) ? $0 : "_" }))
    }

    /// Returns the servers' names as general code knows them, by how `claude` spells them.
    package static func serverNames(of servers: some Sequence<String>) -> [String: String] {
        // Sorted, so that names a run refuses to hold together still read back the same way each time.
        Dictionary(servers.sorted().map { (mcpNamePart($0), $0) }) { first, _ in first }
    }

    /// Returns the name general code knows `name` by: `Bash` as `bash`, `Agent` as `subagents`,
    /// `mcp__logs__search` as `logs.search`, `mcp__primrose_landing__exec` as `primrose.landing.exec`.
    ///
    /// A refused command is `bash` whatever commands are turned on: the rule it missed can't be told.
    ///
    /// - Parameters:
    ///   - name: The name `claude` gives.
    ///   - servers: The servers' names by how `claude` spells them (``serverNames(of:)``); one it doesn't hold stays
    ///     as spelled.
    /// - Returns: The name.
    package static func neutralToolName(_ name: String, servers: [String: String] = [:]) -> String {
        switch name {
        case shellTool: return AgentHeadlessTool.shell.name
        case webSearchTool: return AgentHeadlessTool.webSearch.name
        case webFetchTool: return AgentHeadlessTool.webFetch.name
        case subagentsTool: return AgentHeadlessTool.subagents.name
        default: break
        }
        let prefix = "mcp__"
        guard name.hasPrefix(prefix) else { return name }
        let rest = name.dropFirst(prefix.count)
        guard let separator = rest.firstRange(of: "__") else { return name }
        let server = String(rest[..<separator.lowerBound])
        return "\(servers[server] ?? server).\(rest[separator.upperBound...])"
    }

    /// Returns the name of a model unless it would read as an option of the program.
    ///
    /// The automation's file holds it.
    ///
    /// - Throws: ``AgentHeadlessRefusal`` with `.unusableValue`.
    package static func checkedModel(_ model: String) throws(AgentHeadlessRefusal) -> String {
        guard !model.hasPrefix("-"), !model.isEmpty else {
            throw AgentHeadlessRefusal(cause: .unusableValue, description: "This model's name can't be used: \(model)")
        }
        return model
    }

    /// Returns the id of a session unless it would read as an option of the program.
    ///
    /// The record it comes from is a file an agent with a shell could change.
    private static func checkedSession(_ session: String) throws(AgentHeadlessRefusal) -> String {
        guard UUID(uuidString: session) != nil else {
            throw AgentHeadlessRefusal(cause: .unusableValue, description: "This session can't be continued.")
        }
        return session
    }
}

/// The environment of a run: whatever `claude` has, every stdio server it starts inherits.
package enum ClaudeHeadlessEnvironment {
    /// Variables of a surrounding session that ``ClaudeAgent/sessionVariables`` does not name.
    private static let surroundingSession: Set<String> = ["CLAUDE_EFFORT", "AI_AGENT"]
    /// What `claude` signs in with, which it needs whatever the name says.
    private static let signInPrefixes = ["ANTHROPIC_", "AWS_"]
    private static let signInNames: Set<String> = ["CLAUDE_CODE_OAUTH_TOKEN", "GOOGLE_APPLICATION_CREDENTIALS"]

    /// Returns what `request` gives the program.
    ///
    /// Drakkar's own variables, a workspace's, those of a session around it, those of the app's process and what
    /// the user's shell exports as secrets stay out. Loopback skips the proxy, as it does in panes: servers often
    /// listen there.
    ///
    /// - Parameters:
    ///   - request: The run.
    ///   - sessions: The variables of every agent's sessions, which a process started from a pane inherits.
    ///   - settings: What ``ClaudeSettingsEnvironment`` took from the user's settings; it wins over the shell's
    ///     values, as it does in `claude`.
    /// - Returns: The variables.
    package static func variables(
        of request: AgentHeadlessRequest,
        sessions: [SessionVariables],
        settings: [String: String] = [:]
    ) -> [String: String] {
        // The secrets the user turned on for it go in as they are, a name that reads as a secret too.
        let secrets = request.secrets.filter { !$0.key.hasPrefix("DRAKKAR_") }
        return variables(environment: request.environment, sessions: sessions, settings: settings)
            .merging(secrets) { _, secret in secret }
            .merging(request.marks) { _, mark in mark }
    }

    /// Returns what a run started from `environment` gives the program, as ``variables(of:sessions:settings:)``
    /// does without secrets and marks.
    package static func variables(
        environment: [String: String],
        sessions: [SessionVariables],
        settings: [String: String] = [:]
    ) -> [String: String] {
        var variables = SessionVariables.cleaned(environment, sessions: sessions).filter { !isLeftOut($0.key) }
        variables.merge(settings) { _, fromSettings in fromSettings }
        let noProxy = NoProxy.adding(NoProxy.loopbackHosts, to: [variables["NO_PROXY"], variables["no_proxy"]])
        variables["NO_PROXY"] = noProxy
        variables["no_proxy"] = noProxy
        return variables
    }

    private static func isLeftOut(_ name: String) -> Bool {
        name.hasPrefix("DRAKKAR_")
            || surroundingSession.contains(name)
            || AppProcessVariables.contains(name)
            || holdsSecret(name)
    }

    /// Returns whether `name` reads as a secret and is not one `claude` signs in with.
    package static func holdsSecret(_ name: String) -> Bool {
        !isSignIn(name) && SecretVariableName.matches(name)
    }

    /// Returns whether `name` changes how `claude` signs in, which folder it keeps or how it reaches the network.
    ///
    /// Its sign-in, its folder and backend switches and the proxy: a value of one from a connection would move the
    /// agent onto another account or setup.
    package static func isOwn(_ name: String) -> Bool {
        ClaudeSettingsTransfer.machineVariables.contains(name) || ClaudeSettingsEnvironment.proxyNames.contains(name)
            || ownPrefixes.contains { name.hasPrefix($0) }
    }

    /// The beginnings of the variables of its sign-in and of its own switches, `CLAUDE_CODE_USE_BEDROCK` among them.
    private static let ownPrefixes = ["ANTHROPIC_", "CLAUDE_CODE_"]

    /// Returns whether `name` is one of the variables `claude` signs in with.
    package static func isSignIn(_ name: String) -> Bool {
        signInNames.contains(name) || signInPrefixes.contains { name.hasPrefix($0) }
    }
}
