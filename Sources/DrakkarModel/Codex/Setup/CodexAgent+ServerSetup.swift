extension CodexAgent {
    package var serverSetup: AgentServerSetup? {
        AgentServerSetup(
            signInWays: [
                AgentSignInWay(
                    .account,
                    title: "ChatGPT account",
                    note: "Enter a code in the browser on this Mac. Uses your ChatGPT plan.",
                    paste: nil
                ),
                AgentSignInWay(
                    .apiKey,
                    title: "API key",
                    note: "Billed per use on the OpenAI Platform, even if you have a subscription.",
                    paste: .init(label: "Key", prompt: "sk-…", isSecret: true)
                ),
            ],
            statusCommand: "codex login status",
            source: "npmjs.org",
            // The script of a tab is bash.
            tools: ["bash", "curl"],
            muslTools: ["bash", "curl"]
        )
    }
}
