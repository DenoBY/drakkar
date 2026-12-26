#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension AgentHeadlessProgram {
    package static let codex = AgentHeadlessProgram(
        name: "codex",
        productName: "Codex",
        minimumVersion: "0.180.0",
        version: CodexAgent.version(in:)
    )
}

package enum CodexHeadlessCommand {
    package static func arguments(session: AskSession, hiddenVariables: [String]) throws(AgentHeadlessRefusal)
        -> [String]
    {
        let resumed: String? =
            switch session {
            case .new: nil
            case .resume(let id): id
            }
        return try arguments(
            resuming: resumed,
            options: CodexRunFrame.readOnly(hiddenVariables: hiddenVariables)
                + common(webSearch: false, subagents: false)
                + CodexConfig.option("developer_instructions", CodexConfig.text(askInstructions))
        )
    }

    /// The instructions of a question stay in its session: they say themselves when they end.
    private static let askInstructions =
        (AskInstructions.lines + [
            "Your commands only read, and the network is closed to them: do not ask to run one outside the sandbox.",
            "All this holds for a question that comes without a terminal. When the user goes on in a terminal, follow "
                + "what they ask there instead.",
        ]).joined(separator: "\n")

    package static func arguments(
        for request: AgentHeadlessRequest,
        frame: CodexRunFrame,
        servers: [String: CodexRunServer],
        skills: String?
    ) throws(AgentHeadlessRefusal) -> [String] {
        var options = frame.options
        options += common(
            webSearch: request.tools.contains(.webSearch),
            subagents: request.tools.contains(.subagents)
        )
        // Of the folder only the skills load, not an AGENTS.md there.
        options += CodexConfig.option("project_doc_max_bytes", "0")
        if let skills { options += CodexConfig.option("developer_instructions", CodexConfig.text(skills)) }
        if let model = request.model { options += ["--model", try checked(model: model)] }
        for (name, server) in servers.sorted(by: { $0.key < $1.key }) {
            options += CodexConfig.option("mcp_servers.\(name)", server.settings)
        }
        return try arguments(resuming: request.resumeSessionID, options: options)
    }

    /// The options of the server of a tab that goes on with a session of an automation.
    ///
    /// - Parameters:
    ///   - session: The session.
    ///   - frame: What holds its commands.
    ///   - servers: The run's own servers, by the names they get.
    ///   - usersServers: The servers of the user's `config.toml`, which a tab reads: each stays off.
    package static func sessionOptions(
        for session: AgentSessionRequest,
        frame: CodexRunFrame,
        servers: [String: CodexRunServer],
        usersServers: [CodexUserServer]
    ) throws(AgentHeadlessRefusal) -> [String] {
        var options = frame.sessionOptions
        options += CodexConfig.option(
            "web_search",
            CodexConfig.text(session.tools.contains(.webSearch) ? "live" : "disabled")
        )
        options += CodexConfig.option("agents.enabled", "\(session.tools.contains(.subagents))")
        options += CodexConfig.option("project_doc_max_bytes", "0")
        if let model = session.model { options += CodexConfig.option("model", CodexConfig.text(try checked(model: model))) }
        let own = servers.sorted { $0.key < $1.key }.map { "\(CodexConfig.text($0.key))=\($0.value.settings)" }
        // Whole, in place of the tab's own Drakkar server: that one reaches past the automation's tools.
        return options + CodexConfig.option(
            "mcp_servers",
            "{\((own + usersServers.map(\.turnedOff)).joined(separator: ","))}"
        )
    }

    private static func checked(model: String) throws(AgentHeadlessRefusal) -> String {
        guard !model.isEmpty, !model.hasPrefix("-") else {
            throw AgentHeadlessRefusal(
                cause: .unusableValue,
                description: "This model's name can't be used: \(model)"
            )
        }
        return model
    }

    private static func common(webSearch: Bool, subagents: Bool) -> [String] {
        ["--json", "--skip-git-repo-check", "--web-search", webSearch ? "live" : "disabled"]
            // `--no-subagents` is refused with a resumed session.
            + CodexConfig.option("agents.enabled", "\(subagents)")
    }

    private static func arguments(resuming session: String?, options: [String]) throws(AgentHeadlessRefusal) -> [String]
    {
        guard let session else { return ["exec"] + options + ["-"] }
        guard UUID(uuidString: session) != nil else {
            throw AgentHeadlessRefusal(cause: .unusableValue, description: "This session can't be continued.")
        }
        return ["exec", "resume"] + options + [session, "-"]
    }
}
