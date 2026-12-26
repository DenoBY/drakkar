import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("Shell integration")
struct ShellIntegrationTests {
    private let folder = AppSupportFolder(url: URL(filePath: "/Users/dev/Library/Application Support/Drakkar/"))

    @Test("A shell pane gets its id, the shim first on PATH, the bash function and, for zsh, the ZDOTDIR")
    func environment() {
        let integration = ShellIntegration(folder: folder)
        let bin = "/Users/dev/Library/Application Support/Drakkar/bin"
        let zsh = integration.environment(
            paneID: "pane-1",
            shell: nil,
            inherited: ["PATH": "/usr/bin:\(bin):/bin", "SHELL": "/bin/zsh", "ZDOTDIR": "/Users/dev/.config/zsh"]
        )
        #expect(zsh["DRAKKAR_PANE_ID"] == "pane-1")
        #expect(zsh["DRAKKAR_BIN"] == bin)
        #expect(zsh["PATH"] == "\(bin):/usr/bin:/bin")
        #expect(zsh["ZDOTDIR"] == "/Users/dev/Library/Application Support/Drakkar/shell/zsh")
        #expect(zsh["GHOSTTY_ZSH_ZDOTDIR"] == "/Users/dev/.config/zsh")
        #expect(zsh["BASH_FUNC_claude%%"]?.hasPrefix("() {") == true)
        #expect(zsh["DRAKKAR_AGENT_ID"] == "")
        #expect(zsh["CLAUDECODE"] == "")

        let bash = integration.environment(
            paneID: "pane-2",
            shell: "/opt/homebrew/bin/bash -l",
            inherited: ["SHELL": "/bin/zsh"]
        )
        #expect(bash["ZDOTDIR"] == nil)
        #expect(bash["PATH"] == "\(bin):/usr/bin:/bin:/usr/sbin:/sbin")
        #expect(ShellIntegration.isZsh("/usr/local/bin/zsh-5.9"))
        #expect(!ShellIntegration.isZsh("/opt/homebrew/bin/fish"))
    }

    @Test("The shim adds the hooks and the pane id to a session and passes every argument on")
    func session() async throws {
        let setup = try ShimSetup()
        let run = try await setup.run(["--model", "opus", "it's"])
        #expect(run.arguments == ["--settings", setup.settingsFile, "--model", "opus", "it's"])
        #expect(run.environment["DRAKKAR_AGENT_ID"] == "pane-7")
        #expect(run.environment["DRAKKAR_TOKEN"] == "secret-token")
        #expect(run.environment["DRAKKAR_HOOK_URL"] == "http://127.0.0.1:50000/hook")
        #expect(run.environment["NO_PROXY"] == "corp.example,127.0.0.1,localhost")
        #expect(run.environment["no_proxy"] == "corp.example,127.0.0.1,localhost")
        #expect(run.status == 0)

        let version = try await setup.run(["--version"])
        #expect(version.arguments == ["--settings", setup.settingsFile, "--version"])
    }

    @Test("The shim gives a session the plain secrets Drakkar has for its pane, under the variables it sets itself")
    func secrets() async throws {
        let server = LocalHookServer(receiver: RecordingHookReceiver(peers: EverySessionsPeers()), token: "t0k")
        let endpoint = try await server.start()
        await server.provideAgentEnvironment(
            AgentEnvironmentProvider(
                paneSession: { $0 == "pane-7" ? 4242 : nil },
                secrets: { _ in
                    [
                        "DB_PASSWORD": "it's $HOME", "real": "/bin/false", "DRAKKAR_TOKEN": "theirs",
                        "NO_PROXY": "theirs",
                    ]
                }
            )
        )
        let setup = try ShimSetup(endpoint: endpoint)
        let run = try await setup.run(["--model", "opus"])
        #expect(run.arguments == ["--settings", setup.settingsFile, "--model", "opus"])
        #expect(run.environment["DB_PASSWORD"] == "it's $HOME")
        // A secret named as a variable of the shim's own still runs the claude it found.
        #expect(run.environment["real"] == "/bin/false")
        #expect(run.environment["DRAKKAR_TOKEN"] == "t0k")
        #expect(run.environment["NO_PROXY"] == "corp.example,127.0.0.1,localhost")

        let print = try await setup.run(["-p", "hi"])
        #expect(print.arguments == ["-p", "hi"])
        #expect(print.environment["DB_PASSWORD"] == nil)
        await server.stop()

        // A Drakkar that does not answer gives none.
        let gone = try await setup.run(["--model", "opus"])
        #expect(gone.arguments == ["--settings", setup.settingsFile, "--model", "opus"])
        #expect(gone.environment["DB_PASSWORD"] == nil)
        #expect(gone.errors.isEmpty)
    }

    @Test("A claude outside the pane's terminal session gets no secrets and says why in one line on stderr")
    func secretsRefusedOutsideThePane() async throws {
        let server = LocalHookServer(receiver: RecordingHookReceiver(), token: "t0k")
        let endpoint = try await server.start()
        await server.provideAgentEnvironment(
            AgentEnvironmentProvider(paneSession: { _ in 4242 }, secrets: { _ in ["DB_PASSWORD": "pw"] })
        )
        let setup = try ShimSetup(endpoint: endpoint)
        let run = try await setup.run(["--model", "opus"])
        #expect(run.arguments == ["--settings", setup.settingsFile, "--model", "opus"])
        #expect(run.environment["DB_PASSWORD"] == nil)
        #expect(run.errors == ShellShim.secretsRefused + "\n")
        await server.stop()
    }

    @Test("The shim adds Drakkar's MCP server before --settings, after the linked worktrees")
    func mcpConfig() async throws {
        let config = "/support/claude mcp.json"
        let setup = try ShimSetup(mcpConfig: config)
        let run = try await setup.run(["--mcp-config", "mine.json", "hi"])
        #expect(
            run.arguments == [
                "--mcp-config", config, "--settings", setup.settingsFile, "--mcp-config", "mine.json", "hi",
            ]
        )
        let linked = try await setup.run(["hi"], environment: ["DRAKKAR_ADD_DIRS": "/l/ws-3/front"])
        #expect(
            linked.arguments == [
                "--add-dir", "/l/ws-3/front", "--mcp-config", config, "--settings", setup.settingsFile, "hi",
            ]
        )
        let print = try await setup.run(["-p", "hi"])
        #expect(print.arguments == ["-p", "hi"])
    }

    @Test("Print runs, the user's own --settings, nested runs and runs outside a pane stay untouched")
    func untouched() async throws {
        let setup = try ShimSetup()
        for arguments in [["-p", "hi"], ["--print", "hi"], ["--settings", "mine.json"], ["--settings={}"]] {
            let run = try await setup.run(arguments)
            #expect(run.arguments == arguments)
            #expect(run.environment["DRAKKAR_AGENT_ID"] == nil)
        }
        let afterDashes = try await setup.run(["--", "-p"])
        #expect(afterDashes.arguments == ["--settings", setup.settingsFile, "--", "-p"])
        let nested = try await setup.run(["mcp", "list"], environment: ["DRAKKAR_AGENT_ID": "outer"])
        #expect(nested.arguments == ["mcp", "list"])
        #expect(nested.environment["DRAKKAR_AGENT_ID"] == "outer")
        #expect(try await setup.run(["stop", "ab12"]).arguments == ["stop", "ab12"])
        let outside = try await setup.run(["x"], environment: ["DRAKKAR_PANE_ID": ""])
        #expect(outside.arguments == ["x"])
    }

    @Test(
        "The claude of Drakkar's shells knows every command of this Claude Code that starts no session",
        .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_CLAUDE"] != nil)
    )
    func commands() async throws {
        let claude = try #require(ProcessInfo.processInfo.environment["DRAKKAR_LIVE_CLAUDE"])
        let help = try await TestProcesses().run(
            ProcessRequest(executable: claude, arguments: ["--help"], timeout: .seconds(30))
        ).stdoutText
        let listed = try #require(help.split(separator: "\nCommands:\n").last)
        let commands = Set(
            listed.matches(of: /(?m)^ {2}([a-z|-]+)/).flatMap { $0.1.split(separator: "|").map(String.init) }
        )
        #expect(commands.contains("mcp"))
        #expect(commands.subtracting(ClaudeShim.subcommands) == ["agents"])
    }

    @Test(
        "Runs without Drakkar's settings file take its proxy from the 0600 file beside it; a session gets it only there"
    )
    func proxyOfRunsWithoutSettings() async throws {
        let proxy = AgentProxy(address: "http://p.example:3128", user: "u", password: "it's $HOME", bypass: "corp")
        let url = try #require(proxy.url)
        let setup = try ShimSetup(proxy: proxy.variables)
        let file = setup.temp.url.appending(path: "support/\(ClaudeShim.proxyFileName)")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.posixPermissions]
        #expect(mode as? Int == 0o600)
        let script = try String(contentsOf: setup.integration.shim(of: ClaudeAgent.shellCommand), encoding: .utf8)
        #expect(!script.contains("it's"))
        // The test's own proxy, if it runs with one, is not what is looked for.
        let blank = Dictionary(
            uniqueKeysWithValues: ["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy"].map { ($0, "") }
        )
        let alone = [["-p", "hi"], ["--bg"], ["--settings", "mine.json"], ["mcp", "add", "x", "https://x.example"]]
        for arguments in alone {
            let run = try await setup.run(arguments, environment: blank)
            #expect(run.arguments == arguments)
            #expect(run.environment["HTTPS_PROXY"] == url && run.environment["http_proxy"] == url, "\(arguments)")
            #expect(run.environment["NO_PROXY"] == "corp,127.0.0.1,localhost")
        }
        let nested = try await setup.run(["hi"], environment: blank.merging(["DRAKKAR_AGENT_ID": "outer"]) { $1 })
        #expect(nested.arguments == ["hi"] && nested.environment["HTTPS_PROXY"] == url)
        // A session has it in the settings file; a claude that Claude Code runs, from the session's environment.
        let session = try await setup.run(["hi"], environment: blank)
        #expect(session.arguments == ["--settings", setup.settingsFile, "hi"])
        #expect(session.environment["HTTPS_PROXY"] == nil)
        let inside = try await setup.run(["-p", "hi"], environment: blank.merging(["CLAUDECODE": "1"]) { $1 })
        #expect(inside.environment["HTTPS_PROXY"] == nil)

        try ShellShim.writeProxy([:], to: file)
        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        let print = try await setup.run(["-p", "hi"], environment: blank)
        #expect(print.environment["HTTPS_PROXY"] == nil && print.environment["NO_PROXY"] == "corp.example")
    }

    @Test("A background session (--bg) is not the pane's: the shim adds no hooks and no pane id (claude 2.1.319)")
    func backgroundUntouched() async throws {
        let setup = try ShimSetup()
        for arguments in [["--bg"], ["--background", "hi"], ["--resume", "x", "--bg"]] {
            let run = try await setup.run(arguments)
            #expect(run.arguments == arguments)
            #expect(run.environment["DRAKKAR_AGENT_ID"] == nil)
        }
    }

    @Test("A claude that Claude Code runs gets only the user's arguments and no pane id")
    func insideClaude() async throws {
        let setup = try ShimSetup(mcpConfig: "/support/mcp.json")
        let linked = ["CLAUDECODE": "1", "DRAKKAR_ADD_DIRS": "/l/ws-3/front"]
        for environment in [linked, linked.merging(["DRAKKAR_AGENT_ID": "outer"]) { $1 }] {
            let run = try await setup.run(["--model", "opus", "fix it"], environment: environment)
            #expect(run.arguments == ["--model", "opus", "fix it"])
            #expect(run.environment["DRAKKAR_AGENT_ID"] == nil)
            #expect(run.environment["DRAKKAR_TOKEN"] == nil)
            #expect(run.status == 0)
        }
        let typed = try await setup.run(
            ["--model", "opus", "fix it"],
            environment: ["DRAKKAR_ADD_DIRS": "/l/ws-3/front"]
        )
        #expect(
            typed.arguments == [
                "--add-dir", "/l/ws-3/front", "--mcp-config", "/support/mcp.json", "--settings", setup.settingsFile,
                "--model", "opus", "fix it",
            ]
        )
        #expect(typed.environment["DRAKKAR_AGENT_ID"] == "pane-7")
    }

    @Test("A shell pane lists the folders its agent reads beside its own one per line; any other pane empties the list")
    func addDirsEnvironment() {
        let integration = ShellIntegration(folder: folder)
        let linked = integration.environment(
            paneID: "pane-1",
            shell: nil,
            inherited: ["DRAKKAR_ADD_DIRS": "/stale"],
            additionalDirectories: [URL(filePath: "/l/ws-3/front end/"), URL(filePath: "/l/ws-3/docs")]
        )
        #expect(linked["DRAKKAR_ADD_DIRS"] == "/l/ws-3/front end/\n/l/ws-3/docs")
        let plain = integration.environment(paneID: "pane-1", shell: nil, inherited: ["DRAKKAR_ADD_DIRS": "/stale"])
        #expect(plain["DRAKKAR_ADD_DIRS"] == "")
    }

    @Test("A shell pane gets its project's folder of flow plugins; a pane without one gets it emptied")
    func flowPluginsEnvironment() {
        let integration = ShellIntegration(folder: folder)
        let plugins = URL(filePath: "/support/flow-plugins/claude/projects/app-0a1b2c/", directoryHint: .isDirectory)
        let pane = integration.environment(
            paneID: "pane-1",
            shell: nil,
            inherited: [:],
            flowPlugins: [.claude: plugins]
        )
        #expect(pane["DRAKKAR_FLOW_PLUGINS"] == "/support/flow-plugins/claude/projects/app-0a1b2c/")
        let plain = integration.environment(paneID: "pane-1", shell: nil, inherited: ["DRAKKAR_FLOW_PLUGINS": "/stale"])
        #expect(plain["DRAKKAR_FLOW_PLUGINS"] == "")
    }

    @Test("The shim adds the folder each flow plugin's link leads to, after --add-dir and before --mcp-config")
    func flowPlugins() async throws {
        let setup = try ShimSetup(mcpConfig: "/support/mcp.json")
        let folder = try setup.temp.folder("flow plugins/projects/app-0a1b2c")
        let plugins = folder.path(percentEncoded: false)
        let built = try setup.temp.folder("flow plugins/built/one")
        let team = try setup.temp.folder("flow plugins/imported/team@1")
        let link = folder.appending(path: "drakkar", directoryHint: .notDirectory)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: built)
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "team"), withDestinationURL: team)
        let options = ["--plugin-dir", PathKey.real(team), "--plugin-dir", PathKey.real(built)]
        let linked = try await setup.run(
            ["hi"],
            environment: ["DRAKKAR_FLOW_PLUGINS": plugins, "DRAKKAR_ADD_DIRS": "/l/ws-3/front"]
        )
        #expect(
            linked.arguments == [
                "--add-dir", "/l/ws-3/front",
            ] + options + ["--mcp-config", "/support/mcp.json", "--settings", setup.settingsFile, "hi"]
        )
        let mine = try await setup.run(["--plugin-dir", "mine"], environment: ["DRAKKAR_FLOW_PLUGINS": plugins])
        #expect(
            mine.arguments == options + [
                "--mcp-config", "/support/mcp.json", "--settings", setup.settingsFile, "--plugin-dir", "mine",
            ]
        )
        // The next claude gets the folder the link leads to then; the first keeps the one it was given.
        let rebuilt = try setup.temp.folder("flow plugins/built/two")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: rebuilt)
        let later = try await setup.run(["hi"], environment: ["DRAKKAR_FLOW_PLUGINS": plugins])
        #expect(later.arguments.contains(PathKey.real(rebuilt)) && !later.arguments.contains(PathKey.real(built)))
        let missing = try await setup.run(["hi"], environment: ["DRAKKAR_FLOW_PLUGINS": plugins + "-gone"])
        #expect(missing.arguments == ["--mcp-config", "/support/mcp.json", "--settings", setup.settingsFile, "hi"])
        for skipped in [["-p", "hi"], ["--settings", "mine.json"]] {
            #expect(try await setup.run(skipped, environment: ["DRAKKAR_FLOW_PLUGINS": plugins]).arguments == skipped)
        }
        let inside = try await setup.run(["hi"], environment: ["DRAKKAR_FLOW_PLUGINS": plugins, "CLAUDECODE": "1"])
        #expect(inside.arguments == ["hi"])
    }

    @Test(
        "The shim adds each folder read beside the pane's with --add-dir before --settings, unless the user gave one"
    )
    func addDirs() async throws {
        let setup = try ShimSetup()
        let dirs = ["DRAKKAR_ADD_DIRS": "/l/ws-3/front end/\n/l/ws-3/st*r"]
        let run = try await setup.run(["fix it", "--model", "opus"], environment: dirs)
        #expect(
            run.arguments == [
                "--add-dir", "/l/ws-3/front end/", "--add-dir", "/l/ws-3/st*r", "--settings", setup.settingsFile,
                "fix it", "--model", "opus",
            ]
        )
        #expect(run.environment["CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD"] == "1")

        let own = try await setup.run(["--add-dir", "/mine"], environment: dirs)
        #expect(own.arguments == ["--settings", setup.settingsFile, "--add-dir", "/mine"])
        #expect(own.environment["CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD"] == nil)
        let ownJoined = try await setup.run(["--add-dir=/mine"], environment: dirs)
        #expect(ownJoined.arguments == ["--settings", setup.settingsFile, "--add-dir=/mine"])

        let print = try await setup.run(["-p", "hi"], environment: dirs)
        #expect(print.arguments == ["-p", "hi"])
        let notLinked = try await setup.run(["hi"], environment: ["DRAKKAR_ADD_DIRS": ""])
        #expect(notLinked.arguments == ["--settings", setup.settingsFile, "hi"])
    }

    @Test("The shim skips itself and another Drakkar's shim on PATH, then tries the install folders")
    func lookup() async throws {
        let setup = try ShimSetup()
        let other = ShellIntegration(folder: AppSupportFolder(url: setup.temp.url.appending(path: "other")))
        try ClaudeShim(file: other.shim(of: ClaudeAgent.shellCommand)).write(
            address: setup.endpoint.address,
            settingsFile: URL(filePath: "/other.json"),
            fallbacks: LoginShellAgentLocator.claudePaths(home: setup.home)
        )
        let path = [
            setup.integration.binDirectory.path(percentEncoded: false),
            other.binDirectory.path(percentEncoded: false),
            setup.realBin.path(percentEncoded: false),
            "/usr/bin:/bin",
        ].joined(separator: ":")
        let run = try await setup.run(["a"], environment: ["PATH": path])
        #expect(run.arguments == ["--settings", setup.settingsFile, "a"])
        #expect(run.status == 0)

        let fromHome = try await setup.run(["b"], environment: ["PATH": "/usr/bin:/bin"], fake: .home)
        #expect(fromHome.arguments == ["--settings", setup.settingsFile, "b"])

        let missing = try await setup.run(["c"], environment: ["PATH": "/usr/bin:/bin"], fake: nil)
        #expect(missing.status == 127)
    }

    @Test("A shim given its claude runs that one, with the hooks, though another claude is first on PATH")
    func givenClaude() async throws {
        let setup = try ShimSetup(claude: .home)
        let decoy = try setup.temp.write("#!/bin/sh\nexit 3\n", to: "decoy bin/claude")
        let decoyPath = decoy.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: decoyPath)
        let bins = [setup.integration.binDirectory, decoy.deletingLastPathComponent()]
        let path = bins.map { $0.path(percentEncoded: false) }.joined(separator: ":") + ":/usr/bin:/bin"
        let run = try await setup.run(["a"], environment: ["PATH": path], fake: .home)
        #expect(run.arguments == ["--settings", setup.settingsFile, "a"])
        #expect(run.environment["DRAKKAR_AGENT_ID"] == "pane-7")
        #expect(run.status == 0)

        let missing = try await setup.run(["b"], environment: ["PATH": path], fake: nil)
        #expect(missing.status == 127)
    }

    @Test("zsh in a pane defines claude, reads the user's startup files and gets its ZDOTDIR back")
    func zshStartup() async throws {
        let setup = try ShimSetup()
        try setup.integration.installShellFiles()
        try setup.temp.write("export FROM_ZSHENV=1\n", to: "home/.zshenv")
        // An rc file that rebuilds PATH, as many do: the function must not depend on PATH.
        try setup.temp.write("export PATH=/usr/bin:/bin\nexport FROM_ZSHRC=1\n", to: "home/.zshrc")
        let environment = setup.integration.environment(paneID: "pane-7", shell: "/bin/zsh", inherited: [:])
        let result = try await SystemProcessRunner(environment: TestEnvironment.inherited).run(
            ProcessRequest(
                executable: "/bin/zsh",
                arguments: [
                    "-i", "-c",
                    "print -r -- \"$(whence -w claude) $FROM_ZSHENV $FROM_ZSHRC ${ZDOTDIR-unset}\"",
                ],
                environment: environment.merging([
                    "HOME": setup.home.path(percentEncoded: false), "GHOSTTY_RESOURCES_DIR": "",
                ]) { $1 },
                timeout: .seconds(60)
            )
        )
        #expect(result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines) == "claude: function 1 1 unset")
    }

    @Test("bash imports claude from the environment, even in the --posix mode of Ghostty's integration")
    func bashFunction() async throws {
        let setup = try ShimSetup()
        let environment = setup.integration.environment(paneID: "pane-7", shell: "/bin/bash", inherited: [:])
        let run = try await setup.run(
            [],
            environment: environment.merging(["PATH": "/usr/bin:/bin"]) { $1 },
            fake: .home,
            through: ["/bin/bash", "--posix", "-c", "PATH=/usr/bin:/bin; claude --model opus"]
        )
        #expect(run.arguments == ["--settings", setup.settingsFile, "--model", "opus"])
        #expect(run.environment["DRAKKAR_AGENT_ID"] == "pane-7")
    }

    @Test("The startup files define ssh for zsh and bash")
    func sshInStartupFiles() {
        let integration = ShellIntegration(folder: folder)
        #expect(integration.zshenv.contains("  ssh() { \(ShellIntegration.sshFunctionBody) }\n"))
        let bash = integration.environment(paneID: "pane-1", shell: "/bin/bash", inherited: [:])
        #expect(bash["BASH_FUNC_ssh%%"] == "() { \(ShellIntegration.sshFunctionBody); }")
    }

    @Test("ssh typed in a pane goes out with xterm-256color for Ghostty's TERM and with any other TERM as it is")
    func sshTerm() async throws {
        let setup = try ShimSetup()
        try setup.integration.installShellFiles()
        let bin = try setup.temp.folder("fake ssh")
        _ = try setup.temp.write("#!/bin/sh\nprintf '%s %s\\n' \"$TERM\" \"$*\"\n", to: "fake ssh/ssh")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: bin.appending(path: "ssh").path(percentEncoded: false)
        )
        let path = bin.path(percentEncoded: false) + ":/usr/bin:/bin"
        func run(_ shell: [String], term: String) async throws -> String {
            let environment = setup.integration.environment(paneID: "pane-7", shell: shell[0], inherited: [:])
            let result = try await SystemProcessRunner(environment: TestEnvironment.inherited).run(
                ProcessRequest(
                    executable: shell[0],
                    arguments: Array(shell.dropFirst()),
                    environment: environment.merging([
                        "HOME": setup.home.path(percentEncoded: false), "GHOSTTY_RESOURCES_DIR": "", "TERM": term,
                        "PATH": path,
                    ]) { $1 },
                    timeout: .seconds(60)
                )
            )
            return result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let zsh = ["/bin/zsh", "-i", "-c", "ssh me@host -p 2222; print -r -- $TERM"]
        #expect(try await run(zsh, term: "xterm-ghostty") == "xterm-256color me@host -p 2222\nxterm-ghostty")
        #expect(try await run(zsh, term: "screen") == "screen me@host -p 2222\nscreen")
        let bash = ["/bin/bash", "--posix", "-c", "ssh me@host; echo \"$TERM\""]
        #expect(try await run(bash, term: "xterm-ghostty") == "xterm-256color me@host\nxterm-ghostty")

        // A function of the user's own, in their rc file, wins.
        _ = try setup.temp.write("ssh() { print -r -- mine \"$@\"; }\n", to: "home/.zshrc")
        #expect(try await run(["/bin/zsh", "-i", "-c", "ssh x"], term: "xterm-ghostty") == "mine x")
        // An alias of theirs still goes through the wrapper.
        _ = try setup.temp.write("alias ssh='ssh -A'\n", to: "home/.zshrc")
        #expect(try await run(["/bin/zsh", "-i", "-c", "ssh x"], term: "xterm-ghostty") == "xterm-256color -A x")
    }
}

/// A shim in a temporary support folder and a fake `claude` that records how it was run.
private struct ShimSetup {
    enum Place {
        case path, home
    }

    struct Run {
        var arguments: [String]
        var environment: [String: String]
        var status: Int32
        /// What the shim wrote to stderr.
        var errors: String
    }

    let temp: TempFolder
    let integration: ShellIntegration
    let endpoint: HookEndpoint
    let settingsFile: String
    let home: URL
    let realBin: URL

    /// Writes the shim; with `mcpConfig` it also adds Drakkar's MCP server, with `claude` it runs that, with `endpoint`
    /// it reaches that hook server instead of none, with `proxy` its runs without the settings file take those
    /// variables from the file beside it.
    init(
        mcpConfig: String? = nil,
        claude: Place? = nil,
        endpoint: HookEndpoint? = nil,
        proxy: [String: String]? = nil
    ) throws {
        temp = try TempFolder()
        integration = ShellIntegration(folder: AppSupportFolder(url: temp.url.appending(path: "support")))
        self.endpoint =
            try endpoint
            ?? HookEndpoint(
                url: try #require(URL(string: "http://127.0.0.1:50000/hook")),
                token: "secret-token"
            )
        settingsFile = temp.url.appending(path: "support/claude hooks.json").path(percentEncoded: false)
        home = try temp.folder("home")
        realBin = try temp.folder("real bin")
        let proxyFile = temp.url.appending(path: "support/\(ClaudeShim.proxyFileName)")
        if let proxy { try ShellShim.writeProxy(proxy, to: proxyFile) }
        try ClaudeShim(file: integration.shim(of: ClaudeAgent.shellCommand)).write(
            address: self.endpoint.address,
            settingsFile: URL(filePath: settingsFile),
            mcpConfigFile: mcpConfig.map { URL(filePath: $0) },
            proxyFile: proxy == nil ? nil : proxyFile,
            fallbacks: LoginShellAgentLocator.claudePaths(home: home),
            claude: claude.map { fake(at: $0) }
        )
    }

    /// Where ``run(_:environment:fake:through:)`` puts the fake `claude` at `place`.
    func fake(at place: Place) -> URL {
        switch place {
        case .path: realBin.appending(path: "claude")
        case .home: home.appending(path: ".local/bin/claude")
        }
    }

    /// A `claude` that writes its arguments and environment next to itself.
    private func installFake(in folder: URL) throws {
        let log = temp.url.path(percentEncoded: false)
        let script = """
            #!/bin/sh
            for arg in "$@"; do printf '%s\\n' "$arg"; done > '\(log)/argv'
            env > '\(log)/env'

            """
        let file = folder.appending(path: "claude")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(script.utf8).write(to: file)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: file.path(percentEncoded: false)
        )
    }

    /// Runs the shim, or `command` when given, with `arguments` in a pane `pane-7`, with the fake
    /// `claude` at `fake`.
    func run(
        _ arguments: [String],
        environment: [String: String] = [:],
        fake: Place? = .path,
        through command: [String]? = nil
    ) async throws -> Run {
        try? FileManager.default.removeItem(at: realBin.appending(path: "claude"))
        try? FileManager.default.removeItem(at: home.appending(path: ".local/bin/claude"))
        switch fake {
        case .path: try installFake(in: realBin)
        case .home: try installFake(in: home.appending(path: ".local/bin"))
        case nil: break
        }
        try? FileManager.default.removeItem(at: temp.url.appending(path: "argv"))
        var variables = [
            "PATH": [integration.binDirectory, realBin].map { $0.path(percentEncoded: false) }.joined(separator: ":")
                + ":/usr/bin:/bin",
            "DRAKKAR_PANE_ID": "pane-7",
            "DRAKKAR_AGENT_ID": "",
            "DRAKKAR_SHIMS": "",
            "CLAUDECODE": "",
            "NO_PROXY": "corp.example",
            "no_proxy": "",
        ]
        variables.merge(environment) { $1 }
        // Only a guard against a hang: under the parallel suite a freshly written script took over 20 s
        // to run to its end.
        let result = try await SystemProcessRunner(environment: TestEnvironment.inherited).run(
            ProcessRequest(
                executable: command?.first
                    ?? integration.shim(of: ClaudeAgent.shellCommand).path(percentEncoded: false),
                arguments: command.map { Array($0.dropFirst()) } ?? arguments,
                environment: variables,
                timeout: .seconds(60)
            )
        )
        let argv = (try? String(contentsOf: temp.url.appending(path: "argv"), encoding: .utf8)) ?? ""
        let env = (try? String(contentsOf: temp.url.appending(path: "env"), encoding: .utf8)) ?? ""
        var parsed: [String: String] = [:]
        for line in env.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2, !parts[1].isEmpty { parsed[String(parts[0])] = String(parts[1]) }
        }
        return Run(
            arguments: argv.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init),
            environment: parsed,
            status: result.status,
            errors: String(bytes: result.stderr, encoding: .utf8) ?? ""
        )
    }
}
