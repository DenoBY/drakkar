#if DEBUG
import DrakkarModel
import DrakkarServices
import Foundation

/// The agents' copies and external worktrees of the window harness's `worktrees` states: agent
/// copies, missing folders and external worktrees.
nonisolated enum DemoWorktreeCopies {
    private static let claude = AgentWorktreeOwner(
        agent: ClaudeAgent.worktrees.id,
        displayName: ClaudeAgent.worktrees.displayName,
        isDisposable: true,
        locksCopies: ClaudeAgent.worktrees.locksCopies
    )
    private static let codex = AgentWorktreeOwner(agent: "codex", displayName: "Codex")

    /// True for the harness state with wide numbers on the copies under a tab.
    private static let underTab = ProcessInfo.processInfo.environment["DRAKKAR_HARNESS_STATE"] == "tabrows-copies"
    /// The session of the agent that asked for the main checkout's copies in that state.
    static let tabSession = "demo-tab-session"

    /// The copies of the demo `drakkar` project, after its main checkout and workspaces; `many` adds
    /// thirty copies under docs-update, two of them with work, so the open group scrolls.
    static func entries(project: URL, root: URL, many: Bool = false) -> [ClassifiedWorktree] {
        func copy(_ name: String, in parent: URL, owner: AgentWorktreeOwner, lock: String? = nil) -> ClassifiedWorktree
        {
            let path = parent.appending(path: ".claude/worktrees/\(name)", directoryHint: .isDirectory)
            return ClassifiedWorktree(
                worktree: Worktree(path: path, head: nil, branch: "worktree-\(name)", lockReason: lock),
                kind: .agent(owner),
                parent: parent,
                lock: lock.map { WorktreeLock(reason: $0, agents: AgentDefinitions.known.registry) },
                marker: underTab && parent == project ? marker(name, parent: parent) : nil
            )
        }
        func marker(_ name: String, parent: URL) -> DrakkarWorktreeMarker {
            DrakkarWorktreeMarker(
                id: UUID(),
                projectRoot: project.path(percentEncoded: false),
                name: name,
                branch: "worktree-\(name)",
                base: "main",
                parent: parent.path(percentEncoded: false),
                createdBy: .subagent,
                sessionID: tabSession
            )
        }
        func external(_ path: URL, branch: String, lock: String? = nil) -> ClassifiedWorktree {
            ClassifiedWorktree(
                worktree: Worktree(path: path, head: nil, branch: branch, lockReason: lock),
                kind: .external,
                lock: lock.map { WorktreeLock(reason: $0, agents: AgentDefinitions.known.registry) }
            )
        }
        let fix = project.appending(path: ".worktrees/fix-reattach", directoryHint: .isDirectory)
        let docs = project.appending(path: ".worktrees/docs-update", directoryHint: .isDirectory)
        let extra = many ? (1...30).map { copy(String(format: "agent-c%03d", $0), in: docs, owner: claude) } : []
        return extra + [
            copy("agent-31c0", in: project, owner: claude, lock: "claude agent agent-31c0 (pid 4242)"),
            copy("agent-88d2", in: project, owner: claude),
            copy("agent-7c02", in: fix, owner: claude),
            copy("agent-e9b1", in: fix, owner: claude, lock: "claude agent agent-e9b1 (pid 4243)"),
            copy("agent-0f3d", in: fix, owner: codex),
            external(
                root.appending(path: ".codex/worktrees/a1f/fix-typo", directoryHint: .isDirectory),
                branch: "codex/fix-typo"
            ),
            external(root.appending(path: "wip-auth", directoryHint: .isDirectory), branch: "wip-auth", lock: "cursor"),
            external(root.appending(path: "tmp/spike-old", directoryHint: .isDirectory), branch: "spike-old"),
        ]
    }

    /// Lines of each copy, by folder name.
    static let numbers: [String: (Int, Int)] = [
        "agent-31c0": underTab ? (327, 31) : (18, 2), "agent-7c02": (24, 3), "agent-e9b1": (40, 6),
        "agent-0f3d": (7, 0),
        "fix-typo": (4, 4), "wip-auth": (31, 0), "agent-c004": (4, 0), "agent-c017": (1, 2),
    ]

    /// Copies with nothing to lose.
    static func isClean(_ name: String) -> Bool {
        ["agent-88d2", "spike-old"].contains(name) || (name.hasPrefix("agent-c") && numbers[name] == nil)
    }
}

/// Who works in the demo copies: claude in agent-31c0, a dead claude lock on agent-e9b1.
nonisolated struct DemoOccupancy: WorktreeOccupancy {
    func busyReasons(of worktrees: [ClassifiedWorktree], own: DrakkarProcesses) async -> [URL: [BusyReason]] {
        Dictionary(
            worktrees.map { entry in
                let reasons: [BusyReason] =
                    switch entry.worktree.path.lastPathComponent {
                    case "agent-31c0": [.agentLock(agent: .claude, alive: true)]
                    case "agent-e9b1": [.agentLock(agent: .claude, alive: false)]
                    default: []
                    }
                return (entry.worktree.path, reasons)
            },
            uniquingKeysWith: +
        )
    }

    func runningProcesses(among pids: Set<Int32>) async -> Set<Int32> {
        pids
    }
}
#endif
