import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarServices

@Suite("Claude launcher")
struct ClaudeLauncherTests {
    private let claude = URL(filePath: "/Users/dev/.local/bin/claude")
    private let directory = URL(filePath: "/Users/dev/Projects/sundial/", directoryHint: .isDirectory)
    private let settingsFile = URL(filePath: "/Users/dev/Library/Application Support/Drakkar/claude-hooks.json")
    private let sessionID = "5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11"
    private let forkID = "0a1b2c3d-4e5f-4061-8293-a4b5c6d7e8f9"

    private func launcher(environment: [String: String] = [:], mcpConfigFile: URL? = nil) throws -> ClaudeLauncher {
        let url = try #require(URL(string: "http://127.0.0.1:50000/hook"))
        return ClaudeLauncher(
            endpoint: HookEndpoint(url: url, token: "t0k"),
            files: ClaudeLaunchFiles(settings: settingsFile, mcpConfig: mcpConfigFile),
            environment: environment
        )
    }

    @Test("Only a file the user's device gave is read without asking, whatever paths the task names")
    func firstFiles() throws {
        let folder = try TempFolder()
        let pastes = PastedFiles(folder: folder.url)
        let photo = try #require(pastes.pathOfFirst(try pastes.keepFirst([1], named: "a),Bash(*).jpg")))
        let launcher = ClaudeLauncher(
            endpoint: HookEndpoint(url: try #require(URL(string: "http://127.0.0.1:50000/hook")), token: "t0k"),
            files: ClaudeLaunchFiles(settings: settingsFile, mcpConfig: nil),
            firstFiles: pastes.first,
            environment: [:]
        )
        let task = "/a),Bash(*),Read(/first_files/\(UUID().uuidString)/x\n\(photo)"
        let place = AgentLaunchPlace(directory: directory)
        let start = AgentStart.request(sessionID: sessionID, prompt: task)
        let arguments = try launcher.launch(start, program: claude, agentID: "p", in: place).arguments
        let rules = arguments.indices.filter { arguments[$0] == "--allowedTools" }.map { arguments[$0 + 1] }
        #expect(rules == ["Read(/\(photo))"])
    }

    @Test("A clean start has the MCP config with its tools allowed but no plugins, and its settings file comes last")
    func cleanStart() throws {
        let clean = URL(filePath: "/Users/dev/Library/Application Support/Drakkar/claude-hooks-clean.json")
        let url = try #require(URL(string: "http://127.0.0.1:50000/hook"))
        let launcher = ClaudeLauncher(
            endpoint: HookEndpoint(url: url, token: "t0k"),
            files: ClaudeLaunchFiles(
                settings: settingsFile,
                mcpConfig: URL(filePath: "/Users/dev/claude-mcp.json"),
                cleanSettings: clean
            ),
            environment: [:]
        )
        let starts: [AgentStart] = [
            .new(sessionID: sessionID),
            .resume(sessionID: "abc"),
            .fork(sessionID: "abc", newSessionID: forkID),
        ]
        for start in starts {
            let place = AgentLaunchPlace(
                directory: directory,
                flowFolders: [URL(filePath: "/Users/dev/plugins/")],
                profile: .clean(permissionMode: ClaudePermissionMode.acceptEdits.id)
            )
            let arguments = try launcher.launch(start, program: claude, agentID: "p", in: place).arguments
            #expect(!arguments.contains("--plugin-dir"))
            #expect(!arguments.contains(settingsFile.path(percentEncoded: false)))
            #expect(
                arguments.suffix(8) == [
                    "--permission-mode", "acceptEdits", "--mcp-config", "/Users/dev/claude-mcp.json", "--allowedTools",
                    "mcp__drakkar", "--settings", clean.path(percentEncoded: false),
                ]
            )
        }
    }

    @Test("A session of an automation has its run's flags, no permission mode, no secret and no project's CLAUDE.md")
    func automationSession() throws {
        let clean = URL(filePath: "/Users/dev/claude-hooks-clean.json")
        let url = try #require(URL(string: "http://127.0.0.1:50000/hook"))
        let launcher = ClaudeLauncher(
            endpoint: HookEndpoint(url: url, token: "t0k"),
            files: ClaudeLaunchFiles(
                settings: settingsFile,
                mcpConfig: URL(filePath: "/Users/dev/claude-mcp.json"),
                cleanSettings: clean
            ),
            environment: [
                "GITHUB_TOKEN": "secret", "ANTHROPIC_API_KEY": "sign-in", "PATH": "/bin", "DRAKKAR_TOKEN": "t",
            ]
        )
        let project = URL(filePath: "/Users/dev/Projects/sundial", directoryHint: .isDirectory)
        let files = ClaudeAutomationFiles(
            mcpConfig: URL(filePath: "/Users/dev/session/mcp.json"),
            plugin: URL(filePath: "/Users/dev/session/automation", directoryHint: .isDirectory)
        )
        let place = AgentLaunchPlace(
            directory: directory,
            additionalDirectories: [project],
            profile: .automationSession(
                tools: [.shell, .mcp(server: "drakkar", tool: "inbox_report")],
                files: AgentOwnValue(files),
                model: "haiku"
            )
        )
        let launch = try launcher.launch(.resume(sessionID: "abc"), program: claude, agentID: "p", in: place)
        #expect(launch.executable.path(percentEncoded: false) == "/usr/bin/env")
        #expect(
            launch.arguments == [
                "-u", "GITHUB_TOKEN",
                claude.path(percentEncoded: false),
                "--resume", "abc",
                "--add-dir", project.path(percentEncoded: false),
                "--setting-sources", "",
                "--strict-mcp-config",
                "--tools", "Read,Edit,Write,Skill,Glob,Grep,ToolSearch,Bash",
                "--model", "haiku",
                "--plugin-dir", "/Users/dev/session/automation",
                "--mcp-config", "/Users/dev/session/mcp.json",
                "--settings", clean.path(percentEncoded: false),
            ]
        )
        #expect(launch.environment[ClaudeCommandLine.additionalDirectoriesClaudeMD] == nil)
        #expect(launch.environment["GITHUB_TOKEN"] == nil)
    }

    @Test("A session of an automation gets the proxy of the user's Claude settings, its exceptions with loopback")
    func automationSessionProxy() throws {
        let files = ClaudeAutomationFiles(
            mcpConfig: URL(filePath: "/Users/dev/session/mcp.json"),
            plugin: nil,
            environment: ["HTTPS_PROXY": "http://settings:1", "NO_PROXY": "corp.example"]
        )
        let place = AgentLaunchPlace(
            directory: directory,
            profile: .automationSession(tools: [], files: AgentOwnValue(files), model: nil)
        )
        let url = try #require(URL(string: "http://127.0.0.1:50000/hook"))
        let launcher = ClaudeLauncher(
            endpoint: HookEndpoint(url: url, token: "t0k"),
            files: ClaudeLaunchFiles(
                settings: settingsFile,
                cleanSettings: URL(filePath: "/Users/dev/claude-hooks-clean.json")
            ),
            environment: ["NO_PROXY": "pane.example", "no_proxy": "lower.example"]
        )
        let launch = try launcher.launch(.resume(sessionID: "abc"), program: claude, agentID: "p", in: place)
        #expect(launch.environment["HTTPS_PROXY"] == "http://settings:1")
        // Only the spelling the settings name is replaced, as in claude.
        #expect(launch.environment["NO_PROXY"] == "corp.example,lower.example,127.0.0.1,localhost")
        #expect(launch.environment["no_proxy"] == "corp.example,lower.example,127.0.0.1,localhost")
        #expect(launch.environment[DrakkarEnvironment.token] == "t0k")

        let regular = try launcher.launch(
            .new(),
            program: claude,
            agentID: "p",
            in: AgentLaunchPlace(directory: directory)
        )
        #expect(regular.environment["HTTPS_PROXY"] == nil)
        #expect(regular.environment["NO_PROXY"] == "pane.example,lower.example,127.0.0.1,localhost")
    }

    @Test("Drakkar's proxy goes only into the settings files the adapter writes, never into a start's environment")
    func drakkarsProxy() async throws {
        let proxy = AgentProxy(address: "http://p.example:3128", user: "u", password: "s", bypass: "corp")
        let written = Mutex<[[String: String]]>([])
        let clean = URL(filePath: "/Users/dev/claude-hooks-clean.json")
        let adapter = ClaudeAdapter(
            locator: LoginShellAgentLocator.claude(runner: FakeProcessRunner()),
            writeHookFiles: { [settingsFile] _, env in
                written.withLock { $0.append(env) }
                return ClaudeLaunchFiles(settings: settingsFile, cleanSettings: clean)
            },
            userSettings: { _ in ["HTTPS_PROXY": "http://own:1", "NO_PROXY": "settings.example"] }
        )
        let url = try #require(URL(string: "http://127.0.0.1:50000/hook"))
        let endpoint = HookEndpoint(url: url, token: "t0k")
        let launcher = try adapter.launcher(for: endpoint, environment: ["NO_PROXY": "pane.example"], proxy: proxy)
        #expect(written.withLock { $0 } == [proxy.variables])
        let places = [
            AgentLaunchPlace(directory: directory),
            AgentLaunchPlace(directory: directory, profile: .clean(permissionMode: .manual)),
        ]
        for place in places {
            let launch = try await launcher.launch(.new(), program: claude, agentID: "p", in: place)
            for name in ["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy"] {
                #expect(launch.environment[name] == nil)
            }
            // The hooks' loopback stays out of the pane's proxy, as without Drakkar's.
            #expect(launch.environment["NO_PROXY"] == "pane.example,127.0.0.1,localhost")
            #expect(
                launch.arguments.contains(
                    (place.profile == .regular ? settingsFile : clean).path(percentEncoded: false)
                )
            )
        }
        // None: no proxy, only the exceptions the agent would have, its settings' over the environment's, with
        // loopback: a proxy of the user's settings would take the hooks.
        _ = try adapter.launcher(for: endpoint, environment: ["no_proxy": "pane.example"], proxy: nil)
        let exceptions = "settings.example,pane.example,127.0.0.1,localhost"
        #expect(written.withLock { $0.last } == ["NO_PROXY": exceptions, "no_proxy": exceptions])
    }

    @Test("A session of an automation has the run's own tools: Bash once for its commands, and no rule for them")
    func automationSessionTools() throws {
        let files = ClaudeAutomationFiles(mcpConfig: URL(filePath: "/Users/dev/session/mcp.json"), plugin: nil)
        let place = AgentLaunchPlace(
            directory: directory,
            profile: .automationSession(
                tools: [.command("git log"), .command("git show"), .webSearch, .webFetch, .subagents],
                files: AgentOwnValue(files),
                model: nil
            )
        )
        let url = try #require(URL(string: "http://127.0.0.1:50000/hook"))
        let launcher = ClaudeLauncher(
            endpoint: HookEndpoint(url: url, token: "t0k"),
            files: ClaudeLaunchFiles(
                settings: settingsFile,
                cleanSettings: URL(filePath: "/Users/dev/claude-hooks-clean.json")
            ),
            environment: [:]
        )
        let arguments = try launcher.launch(.resume(sessionID: "abc"), program: claude, agentID: "p", in: place)
            .arguments
        let tools = try #require(arguments.firstIndex(of: "--tools")).advanced(by: 1)
        #expect(arguments[tools] == "Read,Edit,Write,Skill,Glob,Grep,ToolSearch,Bash,WebSearch,WebFetch,Agent")
        #expect(!arguments.contains("--allowedTools"))
        #expect(!arguments.contains { $0.contains("git log") })
    }

    @Test("Manual goes to claude as default, each other mode under its own name")
    func permissionModes() throws {
        let url = try #require(URL(string: "http://127.0.0.1:50000/hook"))
        let launcher = ClaudeLauncher(
            endpoint: HookEndpoint(url: url, token: "t0k"),
            files: ClaudeLaunchFiles(settings: settingsFile, cleanSettings: URL(filePath: "/clean.json")),
            environment: [:]
        )
        let expected: [(ClaudePermissionMode, String)] = [
            (.manual, "default"), (.acceptEdits, "acceptEdits"), (.auto, "auto"), (.dontAsk, "dontAsk"),
            (.plan, "plan"), (.bypassPermissions, "bypassPermissions"),
        ]
        #expect(expected.count == ClaudePermissionMode.allCases.count)
        for (mode, value) in expected {
            let place = AgentLaunchPlace(directory: directory, profile: .clean(permissionMode: mode.id))
            let arguments = try launcher.launch(.new(sessionID: sessionID), program: claude, agentID: "p", in: place)
                .arguments
            let index = try #require(arguments.firstIndex(of: "--permission-mode"))
            #expect(arguments[index + 1] == value)
        }
    }

    @Test("A clean start without its settings file fails rather than take the regular file; a regular start goes on")
    func cleanStartWithoutItsFile() throws {
        let launcher = try launcher()
        let clean = AgentLaunchPlace(directory: directory, profile: .clean(permissionMode: .manual))
        #expect(throws: AgentLaunchError.filesMissing) {
            try launcher.launch(.new(sessionID: sessionID), program: claude, agentID: "p", in: clean)
        }
        let regular = AgentLaunchPlace(directory: directory)
        let arguments = try launcher.launch(.new(sessionID: sessionID), program: claude, agentID: "p", in: regular)
            .arguments
        #expect(arguments.suffix(2) == ["--settings", settingsFile.path(percentEncoded: false)])
        #expect(!arguments.contains("--permission-mode"))
    }

    @Test("Every kind of start passes Drakkar's MCP config before --settings, after --add-dir")
    func mcpConfig() throws {
        let config = URL(filePath: "/Users/dev/Library/Application Support/Drakkar/claude-mcp.json")
        let docs = URL(filePath: "/Users/dev/docs/", directoryHint: .isDirectory)
        let launcher = try launcher(mcpConfigFile: config)
        let starts: [AgentStart] = [
            .new(sessionID: sessionID),
            .request(sessionID: sessionID, prompt: "go"),
            .resume(sessionID: "abc"),
            .fork(sessionID: "abc", newSessionID: forkID),
        ]
        for start in starts {
            let arguments = try launcher.launch(
                start,
                program: claude,
                agentID: "p",
                in: AgentLaunchPlace(directory: directory, additionalDirectories: [docs])
            ).arguments
            let tail = [
                "--add-dir", "/Users/dev/docs/", "--mcp-config", config.path(percentEncoded: false), "--settings",
            ]
            let index = try #require(arguments.firstIndex(of: "--add-dir"))
            #expect(Array(arguments[index..<index + tail.count]) == tail)
            #expect(!arguments.contains("--strict-mcp-config"))
        }
    }

    @Test("Every kind of start passes the project's flow plugins after --add-dir, before --mcp-config")
    func pluginFolders() throws {
        let config = URL(filePath: "/support/claude-mcp.json")
        let plugins = URL(
            filePath: "/Users/dev/Library/Application Support/Drakkar/flow-plugins/claude/built/0a1b2c/"
        )
        let team = URL(filePath: "/plugins/team/", directoryHint: .isDirectory)
        let docs = URL(filePath: "/Users/dev/docs/", directoryHint: .isDirectory)
        let launcher = try launcher(mcpConfigFile: config)
        let starts: [AgentStart] = [
            .new(sessionID: sessionID),
            .request(sessionID: sessionID, prompt: "go"),
            .resume(sessionID: "abc"),
            .fork(sessionID: "abc", newSessionID: forkID),
        ]
        for start in starts {
            let launch = try launcher.launch(
                start,
                program: claude,
                agentID: "p",
                in: AgentLaunchPlace(
                    directory: directory,
                    additionalDirectories: [docs],
                    flowFolders: [plugins, team]
                )
            )
            let arguments = launch.arguments
            let index = try #require(arguments.firstIndex(of: "--add-dir"))
            #expect(
                Array(arguments[index...].prefix(10)) == [
                    "--add-dir", "/Users/dev/docs/", "--plugin-dir", plugins.path(percentEncoded: false),
                    "--plugin-dir", "/plugins/team/",
                    "--mcp-config", "/support/claude-mcp.json", "--settings", settingsFile.path(percentEncoded: false),
                ]
            )
            // --settings closes the options: only the prompt after `--` may follow it.
            let settings = try #require(arguments.firstIndex(of: "--settings"))
            #expect(arguments[(settings + 2)...].allSatisfy { $0 == "--" || $0 == "go" })
            #expect(arguments.filter { $0 == "--plugin-dir" }.count == 2)
            #expect(launch.commandLine.contains("--plugin-dir '/Users/dev/Library/Application Support/"))
        }
        let without = try launcher.launch(
            .new(sessionID: sessionID),
            program: claude,
            agentID: "p",
            in: AgentLaunchPlace(directory: directory)
        )
        #expect(!without.arguments.contains("--plugin-dir"))
    }

    private func launch(_ start: AgentStart) throws -> AgentLaunch {
        try launcher().launch(start, program: claude, agentID: "pane-3", in: AgentLaunchPlace(directory: directory))
    }

    @Test("A new session gets the chosen id and the hook settings")
    func newSession() throws {
        let launch = try launch(.new(sessionID: sessionID))
        #expect(
            launch.arguments == [
                "--session-id", "5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11", "--settings",
                settingsFile.path(percentEncoded: false),
            ]
        )
        #expect(launch.sessionID == "5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11")
        #expect(launch.workingDirectory == directory)
        #expect(launch.executable == claude)
    }

    @Test("An initial prompt goes last, after --settings and --add-dir, behind --")
    func initialPrompt() throws {
        let docs = URL(filePath: "/Users/dev/docs/", directoryHint: .isDirectory)
        let launch = try launcher().launch(
            .request(sessionID: sessionID, prompt: "Set up $KEY"),
            program: claude,
            agentID: "pane-3",
            in: AgentLaunchPlace(directory: directory, additionalDirectories: [docs])
        )
        #expect(
            launch.arguments == [
                "--session-id", "5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11", "--add-dir", "/Users/dev/docs/",
                "--settings", settingsFile.path(percentEncoded: false), "--", "Set up $KEY",
            ]
        )
        #expect(launch.sessionID == "5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11")
        #expect(launch.commandLine.hasSuffix(" -- 'Set up $KEY'"))
    }

    @Test("Resume passes --settings again")
    func resume() throws {
        let launch = try launch(.resume(sessionID: "abc"))
        #expect(launch.arguments == ["--resume", "abc", "--settings", settingsFile.path(percentEncoded: false)])
        #expect(launch.sessionID == "abc")
    }

    @Test("A fork resumes the original under a new id Drakkar knows in advance")
    func fork() throws {
        let launch = try launch(.fork(sessionID: "abc", newSessionID: forkID))
        #expect(
            launch.arguments == [
                "--resume", "abc", "--fork-session", "--session-id", "0a1b2c3d-4e5f-4061-8293-a4b5c6d7e8f9",
                "--settings", settingsFile.path(percentEncoded: false),
            ]
        )
        #expect(launch.sessionID == "0a1b2c3d-4e5f-4061-8293-a4b5c6d7e8f9")
    }

    @Test(
        "Folders read beside the workspace's go with --add-dir before --settings, to new, resumed and forked sessions"
    )
    func additionalDirectories() throws {
        let front = URL(filePath: "/Users/dev/.drakkar/links/ws-3/front end/", directoryHint: .isDirectory)
        let docs = URL(filePath: "/Users/dev/.drakkar/links/ws-3/docs/", directoryHint: .isDirectory)
        let added = ["--add-dir", front.path(percentEncoded: false), "--add-dir", docs.path(percentEncoded: false)]
        let settings = ["--settings", settingsFile.path(percentEncoded: false)]
        for start in [
            AgentStart.new(sessionID: sessionID), .resume(sessionID: "abc"),
            .fork(sessionID: "abc", newSessionID: forkID),
        ] {
            let launch = try launcher().launch(
                start,
                program: claude,
                agentID: "pane-3",
                in: AgentLaunchPlace(directory: directory, additionalDirectories: [front, docs])
            )
            #expect(Array(launch.arguments.suffix(6)) == added + settings)
            #expect(launch.workingDirectory == directory)
            #expect(launch.environment["CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD"] == "1")
            #expect(launch.commandLine.contains("--add-dir '/Users/dev/.drakkar/links/ws-3/front end/'"))
        }
        let plain = try launch(.new(sessionID: sessionID))
        #expect(!plain.arguments.contains("--add-dir"))
        #expect(plain.environment["CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD"] == nil)
    }

    private func summary(_ id: String, cwd: String, updated: TimeInterval, isHeadless: Bool = false) -> SessionSummary {
        SessionSummary(
            id: id,
            agent: .claude,
            cwd: URL(filePath: cwd, directoryHint: .isDirectory),
            title: id,
            titleSource: .custom,
            branch: nil,
            messageCount: 1,
            startedAt: nil,
            updatedAt: Date(timeIntervalSince1970: updated),
            isHeadless: isHeadless,
            transcript: URL(filePath: "/c/\(id).jsonl")
        )
    }

    #if DEBUG
        @Test("In a folder two agents worked in, an agent goes on with its own session, not the other's newer one")
        func latestResumableOfTheAgent() {
            let (own, other) = (UUID().uuidString, UUID().uuidString)
            var newer = summary(other, cwd: "/Users/dev/Projects/sundial", updated: 300)
            newer.agent = .fake
            let sessions = [summary(own, cwd: "/Users/dev/Projects/sundial", updated: 200), newer]
            let latest = { (agent: AgentKind?) in
                AgentSession.latestResumable(in: directory, sessions: sessions, live: [], open: [], of: agent)
            }
            #expect(latest(.claude) == AgentSession(agent: .claude, id: own))
            #expect(latest(nil) == AgentSession(agent: .fake, id: other))
        }
    #endif

    @Test("Continue resumes the newest session of the folder that runs nowhere")
    func latestResumable() {
        let (old, live, open, newer) = (UUID().uuidString, UUID().uuidString, UUID().uuidString, UUID().uuidString)
        let sessions = [
            summary(old, cwd: "/Users/dev/Projects/sundial", updated: 100),
            summary(live, cwd: "/Users/dev/Projects/sundial", updated: 400),
            summary(open, cwd: "/Users/dev/Projects/sundial", updated: 300),
            summary(UUID().uuidString, cwd: "/Users/dev/Projects/sundial", updated: 500, isHeadless: true),
            summary(newer, cwd: "/Users/dev/Projects/sundial", updated: 200),
            summary(UUID().uuidString, cwd: "/Users/dev/Projects/other", updated: 900),
            summary("--continue", cwd: "/Users/dev/Projects/sundial", updated: 600),
        ]
        let running = [AgentPresence(pid: 10, sessionID: live)]
        let start = AgentSession.latestResumable(in: directory, sessions: sessions, live: running, open: [open])
        #expect(start == AgentSession(agent: .claude, id: newer))
        #expect(
            AgentSession.latestResumable(
                in: directory,
                sessions: Array(sessions.prefix(4)),
                live: running,
                open: [open, old]
            )
                == nil
        )
    }

    @Test("The environment carries the pane id, the token and the hook URL")
    func environment() throws {
        #expect(
            try launch(.resume(sessionID: "abc")).environment == [
                "DRAKKAR_AGENT_ID": "pane-3",
                "DRAKKAR_TOKEN": "t0k",
                "DRAKKAR_HOOK_URL": "http://127.0.0.1:50000/hook",
                "NO_PROXY": "127.0.0.1,localhost",
                "no_proxy": "127.0.0.1,localhost",
            ]
        )
    }

    @Test("Loopback joins the user's proxy exceptions so hooks never go through a proxy")
    func proxyExceptions() throws {
        let launcher = try launcher(environment: ["NO_PROXY": "corp.example, localhost", "no_proxy": ".internal"])
        let environment = try launcher.launch(
            .resume(sessionID: "abc"),
            program: claude,
            agentID: "p",
            in: AgentLaunchPlace(directory: directory)
        ).environment
        #expect(environment["NO_PROXY"] == "corp.example,localhost,.internal,127.0.0.1")
        #expect(environment["no_proxy"] == environment["NO_PROXY"])
    }

    @Test("The command line quotes paths with spaces")
    func commandLine() throws {
        let launch = try launch(.resume(sessionID: "abc"))
        #expect(
            launch.commandLine
                == "/Users/dev/.local/bin/claude --resume abc --settings '/Users/dev/Library/Application Support/Drakkar/claude-hooks.json'"
        )
    }

    @Test("A session in a terminal refuses a model that could read as an option")
    func sessionModel() async throws {
        let adapter = ClaudeAdapter(
            locator: LoginShellAgentLocator.claude(runner: FakeProcessRunner()),
            writeHookFiles: { [settingsFile] _, _ in ClaudeLaunchFiles(settings: settingsFile) }
        )
        let session = AgentSessionRequest(
            folder: directory,
            dataFolder: directory.appending(path: "data", directoryHint: .isDirectory),
            filesFolder: directory.appending(path: "run", directoryHint: .isDirectory),
            mcpServers: [],
            model: "--help"
        )
        do {
            _ = try await adapter.writeSessionFiles(session)
            Issue.record("A model that reads as an option must not start a session")
        } catch {
            #expect(error.cause == .unusableValue)
        }
    }
}
