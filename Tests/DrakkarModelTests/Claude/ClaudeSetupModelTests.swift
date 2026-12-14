import DrakkarModel
import Foundation
import Testing

@Suite("What of the Mac's settings.json a server takes")
struct ClaudeSettingsTransferTests {
    /// The shape of a real user's file: a proxy, permissions, settings of how the agent works, of the interface, and
    /// keys bound to the Mac.
    private let mac: [String: JSONValue] = [
        "env": [
            "HTTPS_PROXY": "http://proxy.example:3128", "no_proxy": "corp", "ALL_PROXY": "socks5://s:1",
            "ANTHROPIC_API_KEY": "sk-…", "TOOL": "/Users/me/bin/tool", "DEBUG": "1",
        ],
        "permissions": [
            "allow": ["Bash(npm test:*)", "Read(/Users/me/notes/**)"],
            "defaultMode": "acceptEdits",
            "additionalDirectories": ["/Users/me/shared"],
        ],
        "model": "opus",
        "theme": "dark",
        "hooks": ["Stop": [["hooks": [["type": "command", "command": "notify"]]]]],
        "statusLine": ["type": "command", "command": "~/.claude/statusline.sh"],
        "apiKeyHelper": "/bin/helper",
        "enabledPlugins": ["x@y": true],
        "extraKnownMarketplaces": ["y": ["source": ["source": "github", "repo": "a/b"]]],
        "outputStyle": "Explanatory",
        "awsCredentialExport": "aws-export",
        "attribution": ["commit": "Co-Authored-By", "sessionUrl": false],
        "claudeMdExcludes": ["/Users/me/other/CLAUDE.md"],
    ]

    @Test("Permissions and settings of the agent go; the Mac's programs, paths, sign-in and interface stay, listed")
    func carried() {
        let carried = ClaudeSettingsTransfer.carried(from: mac)
        #expect(carried.settings["env"] == ["DEBUG": "1"])
        #expect(
            carried.settings["permissions"]
                == ["allow": ["Bash(npm test:*)"], "defaultMode": "acceptEdits", "additionalDirectories": []]
        )
        #expect(carried.settings["model"] == "opus")
        #expect(carried.settings["outputStyle"] == "Explanatory")
        #expect(carried.settings["attribution"] != nil)
        let skipped = carried.skipped.map { "\($0.key) \($0.reason.rawValue)" }
        #expect(
            skipped == [
                "apiKeyHelper macProgram", "awsCredentialExport macProgram", "claudeMdExcludes macPath",
                "enabledPlugins macProgram",
                "env.ANTHROPIC_API_KEY signIn", "env.TOOL macPath", "extraKnownMarketplaces macProgram",
                "hooks macProgram", "permissions.additionalDirectories macPath", "permissions.allow macPath",
                "statusLine macProgram", "theme macOnly",
            ]
        )
        #expect(Set(carried.settings.keys) == ["env", "permissions", "model", "outputStyle", "attribution"])
    }

    @Test("Each setting of how the agent works goes; the interface, notifications and updates stay as the Mac's own")
    func allowlist() {
        let agent: [String: JSONValue] = [
            "autoMode": ["classifyAllShell": true], "disableAutoMode": "disable", "useAutoModeDuringPlan": false,
            "skipDangerousModePermissionPrompt": true, "skipAutoPermissionPrompt": true,
            "modelSettings": [:], "effortLevel": "high", "maxEffortLevel": "xhigh", "alwaysThinkingEnabled": true,
            "fallbackModel": ["sonnet"], "advisorModel": "opus", "availableModels": ["opus"],
            "enforceAvailableModels": true, "fastMode": true, "fastModePerSessionOptIn": true,
            "switchModelsOnFlag": true, "ultracode": true, "promptCacheTtl": "1h", "subagentPromptCacheTtl": "5m",
            "language": "russian",
            "autoCompactEnabled": false, "autoCompactWindow": 100_000, "autoMemoryEnabled": false,
            "idleCompaction": true, "precomputeCompactionEnabled": true, "cleanupPeriodDays": 60,
            "bashOutputMaxChars": 40_000, "fileCheckpointingEnabled": false, "claudeMdExcludes": ["**/vendor/**"],
            "skillListingBudgetFraction": 0.02, "skillListingMaxDescChars": 300, "plansDirectory": "./plans",
            "includeCoAuthoredBy": false, "includeGitInstructions": false, "prUrlTemplate": "https://r/{number}",
            "agent": "reviewer", "sandbox": ["enabled": true], "worktree": ["sparsePaths": ["src"]],
            "crossSessionInbound": "hold", "isolatePeerMachines": true, "disableBundledSkills": true,
            "disableSkillShellExecution": true, "skillOverrides": [:], "enableWorkflows": true,
            "disableWorkflows": false, "workflowKeywordTriggerEnabled": false, "workflowSizeGuideline": "small",
            "enableArtifact": false, "disableArtifact": true, "enabledMcpjsonServers": ["db"],
            "disabledMcpjsonServers": ["web"], "enableAllProjectMcpServers": false,
            "allowedMcpServers": [["serverName": "db"]], "deniedMcpServers": [["serverName": "web"]],
        ]
        let interface: [String: JSONValue] = [
            "theme": "dark", "tui": "fullscreen", "voice": ["enabled": true], "voiceEnabled": true,
            "preferredNotifChannel": "terminal_bell", "inputNeededNotifEnabled": true, "spinnerTipsEnabled": false,
            "autoUpdatesChannel": "stable", "editorMode": "vim", "remoteControlAtStartup": true,
            "sshConfigs": [], "companyAnnouncements": ["hi"], "disableAllHooks": true,
            "httpHookAllowedEnvVars": ["X"], "forceLoginMethod": "claudeai", "modelOverrides": [:],
        ]
        let carried = ClaudeSettingsTransfer.carried(from: agent.merging(interface) { mine, _ in mine })
        #expect(carried.settings == agent)
        #expect(carried.skipped == interface.keys.sorted().map { ClaudeSettingsSkip(key: $0, reason: .macOnly) })
    }

    @Test("Of env the agent's own switches go; sign-in, provider, AWS, secrets and Mac paths stay, a proxy unlisted")
    func environment() {
        let env: [String: JSONValue] = [
            "MAX_THINKING_TOKENS": "16000", "BASH_DEFAULT_TIMEOUT_MS": "60000", "CLAUDE_CODE_MAX_OUTPUT_TOKENS": "8000",
            "BASH_MAX_OUTPUT_LENGTH": "30000",
            "CLAUDE_CODE_OAUTH_TOKEN": "t", "ANTHROPIC_BASE_URL": "https://gw", "ANTHROPIC_MODEL": "us.anthropic.x",
            "CLAUDE_CODE_USE_BEDROCK": "1", "CLAUDE_CODE_SKIP_VERTEX_AUTH": "1", "CLAUDE_CONFIG_DIR": "~/.c",
            "AWS_PROFILE": "work", "AWS_REGION": "us-east-1", "GOOGLE_APPLICATION_CREDENTIALS": "/srv/key.json",
            "GITHUB_TOKEN": "ghp", "NPM_TOKEN": "n", "MCP_CLIENT_SECRET": "s", "DB_PASSWORD": "p",
            "SENTRY_KEY": "k", "ANTHROPIC_CUSTOM_HEADERS": "X-Key: v",
            "SCRIPTS": "/Volumes/work/scripts", "HTTP_PROXY": "http://p:1", "NO_PROXY": "corp",
        ]
        let carried = ClaudeSettingsTransfer.carried(from: ["env": .object(env)])
        #expect(
            carried.settings["env"]
                == [
                    "MAX_THINKING_TOKENS": "16000", "BASH_DEFAULT_TIMEOUT_MS": "60000",
                    "CLAUDE_CODE_MAX_OUTPUT_TOKENS": "8000", "BASH_MAX_OUTPUT_LENGTH": "30000",
                ]
        )
        let skipped = Dictionary(uniqueKeysWithValues: carried.skipped.map { ($0.key, $0.reason) })
        for name in [
            "CLAUDE_CODE_OAUTH_TOKEN", "ANTHROPIC_BASE_URL", "ANTHROPIC_MODEL", "CLAUDE_CODE_USE_BEDROCK",
            "CLAUDE_CODE_SKIP_VERTEX_AUTH", "CLAUDE_CONFIG_DIR", "AWS_PROFILE", "AWS_REGION",
            "GOOGLE_APPLICATION_CREDENTIALS", "ANTHROPIC_CUSTOM_HEADERS",
        ] {
            #expect(skipped["env.\(name)"] == .signIn, "\(name)")
        }
        for name in ["GITHUB_TOKEN", "NPM_TOKEN", "MCP_CLIENT_SECRET", "DB_PASSWORD", "SENTRY_KEY"] {
            #expect(skipped["env.\(name)"] == .secret, "\(name)")
        }
        #expect(skipped["env.SCRIPTS"] == .macPath)
        #expect(skipped.count == 16)
    }

    @Test("A setting of the agent that names a Mac path stays, as a whole or by item of a permission list")
    func macPaths() {
        let carried = ClaudeSettingsTransfer.carried(from: [
            "sandbox": ["filesystem": ["allowWrite": ["/Users/me/cache"]]],
            "worktree": ["symlinkDirectories": ["node_modules"]],
            "permissions": ["deny": ["Read(/Library/Keychains/**)", "Read(./.env)"]],
        ])
        #expect(carried.settings["sandbox"] == nil)
        #expect(carried.settings["worktree"] == ["symlinkDirectories": ["node_modules"]])
        #expect(carried.settings["permissions"] == ["deny": ["Read(./.env)"]])
        #expect(
            carried.skipped == [
                ClaudeSettingsSkip(key: "permissions.deny", reason: .macPath),
                ClaudeSettingsSkip(key: "sandbox", reason: .macPath),
            ]
        )
    }

    @Test(
        "A sync replaces the keys it carries, drops those it carried before and the Mac no longer has, keeps the rest"
    )
    func merged() {
        let server: [String: JSONValue] = ["model": "haiku", "theme": "light", "localOnly": true, "env": ["A": "1"]]
        let merged = ClaudeSettingsTransfer.merged(
            server,
            carrying: ["model": "opus", "env": ["HTTPS_PROXY": "p"]],
            carriedBefore: ["model", "theme", "env"]
        )
        #expect(merged == ["model": "opus", "env": ["HTTPS_PROXY": "p"], "localOnly": true])
    }
}

@Test("The instructions are CLAUDE.md and the files under skills, agents, commands and output-styles, nothing else")
func instructionPaths() {
    for path in ["CLAUDE.md", "skills/a/SKILL.md", "agents/r.md", "commands/x/y.md", "output-styles/s.md"] {
        #expect(ClaudeInstructions.holds(path), "\(path)")
    }
    for path in [
        "settings.json", ".credentials.json", "skills", "CLAUDE.md/x", "skills/../settings.json", "skills/./a",
        "/skills/a", "skills//a", "skills/a/.DS_Store", "projects/p/s.jsonl", "", "agents/",
    ] {
        #expect(!ClaudeInstructions.holds(path), "\(path)")
    }
}

@Test("Versions read plain or as claude --version prints them and order by their numbers")
func claudeVersions() throws {
    let printed = try #require(ClaudeVersion("2.1.319 (Claude Code)"))
    #expect(printed.description == "2.1.319")
    #expect(try #require(ClaudeVersion("2.1.9")) < printed)
    #expect(try #require(ClaudeVersion("2.1.319")) < #require(ClaudeVersion("2.1.319.1")))
    #expect(try #require(ClaudeVersion("10.0.0")) > printed)
    for text in ["", "latest", "2", "2.x.1", "-1.2", "2.1.3.4.5", "1..2"] {
        #expect(ClaudeVersion(text) == nil, "\(text)")
    }
    #expect(ClaudeReleaseManifest.linuxPlatform(arch: "aarch64", musl: false) == "linux-arm64")
    #expect(ClaudeReleaseManifest.linuxPlatform(arch: "x86_64", musl: true) == "linux-x64-musl")
    #expect(ClaudeReleaseManifest.linuxPlatform(arch: "riscv64", musl: false) == nil)
}

@Test("A release's manifest reads as the release server publishes it")
func releaseManifest() throws {
    let json = #"""
        {"version": "2.1.319", "manifestSignatureEnforcement": "flag", "commit": "fbdd7e0",
         "platforms": {"linux-arm64": {"binary": "claude", "checksum": "a7e6", "size": 339797432}}}
        """#
    let manifest = try JSONDecoder().decode(ClaudeReleaseManifest.self, from: Data(json.utf8))
    #expect(manifest.version.description == "2.1.319")
    #expect(manifest.platforms["linux-arm64"]?.size == 339_797_432)
}
