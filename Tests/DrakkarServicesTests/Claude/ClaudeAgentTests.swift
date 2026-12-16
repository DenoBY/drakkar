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

    @Test("The registry gives the copy list's defaults, presets and agent texts as before")
    func registry() {
        let agents = AgentDefinitions.known.registry
        #expect(agents.defaultCopy == [".env*", ".claude/settings.local.json"])
        #expect(agents.presets.map(\.path) == ["CLAUDE.md", ".claude", "CLAUDE.local.md"])
        #expect(agents.presetExamples == ".claude/ and CLAUDE.md")
        #expect(agents.rootsSentence(slash: true) == "CLAUDE.md, .claude/ and CLAUDE.local.md")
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

    @Test("The texts for the agent name Claude's files as they always did")
    func agentTexts() throws {
        let agents = AgentDefinitions.known.registry
        let rules = WorkspaceSetupGuide.rules(agents: agents)
        #expect(rules.contains("\n- CLAUDE.md, .claude/ and CLAUDE.local.md are synced already: leave them unless"))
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
        #expect(merge.description.contains("carrying the workspace's synced files (CLAUDE.md, .claude); a branch"))
        let settings = WorkspaceSettingsMCPTools.definitions(agents: agents)
        let read = try #require(settings.first { $0.name == WorkspaceSettingsMCPTools.workspaceSettings })
        #expect(read.description.contains("each entry's mode, CLAUDE.md, .claude and CLAUDE.local.md synced without"))
        let save = try #require(settings.first { $0.name == WorkspaceSettingsMCPTools.saveWorkspaceSettings })
        let schema = String(describing: save.inputSchema)
        #expect(schema.contains("CLAUDE.md, .claude and CLAUDE.local.md you leave out keep their mode. A sync entry"))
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
