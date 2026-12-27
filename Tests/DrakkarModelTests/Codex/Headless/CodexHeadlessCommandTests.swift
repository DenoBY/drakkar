import DrakkarModel
import Foundation
import Testing

@Suite("Codex headless command")
struct CodexHeadlessCommandTests {
    private static let session = "01a2b15d-0663-7171-9758-3be6cbe5f27d"

    private static func request(
        tools: [AgentHeadlessTool] = [],
        model: String? = nil,
        resume: String? = nil
    ) -> AgentHeadlessRequest {
        AgentHeadlessRequest(
            folder: URL(filePath: "/a"),
            dataFolder: URL(filePath: "/a/data"),
            filesFolder: URL(filePath: "/f"),
            prompt: "Go",
            resumeSessionID: resume,
            tools: tools,
            model: model,
            environment: [:]
        )
    }

    @Test("The frame: nothing of the user's config or rules, writing and the network closed, no question to ask")
    func frame() {
        let options = CodexRunFrame(
            readable: ["/data", "/copy"],
            writable: ["/data"],
            hidden: ["/home/.codex/auth.json"],
            hiddenVariables: ["B", "A"],
            featuresOff: ["apps", "pets"]
        ).options
        #if canImport(Darwin)
            let shared = #","/private/tmp"="deny""#
        #else
            let shared = ""
        #endif
        #expect(options.contains("--ignore-user-config") && options.contains("--ignore-rules"))
        #expect(
            options.contains(
                #"permissions={drakkar={filesystem={":minimal"="read","/data"="write","/copy"="read","#
                    + #""/home/.codex/auth.json"="deny"\#(shared)},network={enabled=false}}}"#
            )
        )
        #expect(options.contains(#"default_permissions="drakkar""#))
        #expect(options.contains(#"approval_policy="never""#))
        #expect(options.contains(#"shell_environment_policy={exclude=["A","B"]}"#))
        #expect(options.contains("features.hooks=false"))
        #expect(options.contains("allow_login_shell=false"))
        #expect(options.suffix(4) == ["--disable", "apps", "--disable", "pets"])
    }

    @Test("A question names the whole frame again when it goes on, in the place of a new session's")
    func question() throws {
        let frame = CodexRunFrame(readable: ["/copy"], hiddenVariables: ["HTTPS_PROXY"])
        let new = try CodexHeadlessCommand.arguments(session: .new("any"), model: nil, frame: frame)
        let resumed = try CodexHeadlessCommand.arguments(session: .resume(Self.session), model: nil, frame: frame)
        #expect(new.first == "exec" && new.last == "-" && !new.contains("any"))
        #expect(resumed == ["exec", "resume"] + new.dropFirst().dropLast() + [Self.session, "-"])
        #expect(new.contains("--json") && new.contains("agents.enabled=false"))
        #expect(new.firstIndex(of: "--web-search").map { new[$0 + 1] } == "disabled")
        for option in [
            "--ignore-user-config", "--ignore-rules", #"default_permissions="drakkar""#, #"approval_policy="never""#,
            "features.hooks=false", #"shell_environment_policy={exclude=["HTTPS_PROXY"]}"#,
        ] {
            #expect(new.contains(option), "\(option)")
        }
        #expect(!new.contains { $0.contains("sandbox_mode") || $0.contains("=\"write\"") })
        let told = try #require(new.first { $0.hasPrefix("developer_instructions=") })
        #expect(told.contains("You cannot edit files"))
    }

    @Test("The model picked for a question goes to a new session and to a resumed one")
    func questionModel() throws {
        for session in [AskSession.new("any"), .resume(Self.session)] {
            let words = try CodexHeadlessCommand.arguments(
                session: session,
                model: "gpt-6-luna",
                frame: CodexRunFrame()
            )
            #expect(words.firstIndex(of: "--model").map { words[$0 + 1] } == "gpt-6-luna")
        }
        let unnamed = try CodexHeadlessCommand.arguments(session: .new("any"), model: nil, frame: CodexRunFrame())
        #expect(!unnamed.contains("--model"))
    }

    @Test("A session or a model that could read as an option is refused", arguments: ["--help", "-c", ""])
    func optionLike(value: String) {
        #expect(throws: AgentHeadlessRefusal.self) {
            try CodexHeadlessCommand.arguments(session: .resume(value), model: nil, frame: CodexRunFrame())
        }
        #expect(throws: AgentHeadlessRefusal.self) {
            try CodexHeadlessCommand.arguments(session: .new("any"), model: value, frame: CodexRunFrame())
        }
        #expect(throws: AgentHeadlessRefusal.self) {
            try CodexHeadlessCommand.arguments(
                for: Self.request(model: value),
                frame: CodexRunFrame(),
                servers: [:],
                skills: nil
            )
        }
    }

    @Test("An automation gets its model, its servers' tools, the web and subagents only when it turned them on")
    func automation() throws {
        let server = CodexRunServer(
            start: .url("https://logs/mcp", headerVariables: ["Authorization": "DRAKKAR_MCP_0_0"]),
            tools: ["search", "read"]
        )
        let words = try CodexHeadlessCommand.arguments(
            for: Self.request(tools: [.webSearch, .subagents], model: "gpt-6-luna"),
            frame: CodexRunFrame(writable: ["/a/data"], reachesNetwork: true),
            servers: ["primrose_logs": server],
            skills: "skills"
        )
        #expect(words.contains("agents.enabled=true") && words.contains("project_doc_max_bytes=0"))
        #expect(words.firstIndex(of: "--web-search").map { words[$0 + 1] } == "live")
        #expect(words.firstIndex(of: "--model").map { words[$0 + 1] } == "gpt-6-luna")
        #expect(words.contains { $0.contains(#""/a/data"="write""#) && $0.contains("network={enabled=true}") })
        #expect(words.contains(#"developer_instructions="skills""#))
        let named = try #require(words.first { $0.hasPrefix("mcp_servers.primrose_logs=") })
        #expect(named.contains(#"url="https://logs/mcp",env_http_headers={"Authorization"="DRAKKAR_MCP_0_0"}"#))
        #expect(named.contains(#"enabled_tools=["read","search"]"#))
    }

    @Test("The script of a server keeps its secrets and arguments off the command line, quoted for the shell")
    func serverScript() throws {
        let server = MCPStdioServer(command: "/opt/my srv", args: ["a'b"], env: ["KEY": "s e"])
        let script = try CodexRunServer.script(for: server, environment: ["PATH": "/bin", "KEY": "x", "bad%%": "y"])
        #expect(script == "#!/bin/sh\nexport KEY='s e'\nexport PATH=/bin\nexec '/opt/my srv' 'a'\\''b'\n")
        #expect(throws: AgentHeadlessRefusal.self) {
            try CodexRunServer.script(for: MCPStdioServer(command: "x", env: ["a b": "1"]), environment: [:])
        }
    }
}

#if canImport(Darwin)
    @Suite("Shared temporary folders of a Codex run")
    struct CodexSharedTemporaryTests {
        @Test("They are closed, except one that is itself what the run reads or writes")
        func closed() {
            let inside = CodexRunFrame(readable: ["/private/tmp/project"], writable: ["/private/tmp/run"]).options
            #expect(
                inside.contains {
                    $0.contains(#""/private/tmp/project"="read""#) && $0.contains(#""/private/tmp"="deny""#)
                }
            )
            let itself = CodexRunFrame(readable: ["/private/tmp"]).options
            #expect(!itself.contains { $0.contains(#""/private/tmp"="deny""#) })
        }
    }
#endif
