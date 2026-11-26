import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

/// The hook files, the shim and the status line of this Mac's agents keep their format byte for byte
/// (``HookFileSamples``): agents already running read them, and the shim and the scripts are run as they are.
@Suite("Hook file samples")
struct HookFileSamplesTests {
    private let endpoint = HookEndpoint(url: URL(string: "http://127.0.0.1:41234/hook")!, token: "t0k3n")
    private let support = URL(filePath: "/Users/someone/Library/Application Support/Drakkar")
    private var hooks: URL { support.appending(path: "hooks") }

    @Test("The settings files and the MCP config are the samples'")
    func settings() {
        let paths = WorktreeHooks.Paths(
            create: hooks.appending(path: "worktree-create"),
            remove: hooks.appending(path: "worktree-remove")
        )
        let statusLine = hooks.appending(path: "statusline")
        let settings = HookSettings.json(for: endpoint.address, worktreeHooks: paths, statusLine: statusLine)
        #expect(String(bytes: settings, encoding: .utf8) == HookFileSamples.settings)
        let clean = HookSettings.cleanJSON(for: endpoint.address, statusLine: statusLine)
        #expect(String(bytes: clean, encoding: .utf8) == HookFileSamples.cleanSettings)
        #expect(String(bytes: MCPConfig.json(for: endpoint.address), encoding: .utf8) == HookFileSamples.mcpConfig)
    }

    @Test("The status line, the worktree hooks and the shim are the samples'")
    func scripts() {
        #expect(StatusLineScript.script(answerWithin: 2) == HookFileSamples.statusLine)
        #expect(WorktreeHooks.createScript == HookFileSamples.worktreeCreate)
        #expect(WorktreeHooks.removeScript == HookFileSamples.worktreeRemove)
        let integration = ShellIntegration(folder: AppSupportFolder(url: support))
        let shim = ClaudeShim(file: integration.shim(of: ClaudeAdapter.shellCommand))
        let script = shim.script(
            address: endpoint.address,
            settingsFile: support.appending(path: "claude-hooks.json"),
            mcpConfigFile: support.appending(path: "claude-mcp.json"),
            proxyFile: support.appending(path: ClaudeShim.proxyFileName),
            fallbacks: ["/Users/someone/.local/bin/claude", "/opt/homebrew/bin/claude"]
        )
        #expect(script == HookFileSamples.shim)
    }

    @Test("This Mac's profile writes the samples' scripts and MCP config, owner-only, and settings naming them")
    func written() throws {
        let temp = try TempFolder()
        let folder = AppSupportFolder(url: temp.url)
        let files = try MacAgentFiles.write(for: endpoint, in: folder, shim: ShellIntegration(folder: folder))
        let scripts = WorktreeHooks.paths(in: temp.url)
        let statusLine = StatusLineScript.path(in: temp.url)
        func text(_ file: URL) throws -> String { try String(contentsOf: file, encoding: .utf8) }
        func mode(_ file: URL) throws -> Int? {
            try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.posixPermissions]
                as? Int
        }
        #expect(try text(statusLine) == HookFileSamples.statusLine)
        #expect(try text(scripts.create) == HookFileSamples.worktreeCreate)
        #expect(try text(scripts.remove) == HookFileSamples.worktreeRemove)
        let mcpConfig = try #require(files.mcpConfig)
        #expect(try text(mcpConfig) == HookFileSamples.mcpConfig)
        for script in [statusLine, scripts.create, scripts.remove] { #expect(try mode(script) == 0o700) }
        #expect(try mode(mcpConfig) == 0o600)
        // The settings as the app always wrote them: what the umask gives a new file.
        let plain = temp.url.appending(path: "plain")
        #expect(FileManager.default.createFile(atPath: plain.path(percentEncoded: false), contents: Data()))
        #expect(try mode(files.settings) == mode(plain))
        #expect(try files.cleanSettings.map(mode) == mode(plain))
        let settings = HookSettings.json(for: endpoint.address, worktreeHooks: scripts, statusLine: statusLine)
        #expect(try Data(contentsOf: files.settings) == settings)
        let clean = try #require(files.cleanSettings)
        #expect(try Data(contentsOf: clean) == HookSettings.cleanJSON(for: endpoint.address, statusLine: statusLine))
    }
}
