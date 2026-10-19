import DrakkarCore
import Foundation
import Testing

@Suite("Agent files")
struct AgentFilesTests {
    private static func text(_ digest: String) -> AgentFileState {
        AgentFileState(kind: .file(executable: false), digest: digest, isText: true)
    }

    private static func binary(_ digest: String) -> AgentFileState {
        AgentFileState(kind: .file(executable: false), digest: digest, isText: false)
    }

    @Test("A carry skips what the source kept, adopts what both reached, applies what only the source changed")
    func planSimple() {
        let old = Self.text("a")
        #expect(AgentFileStep.plan(snapshot: old, source: old, target: Self.text("b")) == .skip)
        #expect(AgentFileStep.plan(snapshot: old, source: Self.text("b"), target: Self.text("b")) == .adopt)
        #expect(AgentFileStep.plan(snapshot: old, source: Self.text("b"), target: old) == .apply)
        #expect(AgentFileStep.plan(snapshot: old, source: nil, target: old) == .apply)
        #expect(AgentFileStep.plan(snapshot: nil, source: Self.text("b"), target: nil) == .apply)
    }

    @Test("Both sides changed: text is merged, a deletion or a binary file is a conflict")
    func planBothChanged() {
        let old = Self.text("a")
        #expect(AgentFileStep.plan(snapshot: old, source: Self.text("b"), target: Self.text("c")) == .merge)
        #expect(AgentFileStep.plan(snapshot: nil, source: Self.text("b"), target: Self.text("c")) == .merge)
        #expect(
            AgentFileStep.plan(snapshot: old, source: nil, target: Self.text("c")) == .conflict(.deletedOnOneSide)
        )
        #expect(
            AgentFileStep.plan(snapshot: old, source: Self.text("b"), target: nil) == .conflict(.deletedOnOneSide)
        )
        #expect(
            AgentFileStep.plan(snapshot: Self.binary("a"), source: Self.binary("b"), target: Self.binary("c"))
                == .conflict(.wholeFile)
        )
        let link = AgentFileState(kind: .link, digest: "l", isText: false)
        #expect(AgentFileStep.plan(snapshot: old, source: link, target: Self.text("c")) == .conflict(.wholeFile))
    }

    @Test(
        """
        Claude's set carries CLAUDE.md, .claude and CLAUDE.local.md, \
        never its worktrees, local settings or .DS_Store
        """
    )
    func claudeSet() {
        let set = AgentFileSet.claude
        #expect(set.carries("CLAUDE.md"))
        #expect(set.carries(".claude/skills/build/SKILL.md"))
        #expect(!set.carries(".claude/settings.local.json"))
        #expect(!set.carries(".claude/worktrees/agent-1/file.txt"))
        #expect(!set.carries(".claude/skills/.DS_Store"))
        #expect(!set.carries("README.md"))
        #expect(!set.carries(".claude/../README.md"))
        #expect(set.carries(".claude/settings.json"))
        #expect(set.carries("CLAUDE.local.md"))
    }

    @Test("A copy-list pattern names an agent root only through a root it spells out")
    func agentRootOfPattern() {
        let set = AgentFileSet.claude
        #expect(set.agentRoot(ofPattern: "/CLAUDE.md") == "CLAUDE.md")
        #expect(set.agentRoot(ofPattern: "CLAUDE.local.md") == "CLAUDE.local.md")
        #expect(set.agentRoot(ofPattern: ".claude/") == ".claude")
        #expect(set.agentRoot(ofPattern: ".claude/**") == ".claude")
        #expect(set.agentRoot(ofPattern: ".claude/skills/") == ".claude")
        #expect(set.agentRoot(ofPattern: ".claude/*.json") == ".claude")
        #expect(set.agentRoot(ofPattern: ".claude/settings.local.json") == nil)
        #expect(set.agentRoot(ofPattern: ".claude/worktrees/*") == nil)
        #expect(set.agentRoot(ofPattern: ".claude/../*.md") == nil)
        #expect(set.agentRoot(ofPattern: "!CLAUDE.md") == nil)
        #expect(set.agentRoot(ofPattern: "*.md") == nil)
        #expect(set.agentRoot(ofPattern: ".env*") == nil)
    }

    @Test("Only a commit made in the copy since the last sync counts as its own work")
    func commitsMade() {
        let entries = [
            ReflogEntry(commit: "c5", subject: "merge main: Fast-forward"),
            ReflogEntry(commit: "c4", subject: "rebase (pick): replayed"),
            ReflogEntry(commit: "c3", subject: "reset: moving to HEAD~1"),
            ReflogEntry(commit: "c2", subject: "commit: work"),
            ReflogEntry(commit: "c1", subject: "commit (initial): start"),
        ]
        #expect(AgentFilesSyncRule.commitsMade(entries, since: "c1") == ["c4", "c2"])
        #expect(AgentFilesSyncRule.commitsMade(entries, since: "c3") == ["c4"])
        #expect(AgentFilesSyncRule.commitsMade(Array(entries.prefix(1)), since: "c1").isEmpty)
    }

    @Test("A record the shell script wrote, with only some fields, decodes; one from a newer Drakkar does not")
    func recordDecodes() throws {
        let shell =
            #"{"agent": "claude", "base": "/repo", "baseTip": "", "copyTip": "abc", "roots": ["CLAUDE.md"], "version": 1}"#
        let record = try #require(AgentFilesRecord.decode(Data(shell.utf8)))
        #expect(record.baseTip == nil)
        #expect(record.copyTip == "abc")
        #expect(record.conflicts.isEmpty)
        #expect(record.aheadTip == nil)
        #expect(AgentFilesRecord.decode(try record.encoded()) == record)
        #expect(AgentFilesRecord.decode(Data(#"{"agent": "claude", "base": "/r", "version": 9}"#.utf8)) == nil)
    }

    @Test("A conflict a newer Drakkar left with a reason this one does not know decodes as unknown")
    func unknownReasonDecodes() throws {
        let json = #"""
            {"agent": "claude", "base": "/r", "version": 1,
             "conflicts": [{"path": "CLAUDE.md", "direction": "toBase", "reason": "someday"},
                           {"path": "x.md", "direction": "toBase", "reason": "markers"}]}
            """#
        let record = try #require(AgentFilesRecord.decode(Data(json.utf8)))
        #expect(
            record.conflicts == [
                AgentFileConflict(path: "CLAUDE.md", direction: .toBase, reason: .unknown),
                AgentFileConflict(path: "x.md", direction: .toBase, reason: .markers),
            ]
        )
    }

    @Test("Changes list added, modified and deleted files by path")
    func changes() {
        let changes = AgentFileChange.changes(
            from: ["a": Self.text("1"), "b": Self.text("2")],
            to: ["b": Self.text("3"), "c": Self.text("4")]
        )
        #expect(
            changes == [
                AgentFileChange(path: "a", kind: .deleted),
                AgentFileChange(path: "b", kind: .modified),
                AgentFileChange(path: "c", kind: .added),
            ]
        )
    }
}
