import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarHost

@Suite("The Mac's Claude Code settings and instructions on a server")
struct ClaudeConfigSyncTests {
    private func folders(_ root: URL) -> ClaudeSetupFolders {
        ClaudeSetupFolders(
            root: root.appending(path: "claude"),
            secrets: root.appending(path: "secrets"),
            home: root.path(percentEncoded: false),
            machine: "test"
        )
    }

    private func file(_ path: String, _ text: String?, sha: String? = nil) -> ClaudeInstructionFile {
        let data = text.map { Data($0.utf8) }
        return ClaudeInstructionFile(
            path: path,
            sha256: sha ?? SHA256Digest.hex(of: data ?? Data()),
            executable: path.hasSuffix(".sh"),
            content: data
        )
    }

    @Test("Instructions: written, kept by hash, removed when the Mac drops them; the server's own files stay")
    func instructions() async throws {
        let root = try LocalDisk().makeFolder(named: "drakkar-claude-sync")
        defer { try? FileManager.default.removeItem(at: root) }
        let folders = folders(root)
        let sync = ClaudeConfigSync(folders: folders)
        let first = try await sync.syncInstructions([
            file("CLAUDE.md", "be brief"), file("skills/s/SKILL.md", "skill"), file("skills/s/run.sh", "echo"),
            file("settings.json", "{}"),
        ])
        #expect(first.written == 3 && first.refused == ["settings.json"] && first.missing.isEmpty)
        let script = folders.config.appending(path: "skills/s/run.sh").path(percentEncoded: false)
        #expect(FileManager.default.isExecutableFile(atPath: script))
        let own = folders.config.appending(path: "skills/mine/SKILL.md")
        try FileManager.default.createDirectory(at: own.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("server's".utf8).write(to: own)
        let skill = SHA256Digest.hex(of: Data("skill".utf8))
        let second = try await sync.syncInstructions([
            file("CLAUDE.md", "be brief, again"), file("skills/s/SKILL.md", nil, sha: skill),
            file("agents/new.md", nil, sha: "00"),
        ])
        #expect(second.written == 1 && second.removed == 1 && second.missing == ["agents/new.md"])
        #expect(!FileManager.default.fileExists(atPath: script))
        #expect(FileManager.default.fileExists(atPath: own.path(percentEncoded: false)))
        #expect(await sync.instructions().keys.sorted() == ["CLAUDE.md", "skills/s/SKILL.md"])
    }

    @Test("Instructions: a file the Mac dropped that could not be removed is removed by the next sync")
    func removalThatFailedIsTriedAgain() async throws {
        let root = try LocalDisk().makeFolder(named: "drakkar-claude-sync")
        defer { try? FileManager.default.removeItem(at: root) }
        let folders = folders(root)
        let sync = ClaudeConfigSync(folders: folders)
        _ = try await sync.syncInstructions([file("CLAUDE.md", "be brief"), file("skills/s/SKILL.md", "skill")])
        let skills = folders.config.appending(path: "skills/s").path(percentEncoded: false)
        let skill = skills + "/SKILL.md"
        let disk = FileManager.default
        defer { try? disk.setAttributes([.posixPermissions: 0o700], ofItemAtPath: skills) }
        // A folder the host cannot write: its file stays.
        try disk.setAttributes([.posixPermissions: 0o500], ofItemAtPath: skills)
        let refused = try await sync.syncInstructions([file("CLAUDE.md", "be brief")])
        #expect(refused.removed == 0)
        #expect(disk.fileExists(atPath: skill))
        try disk.setAttributes([.posixPermissions: 0o700], ofItemAtPath: skills)
        let again = try await sync.syncInstructions([file("CLAUDE.md", "be brief")])
        #expect(again.removed == 1)
        #expect(!disk.fileExists(atPath: skill))
        #expect(await sync.instructions().keys.sorted() == ["CLAUDE.md"])
    }

    @Test("Settings: the Mac's carried keys in but its proxy, its skipped listed, the server's own keys kept")
    func settings() async throws {
        let root = try LocalDisk().makeFolder(named: "drakkar-claude-sync")
        defer { try? FileManager.default.removeItem(at: root) }
        let folders = folders(root)
        let sync = ClaudeConfigSync(folders: folders)
        try FileManager.default.createDirectory(at: folders.config, withIntermediateDirectories: true)
        try Data(#"{"theme":"light","skipDangerousModePermissionPrompt":true}"#.utf8).write(to: folders.settings)
        let result = try await sync.syncSettings([
            "env": ["HTTPS_PROXY": "http://p:1", "no_proxy": "a", "ALL_PROXY": "socks5://s:1", "DEBUG": "1"],
            "theme": "dark", "hooks": [:], "permissions": ["defaultMode": "plan"],
        ])
        #expect(result.skipped == [ClaudeSettingsSkip(key: "hooks", reason: .macProgram)])
        var written = try sync.settings()
        #expect(written["theme"] == "dark" && written["skipDangerousModePermissionPrompt"] == true)
        #expect(written["env"] == ["DEBUG": "1"])
        _ = try await sync.syncSettings(["env": ["DEBUG": "1"]])
        written = try sync.settings()
        #expect(written["theme"] == nil && written["permissions"] == nil)
        #expect(written["skipDangerousModePermissionPrompt"] == true)
    }

    @Test("The proxy the Mac gives is kept 0600, wins over the host's own, and drops one an older sync carried")
    func proxy() throws {
        let root = try LocalDisk().makeFolder(named: "drakkar-claude-proxy")
        defer { try? FileManager.default.removeItem(at: root) }
        let folders = folders(root)
        try FileManager.default.createDirectory(at: folders.config, withIntermediateDirectories: true)
        try Data(#"{"env":{"HTTPS_PROXY":"http://old:1","https_proxy":"http://old:1","DEBUG":"1"},"x":"y"}"#.utf8)
            .write(to: folders.settings)
        let keeper = ClaudeProxy(folders: folders)
        let host = ["HTTPS_PROXY": "http://host:2", "PATH": "/bin"]
        #expect(HostClaudeEnvironment.proxy(given: keeper.kept(), host: host) == ["HTTPS_PROXY": "http://host:2"])

        let given = AgentProxy(address: "http://p.example:3128", user: "u", password: "p@ss", bypass: "corp")
        try keeper.keep(given)
        #expect(keeper.kept() == given)
        let mode = try FileManager.default.attributesOfItem(atPath: folders.proxy.path(percentEncoded: false))[
            .posixPermissions] as? Int
        #expect(mode == 0o600)
        let settings = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: folders.settings))
        #expect(settings == ["env": ["DEBUG": "1"], "x": "y"])
        let environment = HostClaudeEnvironment.variables(
            folders: folders,
            proxy: HostClaudeEnvironment.proxy(given: keeper.kept(), host: host),
            signIn: ("CLAUDE_CODE_OAUTH_TOKEN", "t"),
            language: nil
        )
        #expect(environment["HTTPS_PROXY"] == "http://u:p%40ss@p.example:3128")
        #expect(environment["http_proxy"] == "http://u:p%40ss@p.example:3128")
        #expect(environment["NO_PROXY"] == "corp,127.0.0.1,localhost")
        #expect(environment["DISABLE_AUTOUPDATER"] == "1" && environment["CLAUDE_CODE_OAUTH_TOKEN"] == "t")
        #expect(environment["CLAUDE_CONFIG_DIR"] == folders.config.path(percentEncoded: false))

        try keeper.keep(nil)
        #expect(keeper.kept() == nil)
        #expect(!FileManager.default.fileExists(atPath: folders.proxy.path(percentEncoded: false)))
        let fallback = HostClaudeEnvironment.variables(
            folders: folders,
            proxy: HostClaudeEnvironment.proxy(given: keeper.kept(), host: host),
            signIn: nil,
            language: nil
        )
        #expect(fallback["HTTPS_PROXY"] == "http://host:2" && fallback["NO_PROXY"] == "127.0.0.1,localhost")
    }
}

@Test("The sign-in page is the URL claude auth login prints after visit:, once the line is whole")
func signInPage() {
    let url = "https://claude.com/cai/oauth/authorize?code=true&client_id=9d1c&state=x"
    #expect(
        ClaudeAuth.signInPage(in: "Opening browser to sign in…\nIf the browser didn't open, visit: \(url)\nPaste")
            == url
    )
    // Claude Code 2.1.332 prints the URL on the line after visit:.
    #expect(
        ClaudeAuth.signInPage(in: "Opening browser to sign in…\nIf the browser didn't open, visit:\n\(url)\nPaste")
            == url
    )
    #expect(ClaudeAuth.signInPage(in: "If the browser didn't open, visit:\n") == nil)
    #expect(ClaudeAuth.signInPage(in: "If the browser didn't open, visit: \(url)") == nil)
    #expect(ClaudeAuth.signInPage(in: "visit: http://evil\n") == nil)
}
