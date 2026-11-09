import DrakkarModel
import Foundation
import Testing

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
        let settings = HookSettings.json(for: endpoint, worktreeHooks: paths, statusLine: statusLine)
        #expect(String(bytes: settings, encoding: .utf8) == HookFileSamples.settings)
        let clean = HookSettings.cleanJSON(for: endpoint, statusLine: statusLine)
        #expect(String(bytes: clean, encoding: .utf8) == HookFileSamples.cleanSettings)
        #expect(String(bytes: MCPConfig.json(for: endpoint), encoding: .utf8) == HookFileSamples.mcpConfig)
    }

    @Test("The status line, the worktree hooks and the shim are the samples'")
    func scripts() {
        #expect(StatusLineScript.script(answerWithin: 2) == HookFileSamples.statusLine)
        #expect(WorktreeHooks.createScript == HookFileSamples.worktreeCreate)
        #expect(WorktreeHooks.removeScript == HookFileSamples.worktreeRemove)
        let shim = ClaudeShim(integration: ShellIntegration(folder: AppSupportFolder(url: support)))
        let script = shim.script(
            endpoint: endpoint,
            settingsFile: support.appending(path: "claude-hooks.json"),
            mcpConfigFile: support.appending(path: "claude-mcp.json"),
            fallbacks: ["/Users/someone/.local/bin/claude", "/opt/homebrew/bin/claude"]
        )
        #expect(script == HookFileSamples.shim)
    }
}
