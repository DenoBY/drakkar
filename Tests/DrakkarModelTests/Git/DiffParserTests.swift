import DrakkarModel
import Testing

struct DiffParserTests {
    // Captured from `git -c core.quotepath=off diff -U3 --no-color -M HEAD`; git ends `---`/`+++`
    // lines with a tab when the name has a space.
    static let workingTree = #"""
        diff --git a/feat.txt b/feat.txt
        deleted file mode 100644
        index c774709..0000000
        --- a/feat.txt
        +++ /dev/null
        @@ -1 +0,0 @@
        -feat
        diff --git a/file with space.txt b/file with space.txt
        index 66d7f36..20cee18 100644
        --- a/file with space.txt\#t
        +++ b/file with space.txt\#t
        @@ -1,3 +1,3 @@
         line one
        -line 2
        +line 2 changed again
         line three
        diff --git a/img.bin b/img.bin
        new file mode 100644
        index 0000000..6772730
        Binary files /dev/null and b/img.bin differ
        diff --git a/old.txt b/new name.txt
        similarity index 100%
        rename from old.txt
        rename to new name.txt
        diff --git a/noeol.txt b/noeol.txt
        new file mode 100644
        index 0000000..0a207c0
        --- /dev/null
        +++ b/noeol.txt
        @@ -0,0 +1,2 @@
        +a
        +b
        \ No newline at end of file
        diff --git "a/tab\\tname.txt" "b/tab\\tname.txt"
        new file mode 100644
        index 0000000..b78059d
        --- /dev/null
        +++ "b/tab\\tname.txt"
        @@ -0,0 +1 @@
        +tab\#there
        \ No newline at end of file
        diff --git a/заметка.md b/заметка.md
        index 701478c..2d70f87 100644
        --- a/заметка.md
        +++ b/заметка.md
        @@ -1 +1 @@
        -привет мир
        +привет, мир!

        """#

    @Test("Files, kinds and paths of a real working tree diff")
    func files() throws {
        let files = GitParser.unifiedDiff(Self.workingTree)
        try #require(files.count == 7)
        #expect(
            files.map(\.change.path) == [
                "feat.txt", "file with space.txt", "img.bin", "new name.txt", "noeol.txt", "tab\\tname.txt",
                "заметка.md",
            ]
        )
        #expect(files.map(\.change.kind) == [.deleted, .modified, .added, .renamed, .added, .added, .modified])
        #expect(files[3].change.oldPath == "old.txt")
        #expect(files[3].hunks.isEmpty)
        #expect(files[2].isBinary)
        #expect(files[2].change.additions == nil)
        #expect(files[1].change.additions == 1 && files[1].change.deletions == 1)
        #expect(files.allSatisfy { !$0.change.isStaged })
    }

    @Test("Hunk ranges, line numbers and the no-newline marker")
    func hunks() throws {
        let files = GitParser.unifiedDiff(Self.workingTree, wordDiff: false)
        let hunk = try #require(files[1].hunks.first)
        #expect(hunk.oldStart == 1 && hunk.oldCount == 3 && hunk.newStart == 1 && hunk.newCount == 3)
        #expect(
            hunk.lines == [
                DiffLine(kind: .context, text: "line one", oldNumber: 1, newNumber: 1),
                DiffLine(kind: .removed, text: "line 2", oldNumber: 2, newNumber: nil),
                DiffLine(kind: .added, text: "line 2 changed again", oldNumber: nil, newNumber: 2),
                DiffLine(kind: .context, text: "line three", oldNumber: 3, newNumber: 3),
            ]
        )
        let deleted = try #require(files[0].hunks.first)
        #expect(deleted.oldCount == 1 && deleted.newStart == 0 && deleted.newCount == 0)
        #expect(deleted.lines == [DiffLine(kind: .removed, text: "feat", oldNumber: 1, newNumber: nil)])
        #expect(files[4].hunks.first?.lines.map(\.text) == ["a", "b"])
        #expect(files[5].hunks.first?.lines.map(\.text) == ["tab\there"])
        #expect(files[4].hunks.first?.lines.map(\.endsWithoutLineBreak) == [false, true])
        #expect(files[1].hunks.first?.lines.allSatisfy { !$0.endsWithoutLineBreak } == true)
    }

    /// `git diff` of `PRODUCTION=false\nAPI_URL=…/v1` against the same file `…` ending with a line break,
    /// or the other way round.
    private static func finalBreak(dropped: Bool) -> String {
        let marker = "\\ No newline at end of file\n"
        return "diff --git a/.env b/.env\n"
            + "index 1111111..2222222 100644\n"
            + "--- a/.env\n"
            + "+++ b/.env\n"
            + "@@ -1,2 +1,2 @@\n"
            + " PRODUCTION=false\n"
            + "-API_URL=https://shop.by/api/v1\n"
            + (dropped ? "" : marker)
            + "+API_URL=https://shop.by/api/v1\n"
            + (dropped ? marker : "")
    }

    @Test("The final line break dropped or added is told on the side that lacks it; other changes say nothing")
    func lineWithoutFinalBreak() throws {
        let dropped = try #require(GitParser.unifiedDiff(Self.finalBreak(dropped: true)).first)
        #expect(dropped.hunks.first?.lines.map(\.endsWithoutLineBreak) == [false, false, true])
        #expect(dropped.lineWithoutFinalBreak == .new(2))

        let added = try #require(GitParser.unifiedDiff(Self.finalBreak(dropped: false)).first)
        #expect(added.hunks.first?.lines.map(\.endsWithoutLineBreak) == [false, true, false])
        #expect(added.lineWithoutFinalBreak == .old(2))

        // Both sides end without one: only the text changed.
        let both =
            "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-x\n\\ No newline at end of file\n"
            + "+y\n\\ No newline at end of file\n"
        #expect(try #require(GitParser.unifiedDiff(both).first).lineWithoutFinalBreak == nil)
        #expect(GitParser.unifiedDiff(Self.workingTree)[1].lineWithoutFinalBreak == nil)
    }

    @Test("Word diff marks the inserted comma and exclamation mark")
    func wordDiffInParser() throws {
        let files = GitParser.unifiedDiff(Self.workingTree)
        let lines = try #require(files[6].hunks.first?.lines)
        #expect(lines[0].changedRanges == [])
        #expect(lines[1].changedRanges == [6..<7, 11..<12])
    }

    @Test("Several hunks with function headers and CRLF line endings")
    func multipleHunks() throws {
        let output =
            "diff --git a/src/app.swift b/src/app.swift\n"
            + "index 1111111..2222222 100644\n"
            + "--- a/src/app.swift\n"
            + "+++ b/src/app.swift\n"
            + "@@ -10,4 +10,4 @@ func run() {\n"
            + " let a = 1\r\n"
            + "-let b = 2\r\n"
            + "+let b = 3\r\n"
            + " \r\n"
            + " return\r\n"
            + "@@ -40 +40,2 @@\n"
            + " end\n"
            + "+-- a/looks like a header\n"
        let file = try #require(GitParser.unifiedDiff(output).first)
        #expect(file.hunks.count == 2)
        #expect(file.hunks[0].header == "func run() {")
        #expect(file.hunks[0].lines.map(\.text) == ["let a = 1", "let b = 2", "let b = 3", "", "return"])
        #expect(file.hunks[0].lines.last?.oldNumber == 13)
        #expect(file.hunks[0].lines.last?.newNumber == 13)
        #expect(file.hunks[1].oldCount == 1)
        #expect(
            file.hunks[1].lines.last
                == DiffLine(kind: .added, text: "-- a/looks like a header", oldNumber: nil, newNumber: 41)
        )
        #expect(file.change.additions == 2 && file.change.deletions == 1)
    }

    @Test("Octal-quoted unicode names, mode changes and copies")
    func headersOnly() {
        let output = #"""
            diff --git "a/\320\267\320\260\320\274\320\265\321\202\320\272\320\260.md" "b/\320\267\320\260\320\274\320\265\321\202\320\272\320\260.md"
            old mode 100644
            new mode 100755
            diff --git a/dir b/x.txt b/dir b/x.txt
            old mode 100644
            new mode 100755
            diff --git a/a.txt b/copy of a.txt
            similarity index 90%
            copy from a.txt
            copy to copy of a.txt
            --- a/a.txt
            +++ b/copy of a.txt
            @@ -1 +1 @@
            -x
            +y

            """#
        let files = GitParser.unifiedDiff(output)
        #expect(files.map(\.change.path) == ["заметка.md", "dir b/x.txt", "copy of a.txt"])
        #expect(files[0].change.kind == .modified)
        #expect(files[2].change.kind == .copied)
        #expect(files[2].change.oldPath == "a.txt")
    }

    @Test("Combined merge diffs and leading noise are skipped")
    func skipsUnknown() {
        let output =
            "warning: CRLF will be replaced\n"
            + "diff --cc conflicted.txt\n"
            + "index 1,2..3\n"
            + "@@@ -1,1 -1,1 +1,5 @@@\n"
            + "++<<<<<<< HEAD\n"
            + "diff --git a/b.txt b/b.txt\n"
            + "--- a/b.txt\n"
            + "+++ b/b.txt\n"
            + "@@ -1 +1 @@\n"
            + "-old\n"
            + "+new\n"
        let files = GitParser.unifiedDiff(output)
        #expect(files.map(\.change.path) == ["b.txt"])
        #expect(GitParser.unifiedDiff("").isEmpty)
    }

    @Test("A hunk cut short by the end of output keeps the lines it has")
    func truncatedHunk() {
        let output = "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1,5 +1,5 @@\n same\n-old\n"
        let lines = GitParser.unifiedDiff(output).first?.hunks.first?.lines
        #expect(lines?.map(\.kind) == [.context, .removed])
    }
}
