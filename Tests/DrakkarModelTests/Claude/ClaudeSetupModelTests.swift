import DrakkarModel
import Foundation
import Testing

@Suite("What of the Mac's settings.json a server takes")
struct ClaudeSettingsTransferTests {
    /// The shape of a real user's file: a proxy, permissions, plain keys, and keys bound to the Mac.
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
        "editor": "/Applications/Zed.app/Contents/MacOS/cli",
    ]

    @Test("Permissions and plain keys go; the Mac's programs, paths and sign-in stay, each listed; the proxy stays")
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
                "apiKeyHelper macProgram", "awsCredentialExport macProgram", "editor macPath",
                "enabledPlugins macProgram",
                "env.ANTHROPIC_API_KEY signIn", "env.TOOL macPath", "extraKnownMarketplaces macProgram",
                "hooks macProgram", "permissions.additionalDirectories macPath", "permissions.allow macPath",
                "statusLine macProgram",
            ]
        )
        for key in ["hooks", "statusLine", "apiKeyHelper", "enabledPlugins", "editor"] {
            #expect(carried.settings[key] == nil)
        }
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
