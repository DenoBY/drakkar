import DrakkarModel
import Testing

struct StatusSnapshotNestedTests {
    @Test("Untracked and ignored paths of nested worktrees are dropped, other changes stay")
    func excluding() {
        let snapshot = StatusSnapshot(
            branch: "ws-4",
            head: "abc",
            changes: [
                FileChange(path: ".claude/worktrees/agent-a1234567/", kind: .untracked),
                FileChange(path: ".claude/worktrees/agent-a1234567/x.swift", kind: .untracked),
                FileChange(path: ".claude/worktrees/agent-a12345678/", kind: .untracked),
                FileChange(path: ".claude/settings.json", kind: .untracked),
                FileChange(path: ".claude/worktrees/agent-a1234567/tracked", kind: .modified),
                FileChange(path: "src/app.swift", kind: .modified),
            ],
            ignored: [".claude/worktrees/agent-a1234567/", "build/"]
        )
        let result = snapshot.excluding(nested: [".claude/worktrees/agent-a1234567"])
        #expect(
            result.changes.map(\.path) == [
                ".claude/worktrees/agent-a12345678/", ".claude/settings.json",
                ".claude/worktrees/agent-a1234567/tracked", "src/app.swift",
            ]
        )
        #expect(result.ignored == ["build/"])
        #expect(result.branch == "ws-4")
    }

    @Test("Nothing nested leaves the snapshot as it is")
    func nothingNested() {
        let snapshot = StatusSnapshot(branch: "main", head: "abc", changes: [FileChange(path: "a/", kind: .untracked)])
        #expect(snapshot.excluding(nested: []) == snapshot)
        #expect(snapshot.excluding(nested: ["/"]) == snapshot)
    }
}
