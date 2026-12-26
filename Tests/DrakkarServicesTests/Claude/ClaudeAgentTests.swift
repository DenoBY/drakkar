import DrakkarCore
import DrakkarModel
import Foundation
import Testing

@testable import DrakkarServices

struct ClaudeAgentTests {
    @Test("Claude subagent lock with pid and start time")
    func subagentLock() {
        let lock = ClaudeAgent.lock(reason: "claude agent agent-a1b2c3d (pid 4242 start Wed Oct 15 10:00:00 2026)")
        #expect(
            lock
                == AgentLock(
                    agent: .claude,
                    holder: .subagent,
                    name: "agent-a1b2c3d",
                    pid: 4242,
                    start: "Wed Oct 15 10:00:00 2026"
                )
        )
    }

    @Test("Claude session lock without a start time, name with spaces")
    func sessionLock() {
        let lock = ClaudeAgent.lock(reason: "claude session my feature (pid 7)")
        #expect(lock == AgentLock(agent: .claude, holder: .session, name: "my feature", pid: 7, start: nil))
    }

    @Test("Text that only looks like a Claude lock is none")
    func notClaude() {
        for reason in [
            "claude agent x (pid abc)", "claude agent x (pid 12345678901)", "claude bot x (pid 1)", "on usb",
        ] {
            #expect(ClaudeAgent.lock(reason: reason) == nil, "\(reason)")
        }
    }

    @Test("Claude's disposable worktree names")
    func disposableNames() {
        let claude = ClaudeAgent.worktrees
        for name in ["agent-a1b2c3d4", "agent-a0123456789abcdef", "wf_build", "bg-12", "job-x", "bridge-1"] {
            #expect(claude.isDisposable(name: name), "\(name)")
        }
        for name in ["agent-a1b2c3d", "agent-a1b2c3d4e", "agent-a1B2c3d4", "feature-x", "wf_", "my-bg-1"] {
            #expect(!claude.isDisposable(name: name), "\(name)")
        }
    }

    private static let presets = [
        "CLAUDE.md", ".claude", "CLAUDE.local.md", "AGENTS.md", ".codex", ".agents", "AGENTS.override.md",
    ]

    @Test("The registry gives the copy list's defaults, every agent's files once and the agent texts")
    func registry() {
        let agents = AgentDefinitions.known.registry
        #expect(agents.defaultCopy == [".env*", ".claude/settings.local.json"])
        #expect(agents.presets.map(\.path) == Self.presets)
        #expect(agents.presets.first { $0.path == "AGENTS.md" }?.readers == ["Claude Code", "Codex"])
        #expect(agents.presetExamples == ".claude/, CLAUDE.md, .codex/ and AGENTS.md")
        #expect(
            agents.rootsSentence(slash: true)
                == "CLAUDE.md, .claude/, CLAUDE.local.md, AGENTS.md, .codex/, .agents/ and AGENTS.override.md"
        )
        #expect(agents.copyFolders == [".claude/worktrees"])
        #expect(WorktreeExcludes.folders(agents: agents) == [".claude/worktrees", ".worktrees"])
    }

    @Test("The registry names Claude's subagent copies, their branches and its copy-list file as before")
    func copyNames() throws {
        let agents = AgentDefinitions.known.registry
        let names = try #require(agents[.claude]?.worktrees.subagentCopies)
        #expect(names.name(agentID: "a1b2") == "agent-a1b2")
        #expect(names.agentID(name: "agent-a1b2") == "a1b2")
        #expect(names.isWorkflowName("wf_27dbab16-c23-1"))
        #expect(agents.subagentCopyNames == [names])
        #expect(agents.isCopyBranch("drakkar/agent-a1b2"))
        #expect(agents.isCopyBranch("drakkar/wf_run-1"))
        #expect(!agents.isCopyBranch("drakkar/notes"))
        #expect(!agents.isCopyBranch("worktree-agent-a1b2"))
        #expect(agents.copyRowName(branch: "worktree-fix", madeOn: nil, folder: "fix") == "fix")
        #expect(agents.copyListFiles == [".worktreeinclude"])
    }

    @Test("The texts for the agent name every agent's files")
    func agentTexts() throws {
        let agents = AgentDefinitions.known.registry
        let rules = WorkspaceSetupGuide.rules(agents: agents)
        #expect(rules.contains("\n- \(agents.rootsSentence(slash: true)) are synced already: leave them unless"))
        #expect(
            rules.contains(
                "\n- Keep .claude/settings.local.json in \"copy\" in the mode copy: each workspace keeps its own, and "
                    + "a synced .claude/ never brings it.\n- Put helper scripts"
            )
        )
        let merge = try #require(
            DrakkarMCPTools.definitions(branchTypes: [], agents: agents).first {
                $0.name == DrakkarMCPTools.mergeWorkspace
            }
        )
        #expect(
            merge.description.contains(
                "carrying the workspace's synced files (CLAUDE.md, .claude, AGENTS.md, .codex); a branch"
            )
        )
        let settings = WorkspaceSettingsMCPTools.definitions(agents: agents)
        let read = try #require(settings.first { $0.name == WorkspaceSettingsMCPTools.workspaceSettings })
        #expect(read.description.contains("each entry's mode, \(agents.rootsSentence(slash: false)) synced without"))
        let save = try #require(settings.first { $0.name == WorkspaceSettingsMCPTools.saveWorkspaceSettings })
        let schema = String(describing: save.inputSchema)
        #expect(schema.contains("\(agents.rootsSentence(slash: false)) you leave out keep their mode. A sync entry"))
    }

    @Test("A foreign Claude Code session's variables are dropped, the user's own kept")
    func sessionVariables() {
        let variables = ClaudeAgent.sessionVariables
        for name in ["CLAUDECODE", "CLAUDE_PID", "CLAUDE_CODE_CHILD_SESSION", "CLAUDE_CODE_ENTRYPOINT"] {
            #expect(variables.contains(name), "\(name)")
        }
        for name in ["CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CONFIG_DIR", "PATH"] {
            #expect(!variables.contains(name), "\(name)")
        }
    }
}
