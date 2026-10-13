import Testing

@testable import DrakkarServices

@Suite("SessionEnvironment")
struct SessionEnvironmentTests {
    @Test("drops the markers of a foreign session and keeps the user's variables")
    func dropsSessionMarkers() {
        let environment = [
            "CLAUDECODE": "1", "CLAUDE_PID": "42", "CLAUDE_CODE_CHILD_SESSION": "1",
            "CLAUDE_CODE_SESSION_ID": "abc", "CLAUDE_CODE_ENTRYPOINT": "cli",
            "CLAUDE_CODE_EXECPATH": "/bin/claude", "CLAUDE_CODE_MESSAGING_TOKEN": "t",
            "PATH": "/usr/bin", "HOME": "/Users/x", "ANTHROPIC_API_KEY": "k",
            "CLAUDE_EFFORT": "high", "CLAUDE_CONFIG_DIR": "/c", "CLAUDE_CODE_USE_BEDROCK": "1",
            "CLAUDE_CODE_OAUTH_TOKEN": "o", "DRAKKAR_AGENT_ID": "a",
        ]
        #expect(
            SessionEnvironment.cleaned(environment) == [
                "PATH": "/usr/bin", "HOME": "/Users/x", "ANTHROPIC_API_KEY": "k",
                "CLAUDE_EFFORT": "high", "CLAUDE_CONFIG_DIR": "/c", "CLAUDE_CODE_USE_BEDROCK": "1",
                "CLAUDE_CODE_OAUTH_TOKEN": "o", "DRAKKAR_AGENT_ID": "a",
            ]
        )
    }
}
