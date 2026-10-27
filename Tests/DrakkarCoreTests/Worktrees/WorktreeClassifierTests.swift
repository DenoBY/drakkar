import DrakkarCore
import Foundation
import Testing

struct WorktreeClassifierTests {
    let context = ClassifierContext(
        mainRoot: URL(filePath: "/Users/me/repo", directoryHint: .isDirectory),
        drakkarRoot: URL(filePath: "/Users/me/.drakkar/worktrees", directoryHint: .isDirectory),
        home: URL(filePath: "/Users/me", directoryHint: .isDirectory)
    )

    func entry(_ path: String, lock: String? = nil) -> Worktree {
        Worktree(path: URL(filePath: path, directoryHint: .isDirectory), head: "abc", branch: nil, lockReason: lock)
    }

    func marker(parent: String? = nil) -> DrakkarWorktreeMarker {
        DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: "/Users/me/repo",
            name: "ws",
            branch: "ws",
            base: "main",
            parent: parent
        )
    }

    func claude(disposable: Bool) -> WorktreeKind {
        .agent(AgentWorktreeOwner(agent: "claude", displayName: "Claude", isDisposable: disposable))
    }

    func agent(_ id: String, _ name: String) -> WorktreeKind {
        .agent(AgentWorktreeOwner(agent: id, displayName: name))
    }

    @Test("Every kind of evidence, with parents")
    func classify() {
        let ws4 = "/Users/me/.drakkar/worktrees/repo-0011aabb/ws-4"
        let entries = [
            entry("/Users/me/repo"),
            entry("/tmp/elsewhere/ws-9"),
            entry(ws4),
            entry("/Users/me/.drakkar/worktrees/links/ws-3/repo"),
            entry("/Users/me/repo/.worktrees/ws-1"),
            entry(ws4 + "/.claude/worktrees/agent-a1b2c3d4"),
            entry("/Users/me/repo/.worktrees/ws-1/.claude/worktrees/feature-x"),
            entry("/Users/me/.codex/worktrees/ab12/repo"),
            entry("/Volumes/x/repo-codex"),
            entry("/Users/me/repo.worktrees/fix"),
            entry("/Users/me/other/repo-copy"),
            entry("/opt/w", lock: "claude session w (pid 12)"),
            entry("/Users/me/.codex/worktrees/zz/repo"),
            entry("/Volumes/x/paseo-1"),
            entry("/Users/me/.local/share/opencode/worktree/p1/name"),
            entry("/Users/me/repo/.gemini/worktrees/g1"),
            entry("/Users/me/repo/tmp/scratch", lock: "on usb"),
            entry("/Users/me/.drakkar/worktrees/repo-0011aabb/ws-5"),
        ]
        let facts: [URL: GitdirFacts] = [
            URL(filePath: "/tmp/elsewhere/ws-9"): GitdirFacts(marker: marker()),
            URL(filePath: "/Volumes/x/repo-codex"): GitdirFacts(markerFiles: ["codex-thread.json"]),
            URL(filePath: "/Users/me/.codex/worktrees/zz/repo/"): GitdirFacts(marker: marker()),
            URL(filePath: "/Volumes/x/paseo-1"): GitdirFacts(markerFiles: ["paseo"]),
            URL(filePath: "/Users/me/.drakkar/worktrees/repo-0011aabb/ws-5"): GitdirFacts(marker: marker(parent: ws4)),
        ]
        let result = WorktreeClassifier.classify(entries: entries, gitdirFacts: facts, context: context)
        let expected: [(WorktreeKind, String?)] = [
            (.main, nil),
            (.workspace, nil),
            (.workspace, nil),
            (.workspace, nil),
            (.legacyWorkspace, "/Users/me/repo/"),
            (claude(disposable: true), ws4 + "/"),
            (claude(disposable: false), "/Users/me/repo/.worktrees/ws-1/"),
            (agent("codex", "Codex"), "/Users/me/repo/"),
            (agent("codex", "Codex"), "/Users/me/repo/"),
            (agent("copilot", "Copilot"), "/Users/me/repo/"),
            (.external, nil),
            (claude(disposable: false), "/Users/me/repo/"),
            (.workspace, nil),
            (agent("paseo", "Paseo"), "/Users/me/repo/"),
            (agent("opencode", "OpenCode"), "/Users/me/repo/"),
            (agent("gemini", "Gemini"), "/Users/me/repo/"),
            (.external, nil),
            (.workspace, ws4 + "/"),
        ]
        #expect(result.count == expected.count)
        for (index, (kind, parent)) in expected.enumerated() {
            #expect(result[index].kind == kind, "\(entries[index].path)")
            #expect(result[index].parent?.path(percentEncoded: false) == parent, "\(entries[index].path)")
        }
        #expect(result[1].marker != nil)
        #expect(result[11].lock == .claude(holder: .session, name: "w", pid: 12, start: nil))
        #expect(result[16].lock == .other("on usb"))
        #expect(result[2].lock == nil)
    }

    @Test("Only the exact workspace depths under the root count as a workspace")
    func workspaceDepth() {
        let entries = [
            entry("/Users/me/repo"),
            entry("/Users/me/.drakkar/worktrees/repo-0011aabb"),
            entry("/Users/me/.drakkar/worktrees/repo-0011aabb/ws-1/sub/deeper"),
            entry("/Users/me/.drakkar/worktrees/links/ws-3"),
            entry("/Users/me/repo/.worktrees/ws-1/nested"),
        ]
        let kinds = WorktreeClassifier.classify(entries: entries, gitdirFacts: [:], context: context).map(\.kind)
        #expect(kinds == [.main, .external, .external, .external, .external])
    }

    @Test("A project of a workspace of several repositories is a workspace by its depth before its marker lands")
    func groupMemberDepth() {
        let entries = [
            entry("/Users/me/repo"),
            entry("/Users/me/.drakkar/worktrees/ivroshe-0011aabb/ws-1/repo"),
        ]
        let kinds = WorktreeClassifier.classify(entries: entries, gitdirFacts: [:], context: context).map(\.kind)
        #expect(kinds == [.main, .workspace])
    }

    @Test("A subagent's copy from the WorktreeCreate hook is Claude's, under the workspace its marker names")
    func subagentCopy() {
        let workspace = "/Users/me/.drakkar/worktrees/repo-0011aabb/ws-1"
        let copy = "/Users/me/.drakkar/worktrees/repo-0011aabb/agents/ws-1/agent-a69a147c9ee25803e"
        // The hook's fallback place inside the main checkout, asked for from the workspace.
        let fallback = "/Users/me/repo/.claude/worktrees/agent-b1"
        var copyMarker = marker(parent: workspace)
        copyMarker.createdBy = .subagent
        copyMarker.agentName = "agent-a69a147c9ee25803e"
        let entries = [entry("/Users/me/repo"), entry(workspace), entry(copy), entry(fallback)]
        let facts = [
            URL(filePath: workspace, directoryHint: .isDirectory): GitdirFacts(marker: marker()),
            URL(filePath: copy, directoryHint: .isDirectory): GitdirFacts(marker: copyMarker),
            URL(filePath: fallback, directoryHint: .isDirectory): GitdirFacts(marker: copyMarker),
        ]
        let classified = WorktreeClassifier.classify(entries: entries, gitdirFacts: facts, context: context)
        #expect(classified.map(\.kind) == [.main, .workspace, claude(disposable: true), claude(disposable: false)])
        #expect(classified[2].parent == URL(filePath: workspace, directoryHint: .isDirectory))
        #expect(classified[3].parent == URL(filePath: workspace, directoryHint: .isDirectory))
        #expect(classified[2].marker?.agentName == "agent-a69a147c9ee25803e")
    }

    @Test("A worktree in the hook's agents folder is Claude's copy before its marker, under the folder's workspace")
    func copyBeforeMarker() {
        let key = "/Users/me/.drakkar/worktrees/repo-0011aabb"
        let workspace = key + "/ws-1"
        let linked = "/Users/me/.drakkar/worktrees/links/ws-3/repo"
        let early = key + "/agents/ws-1/agent-a1b2c3d4"
        let nested = key + "/agents/ws-1/agent-a5f5f5f5"
        var nestedMarker = marker(parent: early)
        nestedMarker.createdBy = .subagent
        nestedMarker.root = workspace
        let entries = [
            entry("/Users/me/repo"),
            entry(workspace),
            entry(key + "/ws-2"),
            entry(linked),
            entry("/tmp/elsewhere/feature"),
            entry(early),
            entry(key + "/agents/main/wf_r1-1"),
            entry(key + "/agents/ws-3/agent-a0000000"),
            entry(key + "/agents/ws-7/feature"),
            entry(nested),
            entry("/Users/me/agents/main/feature"),
        ]
        let facts = [
            URL(filePath: workspace, directoryHint: .isDirectory): GitdirFacts(marker: marker()),
            URL(filePath: linked, directoryHint: .isDirectory): GitdirFacts(marker: marker()),
            URL(filePath: nested, directoryHint: .isDirectory): GitdirFacts(marker: nestedMarker),
        ]
        let classified = WorktreeClassifier.classify(entries: entries, gitdirFacts: facts, context: context)
        let expected: [(WorktreeKind, String?)] = [
            (.main, nil),
            (.workspace, nil),
            (.workspace, nil),
            (.workspace, nil),
            (.external, nil),
            (claude(disposable: true), workspace + "/"),
            (claude(disposable: true), "/Users/me/repo/"),
            (claude(disposable: true), linked + "/"),
            (claude(disposable: false), "/Users/me/repo/"),
            (claude(disposable: true), early + "/"),
            (.external, nil),
        ]
        #expect(classified.count == expected.count)
        for (index, (kind, parent)) in expected.enumerated() {
            #expect(classified[index].kind == kind, "\(entries[index].path)")
            #expect(classified[index].parent?.path(percentEncoded: false) == parent, "\(entries[index].path)")
        }
    }

    @Test("When the marker lands, the copy keeps its kind and takes the marker's parent")
    func markerLands() {
        let key = "/Users/me/.drakkar/worktrees/repo-0011aabb"
        let workspace = key + "/ws-1"
        let first = key + "/agents/ws-1/agent-a1b2c3d4"
        let second = key + "/agents/ws-1/agent-a5f5f5f5"
        let entries = [entry("/Users/me/repo"), entry(workspace), entry(first), entry(second)]
        var facts = [URL(filePath: workspace, directoryHint: .isDirectory): GitdirFacts(marker: marker())]
        let before = WorktreeClassifier.classify(entries: entries, gitdirFacts: facts, context: context)
        var secondMarker = marker(parent: first)
        secondMarker.createdBy = .subagent
        secondMarker.root = workspace
        secondMarker.paneID = "pane-1"
        facts[URL(filePath: second, directoryHint: .isDirectory)] = GitdirFacts(marker: secondMarker)
        let after = WorktreeClassifier.classify(entries: entries, gitdirFacts: facts, context: context)
        #expect(before[3].kind == claude(disposable: true))
        #expect(before[3].parent == URL(filePath: workspace, directoryHint: .isDirectory))
        #expect(before[3].marker == nil)
        #expect(after[3].kind == claude(disposable: true))
        #expect(after[3].parent == URL(filePath: first, directoryHint: .isDirectory))
        #expect(after[3].marker?.paneID == "pane-1")
    }

    @Test("Without a workspace root, folders under it are not workspaces")
    func noDrakkarRoot() {
        var context = context
        context.drakkarRoot = nil
        let entries = [entry("/Users/me/repo"), entry("/Users/me/.drakkar/worktrees/repo-0011aabb/ws-4")]
        #expect(WorktreeClassifier.classify(entries: entries, gitdirFacts: [:], context: context)[1].kind == .external)
    }

    @Test("The main checkout is recognised by path when git lists it later")
    func mainByPath() {
        let entries = [entry("/srv/repo.git"), entry("/Users/me/repo")]
        let result = WorktreeClassifier.classify(entries: entries, gitdirFacts: [:], context: context)
        #expect(result.map(\.kind) == [.main, .main])
        #expect(result.allSatisfy { $0.parent == nil })
    }

    @Test("Claude's disposable worktree names")
    func disposableNames() {
        let claude = AgentWorktreeConventions.claude
        for name in ["agent-a1b2c3d4", "agent-a0123456789abcdef", "wf_build", "bg-12", "job-x", "bridge-1"] {
            #expect(claude.isDisposable(name: name), "\(name)")
        }
        for name in ["agent-a1b2c3d", "agent-a1b2c3d4e", "agent-a1B2c3d4", "feature-x", "wf_", "my-bg-1"] {
            #expect(!claude.isDisposable(name: name), "\(name)")
        }
        #expect(AgentWorktreeConventions.convention(id: "codex")?.isDisposable(name: "bg-1") == false)
    }
}
