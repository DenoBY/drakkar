import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("The Codex a server's host installs and signs in")
struct CodexSetupTests {
    /// Runs only with its `CODEX_HOME` there, as Codex does, and signs in as told by files beside it: `device` is what `login --device-auth` prints before it ends with the
    /// status in `status`; a key given on its input lands in `key`.
    private static let program = #"""
        #!/bin/bash
        here=${0%/*}
        [ -d "$CODEX_HOME" ] || { echo "CODEX_HOME points to a path that does not exist" >&2; exit 1; }
        case "$*" in
        "login status") [ -e "$here/signed-in" ] ;;
        "login --device-auth") cat "$here/device" >&2; exit "$(cat "$here/status")" ;;
        "login --with-api-key") cat >"$here/key"; printf '%s' "$*" >"$here/words"; touch "$here/signed-in" ;;
        logout) rm "$here/signed-in" ;;
        app-server)
          while IFS= read -r line; do
            case "$line" in
            *'"initialize"'*) echo '{"id":1,"result":{}}' ;;
            *rateLimits*) echo '{"id":3,'"$(cat "$here/limits")"'}' ;;
            *account*read*) echo '{"id":2,"result":{"account":'"$(cat "$here/account")"',"requiresOpenaiAuth":true}}' ;;
            esac
          done ;;
        esac
        """#

    private struct Server {
        let root: URL
        let setup: CodexSetup
        let beside: URL

        init() throws {
            root = try LocalDisk().makeFolder(named: "drakkar-codex-setup")
            setup = CodexSetup(
                folders: AgentSetupFolders(
                    root: root.appending(path: "codex", directoryHint: .isDirectory),
                    secrets: root.appending(path: "secrets", directoryHint: .isDirectory),
                    home: root.path(percentEncoded: false),
                    machine: "m1"
                ),
                platform: RecordingPlatform(),
                hostEnvironment: ["HTTPS_PROXY": "http://host:2"],
                commandCheck: { ["/drakkar-host", "command-check"] + $0.arguments }
            )
            let program = root.appending(path: "codex/versions/0.180.0/linux-arm64/bin/codex")
            try ProcessStarts.writeProgram(CodexSetupTests.program, to: program)
            beside = program.deletingLastPathComponent()
        }

        func put(_ text: String, in name: String) throws {
            try Data(text.utf8).write(to: beside.appending(path: name))
        }

        func remove() { try? FileManager.default.removeItem(at: root) }

        func text(_ path: String) -> String? { try? String(contentsOf: root.appending(path: path), encoding: .utf8) }
    }

    private static func file(_ path: String, _ text: String?, sha: String? = nil) -> AgentInstructionFile {
        let data = text.map { Data($0.utf8) }
        return AgentInstructionFile(
            path: path,
            sha256: sha ?? SHA256Digest.hex(of: data ?? Data()),
            executable: false,
            content: data
        )
    }

    @Test("Skills of ~/.agents go to the home of the server's agents, those of ~/.codex to its CODEX_HOME")
    func skills() async throws {
        let server = try Server()
        defer { server.remove() }
        let mine = Self.file(".agents/skills/mine/SKILL.md", "mine")
        let first = try await server.setup.instructions.sync([
            mine, Self.file("skills/old/SKILL.md", "old"), Self.file(".agents/skills/.system/x/SKILL.md", "x"),
            Self.file(".agents/skills/../../.ssh/config", "x"),
        ])
        #expect(first.written == 2 && first.refused.count == 2)
        #expect(server.text(".agents/skills/mine/SKILL.md") == "mine")
        #expect(server.text("codex/config/skills/old/SKILL.md") == "old")
        let second = try await server.setup.instructions.sync([Self.file(mine.path, nil, sha: mine.sha256)])
        #expect(second.removed == 1 && second.missing.isEmpty)
        let third = try await server.setup.instructions.sync([])
        #expect(third.removed == 1)
        #expect(!FileManager.default.fileExists(atPath: server.root.appending(path: ".agents/skills/mine").path()))
    }

    @Test("A skill the server's user has in the home, or changed there, is neither replaced nor removed")
    func usersOwnSkills() async throws {
        let server = try Server()
        defer { server.remove() }
        let (theirs, changed) = (".agents/skills/theirs/SKILL.md", ".agents/skills/changed/SKILL.md")
        func write(_ text: String, to path: String) throws {
            let file = server.root.appending(path: path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(text.utf8).write(to: file)
        }
        try write("same", to: theirs)
        let sync = server.setup.instructions
        #expect(try await sync.sync([Self.file(theirs, "same"), Self.file(changed, "sent")]).refused == [theirs])
        try write("edited there", to: changed)
        let newer = [Self.file(theirs, "new"), Self.file(changed, "new")]
        #expect(try await sync.sync(newer).refused == [theirs, changed])
        #expect(try await sync.sync([]).removed == 0)
        #expect(server.text(theirs) == "same" && server.text(changed) == "edited there")
    }

    private static func lines(_ stream: AsyncStream<AgentLoginLine>) async -> [AgentLoginLine] {
        var lines: [AgentLoginLine] = []
        for await line in stream { lines.append(line) }
        return lines
    }

    @Test("Signing in with an account tells the page and the code, then that it is in")
    func account() async throws {
        let server = try Server()
        defer { server.remove() }
        try server.put(
            "Open\n  https://auth.openai.com/codex/device\nEnter (expires in 15 minutes)\n  TEST-C0DE1\n",
            in: "device"
        )
        try server.put("0", in: "status")
        let lines = await Self.lines(await server.setup.signIn.login(UUID()))
        guard case .enterCode("TEST-C0DE1", page: "https://auth.openai.com/codex/device", let end) = lines.first else {
            Issue.record("\(lines.count) lines")
            return
        }
        #expect(end.timeIntervalSinceNow > 14 * 60)
        #expect(lines.last == .signedIn)
    }

    @Test("OpenAI refusing the server is a failure of its own")
    func refused() async throws {
        let server = try Server()
        defer { server.remove() }
        try server.put("Error logging in: device code request failed with status 403 Forbidden\n", in: "device")
        try server.put("1", in: "status")
        let lines = await Self.lines(await server.setup.signIn.login(UUID()))
        #expect(lines == [.failed(.refusedByMaker(status: 403))])
        #expect(
            AgentSetupFailure.refusedByMaker(status: 403).sentence(of: .codex) == "OpenAI refused this server (403)"
        )
    }

    @Test("An API key goes to Codex on its input, never on its command line")
    func key() async throws {
        let server = try Server()
        defer { server.remove() }
        try server.put(#"{"type":"apiKey"}"#, in: "account")
        #expect(try await server.setup.signIn.status() == AgentAuthStatus(method: .none, signedIn: false))
        try await server.setup.signIn.setToken(.apiKey, " sk-test \n")
        #expect(try String(contentsOf: server.beside.appending(path: "key"), encoding: .utf8) == "sk-test\n")
        #expect(
            try String(contentsOf: server.beside.appending(path: "words"), encoding: .utf8) == "login --with-api-key"
        )
        #expect(try await server.setup.signIn.status() == AgentAuthStatus(method: .apiKey, signedIn: true))
        try await server.setup.signIn.logout()
        #expect(await server.setup.isSignedIn() == false)
    }

    @Test(
        "An account OpenAI takes no more is signed out, though Codex still has it",
        arguments: [
            (#""result":{}"#, true),
            (#""error":{"code":-1,"message":"Please log out and sign in again."}"#, false),
            (#""error":{"code":-1,"message":"error sending request"}"#, true),
        ]
    )
    func expired(limits: String, isSignedIn: Bool) async throws {
        let server = try Server()
        defer { server.remove() }
        try server.put("", in: "signed-in")
        try server.put(#"{"type":"chatgpt","email":"sam@example.com","planType":"plus"}"#, in: "account")
        try server.put(limits, in: "limits")
        let expected = AgentAuthStatus(method: .account, signedIn: isSignedIn, email: "sam@example.com")
        #expect(try await server.setup.signIn.status() == expected)
    }

    @Test("A server starts automations with the agents installed there, but not with one signed out")
    func startable() async throws {
        let server = try Server()
        defer { server.remove() }
        let host = ServerHostFolders(
            root: server.root,
            secrets: server.root.appending(path: "secrets", directoryHint: .isDirectory),
            home: server.root.path(percentEncoded: false),
            machine: "m1"
        )
        let parts = CodexServerParts(
            sockets: CodexSockets(temporary: server.root, support: server.root),
            dialer: NoServer(),
            commandCheck: \.arguments
        )
        let platform = RecordingPlatform()
        let adapters = HostAgentAdapters([
            ClaudeHostAdapter.onServer(in: host, platform: platform, hostEnvironment: [:]).adapter,
            CodexHostAdapter.onServer(in: host, platform: platform, hostEnvironment: [:], parts: parts).adapter,
        ])
        #expect(await adapters.startable(for: .automations) == [])
        try server.put("", in: "signed-in")
        try server.put(#"{"type":"chatgpt","email":"sam@example.com","planType":"plus"}"#, in: "account")
        try server.put(#""result":{}"#, in: "limits")
        #expect(await adapters.startable(for: .automations) == [.codex])
    }

    private struct NoServer: CodexServerDialing {
        func connect(to path: String) async throws -> any CodexByteLink { throw CodexWireError.closed }
    }

    @Test("One proxy serves both agents; a tab gets it by its file, not by its environment")
    func proxy() throws {
        let server = try Server()
        defer { server.remove() }
        #expect(server.setup.agentEnvironment()["HTTPS_PROXY"] == "http://host:2")
        let given = AgentProxy(address: "http://p.example:3128", user: "u", password: "p", bypass: "")
        try HostAgentProxy(secrets: server.setup.folders.secrets, hostEnvironment: [:]).keep(given)
        #expect(server.setup.givenProxy() == given)
        #expect(server.setup.agentEnvironment()["HTTPS_PROXY"] == nil)
        #expect(server.setup.ownProgram()?.environment["HTTPS_PROXY"] == "http://u:p@p.example:3128")
        #expect(server.setup.agentSettingsEnvironment() == given.variables)
    }

    @Test(
        "An archive is checked, unpacked whole and becomes the version new agents start",
        .enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/curl"), "curl reads the archive")
    )
    func install() async throws {
        let server = try Server()
        defer { server.remove() }
        let package = server.root.appending(path: "package/vendor/linux/bin", directoryHint: .isDirectory)
        try ProcessStarts.writeProgram("#!/bin/sh\n", to: package.appending(path: "codex"))
        let archive = server.root.appending(path: "codex.tgz").path(percentEncoded: false)
        let packed = try await TestProcesses().run(
            ProcessRequest(
                executable: "/usr/bin/tar",
                arguments: ["-czf", archive, "-C", server.root.path(percentEncoded: false), "package"]
            )
        )
        #expect(packed.succeeded)
        let digest = try await TestProcesses().run(
            ProcessRequest(executable: "/usr/bin/shasum", arguments: ["-a", "512", archive])
        )
        let sha512 = String(try #require(digest.stdoutText.split(separator: " ").first))
        for (checksum, isTaken) in [("00", false), (sha512, true)] {
            let installer = AgentInstaller(
                .codex,
                releases: FileReleases(archive: archive, sha512: checksum),
                folders: server.setup.folders,
                platform: RecordingPlatform(),
                proxy: { [:] }
            )
            var last: AgentInstallLine?
            for await line in await installer.install(nil) { last = line }
            let version = try #require(AgentVersion("0.181.0"))
            #expect(last == (isTaken ? .installed(version) : .failed(.checksumMismatch)))
            #expect(installer.installed().contains(version) == isTaken)
        }
    }

    private struct FileReleases: AgentReleases {
        let archive: String
        let sha512: String
        var program: String { "bin/codex" }

        func linuxPlatform(arch: String, musl: Bool) -> String? { "linux-arm64" }

        func latest(_ fetch: AgentReleaseFetch) async throws(AgentSetupFailure) -> AgentVersion {
            guard let version = AgentVersion("0.181.0") else { throw .unknownVersion("0.181.0") }
            return version
        }

        func download(of version: AgentVersion, for platform: String, _ fetch: AgentReleaseFetch)
            async throws(AgentSetupFailure) -> AgentDownload
        {
            AgentDownload(url: "file://" + archive, checksum: .sha512(sha512), content: .archive(depth: 3))
        }
    }
}
