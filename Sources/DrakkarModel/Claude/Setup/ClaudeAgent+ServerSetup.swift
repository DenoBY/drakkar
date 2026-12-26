extension ClaudeAgent {
    package var serverSetup: AgentServerSetup? {
        AgentServerSetup(
            signInWays: [
                AgentSignInWay(
                    .account,
                    title: "Claude account",
                    note: "Sign in to claude.ai on this Mac, paste the code. Everything works, Remote Control and "
                        + "connectors too. Claude Code keeps the sign-in fresh by itself.",
                    paste: .init(label: "Code", prompt: "Paste the code claude.ai shows", isSecret: false)
                ),
                AgentSignInWay(
                    .token,
                    title: "Token from this Mac",
                    note: "claude setup-token: a year without signing in; Drakkar warns before it ends. Model requests "
                        + "only — no Remote Control, no claude.ai connectors.",
                    paste: .init(
                        label: "Token",
                        prompt: "sk-ant-oat01-…",
                        isSecret: true,
                        command: "claude setup-token"
                    )
                ),
                AgentSignInWay(
                    .apiKey,
                    title: "API key",
                    note: "Billed per use in the Console, even if you have a subscription.",
                    paste: .init(label: "Key", prompt: "sk-ant-api03-…", isSecret: true)
                ),
            ],
            statusCommand: "claude auth status",
            source: "claude.ai",
            tools: ["curl"],
            muslTools: ["bash", "curl", "rg"],
            muslPackages: ["libgcc", "libstdc++"]
        )
    }
}
