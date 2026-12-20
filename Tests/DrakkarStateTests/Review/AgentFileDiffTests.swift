import DrakkarModel
import Foundation
import Testing

@testable import DrakkarState

/// The diff Review shows for an agent file, built from two texts, and the words around one not carried.
@Suite("Agent file diff")
@MainActor
struct AgentFileDiffTests {
    private func numbered(_ count: Int) -> [String] {
        (1...count).map { "line \($0)" }
    }

    @Test("One changed line comes with three lines of context on each side, numbered as git numbers them")
    func oneChange() {
        var new = numbered(20)
        new[9] = "changed"
        let hunks = AgentFileDiff.hunks(old: numbered(20), new: new, contextLines: 3)
        #expect(hunks.count == 1)
        let hunk = hunks[0]
        #expect(hunk.oldStart == 7 && hunk.oldCount == 7 && hunk.newStart == 7 && hunk.newCount == 7)
        #expect(
            hunk.lines.map(\.kind) == [.context, .context, .context, .removed, .added, .context, .context, .context]
        )
        #expect(hunk.lines[3].oldNumber == 10 && hunk.lines[4].newNumber == 10)
    }

    @Test("Changes further apart than twice the context are two hunks; closer ones share one")
    func hunksSplitAndJoin() {
        var far = numbered(30)
        far[2] = "a"
        far[25] = "b"
        #expect(AgentFileDiff.hunks(old: numbered(30), new: far, contextLines: 3).count == 2)
        var near = numbered(30)
        near[2] = "a"
        near[8] = "b"
        #expect(AgentFileDiff.hunks(old: numbered(30), new: near, contextLines: 3).count == 1)
    }

    @Test("Equal texts have no hunks")
    func noChange() {
        #expect(AgentFileDiff.hunks(old: numbered(5), new: numbered(5), contextLines: 3).isEmpty)
    }

    @Test("A file the copy added is all added lines; one it deleted is all removed")
    func addedAndDeleted() {
        let added = AgentFileDiff.make(path: "CLAUDE.md", agreed: nil, current: Data("a\nb\n".utf8), contextLines: 3)
        #expect(added.diff.change.kind == .added)
        #expect(added.diff.hunks.first?.lines.map(\.kind) == [.added, .added])
        #expect(added.diff.hunks.first?.oldStart == 0)
        #expect(added.lines == ["a", "b"])
        let deleted = AgentFileDiff.make(path: "CLAUDE.md", agreed: Data("a\n".utf8), current: nil, contextLines: 3)
        #expect(deleted.diff.change.kind == .deleted)
        #expect(deleted.diff.hunks.first?.lines.map(\.kind) == [.removed])
    }

    @Test("A binary side has no lines, and says why")
    func binary() {
        let made = AgentFileDiff.make(path: "x.bin", agreed: Data([0, 1]), current: Data([0, 2]), contextLines: 3)
        #expect(made.diff.hunks.isEmpty)
        #expect(made.diff.unreadable == .binary)
        #expect(made.lines == nil)
    }

    @Test("Overlap counts the places both sides changed differently; separate changes join")
    func overlaps() {
        let agreed = Data("one\ntwo\nthree\nfour\nfive\n".utf8)
        let both = AgentFileVersions(
            snapshot: agreed,
            copy: Data("one\nmine\nthree\nfour\nfive\n".utf8),
            base: Data("one\ntheirs\nthree\nfour\nfive\n".utf8)
        )
        #expect(both.overlaps == 1)
        let apart = AgentFileVersions(
            snapshot: agreed,
            copy: Data("one\nmine\nthree\nfour\nfive\n".utf8),
            base: Data("one\ntwo\nthree\nfour\ntheirs\n".utf8)
        )
        #expect(apart.overlaps == nil)
        let gone = AgentFileVersions(snapshot: agreed, copy: nil, base: Data("changed\n".utf8))
        #expect(gone.overlaps == 1)
    }

    @Test("The strip and the notice say why a file was not carried, and only lines join into the copy")
    func wording() {
        let lines = AgentFileConflict(path: ".claude/skills/review/SKILL.md", direction: .toBase, reason: .bothChanged)
        #expect(
            AgentFileWording.notCarried(lines, base: "main").text
                == "Not carried: main changed the same lines of .claude/skills/review/SKILL.md"
        )
        #expect(
            AgentFileWording.notCarriedLine(lines, base: "main") == "SKILL.md not carried: main changed the same lines"
        )
        #expect(AgentFileWording.joinsIntoCopy(lines))
        let whole = AgentFileConflict(path: "logo.png", direction: .toBase, reason: .wholeFile)
        #expect(!AgentFileWording.joinsIntoCopy(whole))
    }

    @Test("A carry notice names the way and the files: fix-reattach → main · CLAUDE.md, SKILL.md")
    func carriedLine() {
        let carry = AgentFilesCarry(
            direction: .toBase,
            carried: [
                AgentFileChange(path: "CLAUDE.md", kind: .modified),
                AgentFileChange(path: ".claude/skills/review/SKILL.md", kind: .added),
            ]
        )
        let notice = AgentFilesCarryNotice(
            copy: URL(filePath: "/tmp/ws-1"),
            copyName: "fix-reattach",
            baseName: "main",
            carry: carry,
            byUser: false
        )
        #expect(AgentFileWording.carried(notice) == "fix-reattach → main · CLAUDE.md, SKILL.md")
        #expect(AgentFileWording.carryTitle(notice) == "Synced files updated: 2")
    }

    @Test("A carry that wrote nothing is titled by what it did not carry, not «updated: 0»")
    func nothingCarried() {
        let conflict = AgentFileConflict(
            path: ".claude/skills/review/SKILL.md",
            direction: .toBase,
            reason: .bothChanged
        )
        let notice = AgentFilesCarryNotice(
            copy: URL(filePath: "/tmp/ws-1"),
            copyName: "cart",
            baseName: "ws-1",
            carry: AgentFilesCarry(direction: .toBase, conflicts: [conflict]),
            byUser: false
        )
        #expect(AgentFileWording.carryTitle(notice) == "Synced files not carried: 1")
        #expect(AgentFileWording.carried(notice) == "cart → ws-1")
    }
}
