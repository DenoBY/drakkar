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
        if let model = request.model {
            guard !model.isEmpty, !model.hasPrefix("-") else {
                throw AgentHeadlessRefusal(
                    cause: .unusableValue,
                    description: "This model's name can't be used: \(model)"
                )
            }
            options += ["--model", model]
        }
        for (name, server) in servers.sorted(by: { $0.key < $1.key }) {
            options += CodexConfig.option("mcp_servers.\(name)", server.settings)
        }
        return try arguments(resuming: request.resumeSessionID, options: options)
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
