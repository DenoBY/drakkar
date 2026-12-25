import DrakkarModel
import Testing

@Suite("What a connection's server starts with")
struct MCPServersTests {
    private let sessions = AgentDefinitions.known.sessionVariables

    @Test func aStdioServerIsFilledInItsCommandArgumentsAndEnv() {
        let server = MCPStdioServer(
            command: "${C}-mcp",
            args: ["--token", "${T}"],
            env: ["KEY": "${T}", "LEVEL": "1"]
        )
        let filled = server.filled(with: ["C": "logs", "T": "s3cret", "OTHER": "o"])
        #expect(
            filled
                == MCPStdioServer(
                    command: "logs-mcp",
                    args: ["--token", "s3cret"],
                    env: ["KEY": "s3cret", "LEVEL": "1"]
                )
        )
    }

    @Test func anHTTPServerIsFilledInItsURLAndHeaders() {
        let server = MCPHTTPServer(url: "https://${HOST}/mcp", headers: ["Authorization": "Bearer ${T}"])
        let filled = server.filled(with: ["HOST": "tracker.example", "T": "t1"])
        #expect(filled == MCPHTTPServer(url: "https://tracker.example/mcp", headers: ["Authorization": "Bearer t1"]))
    }

    @Test func aServersEnvironmentHasNoneOfDrakkarsOwn() {
        let server = MCPStdioServer(command: "c", env: ["KEY": "value", "PATH": "/own"])
        let base = [
            DrakkarEnvironment.token: "secret", DrakkarEnvironment.agentID: "1", DrakkarEnvironment.supportFolder: "/s",
            "PATH": "/usr/bin", "HOME": "/h",
        ]
        #expect(
            server.environment(over: base, sessions: sessions, proxy: nil) == [
                "KEY": "value", "PATH": "/own", "HOME": "/h",
            ]
        )
    }

    @Test func aServerKeepsADrakkarVariableItsConfigNames() {
        let server = MCPStdioServer(command: "c", env: [DrakkarEnvironment.agentID: "its-own"])
        let environment = server.environment(over: [DrakkarEnvironment.agentID: "pane"], sessions: sessions, proxy: nil)
        #expect(environment == [DrakkarEnvironment.agentID: "its-own"])
    }

    @Test func aServerGetsNoneOfTheSecretsTheUsersShellExportsOnlyThoseItsConfigNames() {
        let server = MCPStdioServer(command: "c", env: ["GITHUB_TOKEN": "its-own"])
        let base = [
            "GITHUB_TOKEN": "the-users", "NPM_TOKEN": "the-users", "DB_PASSWORD": "the-users",
            "DEPLOY_KEY": "the-users", "PATH": "/usr/bin", "HTTPS_PROXY": "http://proxy",
        ]
        let environment = server.environment(over: base, sessions: sessions, proxy: nil)
        #expect(environment == ["GITHUB_TOKEN": "its-own", "PATH": "/usr/bin", "HTTPS_PROXY": "http://proxy"])
    }

    @Test func aServerGetsTheProxyOfTheAgentsOverTheShellsWithItsSignInAndLoopbackLetBy() {
        let proxy = AgentProxy(address: "http://p.example:1", user: "u", password: "s3", bypass: "corp.test")
        let environment = MCPStdioServer(command: "c")
            .environment(over: ["HTTPS_PROXY": "http://shell", "HOME": "/h"], sessions: sessions, proxy: proxy)
        #expect(environment == proxy.variables.merging(["HOME": "/h"]) { own, _ in own })
        #expect(environment["https_proxy"] == "http://u:s3@p.example:1")
        #expect(environment["NO_PROXY"] == "corp.test,127.0.0.1,localhost")
    }

    @Test func aProxyTheServersConfigNamesWinsInBothSpellings() {
        let server = MCPStdioServer(command: "c", env: ["HTTPS_PROXY": "http://own"])
        let environment = server.environment(
            over: [:],
            sessions: sessions,
            proxy: AgentProxy(address: "http://p.example:1")
        )
        #expect(environment["HTTPS_PROXY"] == "http://own")
        #expect(environment["https_proxy"] == nil)
        #expect(environment["HTTP_PROXY"] == "http://p.example:1")
    }

    @Test func aServerGetsNoneOfWhatTheAgentSignsInWith() {
        let signIn = [
            "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY",
            "AWS_SESSION_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN", "GOOGLE_APPLICATION_CREDENTIALS",
        ]
        var base = Dictionary(uniqueKeysWithValues: signIn.map { ($0, "sign-in") })
        base["HOME"] = "/h"
        #expect(MCPStdioServer(command: "c").environment(over: base, sessions: sessions, proxy: nil) == ["HOME": "/h"])
    }

    @Test func aServerGetsNoneOfTheAgentsSessionOrTheWorkspacesVariables() {
        let base = [
            "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli", WorkspaceEnvironment.port: "41040",
            WorkspaceEnvironment.workspace: "ws-1", "HOME": "/h",
        ]
        #expect(MCPStdioServer(command: "c").environment(over: base, sessions: sessions, proxy: nil) == ["HOME": "/h"])
    }
}
