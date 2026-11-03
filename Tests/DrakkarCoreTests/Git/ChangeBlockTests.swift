import DrakkarCore
import Foundation
import Testing

/// Parses one file's patch body (from `@@` on) as `git diff` prints it.
private func fileDiff(_ body: String) throws -> FileDiff {
    let output = "diff --git a/f.txt b/f.txt\nindex 1111111..2222222 100644\n--- a/f.txt\n+++ b/f.txt\n" + body
    return try #require(GitParser.unifiedDiff(output, wordDiff: false).first)
}

private func text(_ data: Data) -> String {
    String(bytes: data, encoding: .utf8) ?? ""
}

/// `line 1` … `line 30`; the changed file has `LINE 3`, `LINE 15` and `LINE 27`, one hunk each.
private let thirty = (1...30).map { "line \($0)\n" }.joined()
private let thirtyChanged = thirty.replacingOccurrences(of: "line 3\n", with: "LINE 3\n")
    .replacingOccurrences(of: "line 15\n", with: "LINE 15\n")
    .replacingOccurrences(of: "line 27\n", with: "LINE 27\n")
private let thirtyDiff = """
    @@ -1,6 +1,6 @@
     line 1
     line 2
    -line 3
    +LINE 3
     line 4
     line 5
     line 6
    @@ -12,7 +12,7 @@ line 11
     line 12
     line 13
     line 14
    -line 15
    +LINE 15
     line 16
     line 17
     line 18
    @@ -24,7 +24,7 @@ line 23
     line 24
     line 25
     line 26
    -line 27
    +LINE 27
     line 28
     line 29
     line 30

    """

@Suite("Change blocks and rolling one back")
struct ChangeBlockTests {
    @Test("Each run of removed and added lines is a block, numbered from zero on both sides")
    func blocksOfHunks() throws {
        let diff = try fileDiff(thirtyDiff)
        #expect(
            diff.changeBlocks == [
                ChangeBlock(old: 2..<3, new: 2..<3),
                ChangeBlock(old: 14..<15, new: 14..<15),
                ChangeBlock(old: 26..<27, new: 26..<27),
            ]
        )
        #expect(diff.changeBlocks.block(of: .removed, oldNumber: 15, newNumber: nil) == diff.changeBlocks[1])
        #expect(diff.changeBlocks.block(of: .added, oldNumber: nil, newNumber: 27) == diff.changeBlocks[2])
        #expect(diff.changeBlocks.block(of: .context, oldNumber: 14, newNumber: 14) == nil)
    }

    @Test("An empty side of a zero-context hunk names the line before it")
    func emptySide() throws {
        let diff = try fileDiff("@@ -2,0 +3,2 @@\n+x\n+y\n@@ -5,2 +6,0 @@\n-d\n-e\n")
        #expect(diff.changeBlocks == [ChangeBlock(old: 2..<2, new: 2..<4), ChangeBlock(old: 4..<6, new: 6..<6)])
    }

    @Test("Rolling back the middle block keeps the first and the last change")
    func middle() throws {
        let diff = try fileDiff(thirtyDiff)
        let result = BlockRollback.revert([diff.changeBlocks[1]], old: Data(thirty.utf8), new: Data(thirtyChanged.utf8))
        #expect(text(result) == thirtyChanged.replacingOccurrences(of: "LINE 15\n", with: "line 15\n"))
    }

    @Test("Rolling back the first or the last block touches only that block")
    func firstAndLast() throws {
        let diff = try fileDiff(thirtyDiff)
        let old = Data(thirty.utf8)
        let new = Data(thirtyChanged.utf8)
        let first = BlockRollback.revert([diff.changeBlocks[0]], old: old, new: new)
        #expect(text(first) == thirtyChanged.replacingOccurrences(of: "LINE 3\n", with: "line 3\n"))
        let last = BlockRollback.revert([diff.changeBlocks[2]], old: old, new: new)
        #expect(text(last) == thirtyChanged.replacingOccurrences(of: "LINE 27\n", with: "line 27\n"))
        #expect(BlockRollback.revert(diff.changeBlocks.reversed(), old: old, new: new) == old)
    }

    @Test("A pure insertion goes away")
    func insertion() throws {
        let diff = try fileDiff("@@ -1,5 +1,7 @@\n a\n b\n c\n+x\n+y\n d\n e\n")
        let block = try #require(diff.changeBlocks.first)
        #expect(block == ChangeBlock(old: 3..<3, new: 3..<5))
        let result = BlockRollback.revert(
            [block],
            old: Data("a\nb\nc\nd\ne\n".utf8),
            new: Data("a\nb\nc\nx\ny\nd\ne\n".utf8)
        )
        #expect(text(result) == "a\nb\nc\nd\ne\n")
    }

    @Test("A pure deletion comes back")
    func deletion() throws {
        let diff = try fileDiff("@@ -1,6 +1,4 @@\n a\n b\n-c\n-d\n e\n f\n")
        let block = try #require(diff.changeBlocks.first)
        #expect(block == ChangeBlock(old: 2..<4, new: 2..<2))
        let result = BlockRollback.revert([block], old: Data("a\nb\nc\nd\ne\nf\n".utf8), new: Data("a\nb\ne\nf\n".utf8))
        #expect(text(result) == "a\nb\nc\nd\ne\nf\n")
    }

    @Test("A file without a final newline gets back exactly its old end")
    func noFinalNewline() throws {
        let diff = try fileDiff("@@ -1,3 +1,4 @@\n a\n b\n-c\n\\ No newline at end of file\n+c\n+d\n")
        let block = try #require(diff.changeBlocks.first)
        #expect(block == ChangeBlock(old: 2..<3, new: 2..<4))
        let result = BlockRollback.revert([block], old: Data("a\nb\nc".utf8), new: Data("a\nb\nc\nd\n".utf8))
        #expect(text(result) == "a\nb\nc")
    }

    @Test("An old last line without a newline gets one when other lines follow it")
    func lastOldLineMidFile() {
        // Two blocks of a diff from `a\nb` to `A\nb\nc\n`, the second rolled back alone.
        let blocks = [ChangeBlock(old: 1..<2, new: 1..<3)]
        let result = BlockRollback.revert(blocks, old: Data("a\nb".utf8), new: Data("A\nb\nc\nd\n".utf8))
        #expect(text(result) == "A\nb\nd\n")
        let joined = BlockRollback.revert(
            [ChangeBlock(old: 1..<2, new: 1..<2)],
            old: Data("a\nb".utf8),
            new: Data("A\nB\nc\n".utf8)
        )
        #expect(text(joined) == "A\nb\nc\n")
    }

    @Test("CRLF lines keep their endings")
    func crlf() throws {
        let diff = try fileDiff("@@ -1,3 +1,3 @@\n a\r\n-b\r\n+B\r\n c\r\n")
        let block = try #require(diff.changeBlocks.first)
        let result = BlockRollback.revert([block], old: Data("a\r\nb\r\nc\r\n".utf8), new: Data("a\r\nB\r\nc\r\n".utf8))
        #expect(text(result) == "a\r\nb\r\nc\r\n")
        let crlfJoin = BlockRollback.revert(
            [ChangeBlock(old: 1..<2, new: 1..<2)],
            old: Data("a\r\nb".utf8),
            new: Data("A\r\nB\r\nc\r\n".utf8)
        )
        #expect(text(crlfJoin) == "A\r\nb\r\nc\r\n")
    }

    @Test("The diff matches the file it was made from, not one changed since")
    func matches() throws {
        let diff = try fileDiff("@@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n")
        #expect(diff.matches(newFileLines: ["a", "B", "c"]))
        #expect(!diff.matches(newFileLines: ["a", "B2", "c"]))
        #expect(!diff.matches(newFileLines: ["a", "B"]))
    }

    @Test("Blocks fit an old file that still holds the old side of the diff, inside both files")
    func fits() throws {
        let diff = try fileDiff("@@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n")
        #expect(diff.oldSideLines == [0: "a", 1: "b", 2: "c"])
        let blocks = diff.changeBlocks
        let expected = diff.oldSideLines
        #expect(BlockRollback.fits(blocks, old: ["a", "b", "c"], newCount: 3, expected: expected))
        #expect(!BlockRollback.fits(blocks, old: ["a", "B", "c"], newCount: 3, expected: expected))
        #expect(!BlockRollback.fits(blocks, old: ["a"], newCount: 3, expected: [:]))
        #expect(!BlockRollback.fits(blocks, old: ["a", "b", "c"], newCount: 1, expected: expected))
    }

    @Test("Lines are split as git counts them")
    func lines() {
        #expect(BlockRollback.lines(of: "a\r\nb\n") == ["a", "b"])
        #expect(BlockRollback.lines(of: "a\nb") == ["a", "b"])
        #expect(BlockRollback.lines(of: "") == [])
    }
}
