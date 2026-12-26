import Testing

@testable import DrakkarModel

@Suite("Files of a Codex patch")
struct CodexPatchTests {
    @Test("Every file added, changed, deleted or moved to is named once, in order, as the patch spells it")
    func files() {
        let patch = """
            *** Begin Patch
            *** Add File: docs/new.md
            +# New
            *** Update File: /tmp/project/a b.txt
            *** Move to: ../c.txt
            @@ func run()
             alpha
            -beta
            +gamma
            *** Delete File: old.txt
            *** Update File: docs/new.md
            @@
            +more
            *** End Patch
            """
        #expect(CodexPatch.files(in: patch) == ["docs/new.md", "/tmp/project/a b.txt", "../c.txt", "old.txt"])
    }

    @Test("A header inside a file's own lines names no file")
    func headersInContent() {
        let patch = """
            *** Begin Patch
            *** Update File: notes.txt
            @@ *** Add File: hunk.txt
             *** Delete File: context.txt
            -*** Update File: removed.txt
            +*** Add File: added.txt
            +text\u{2028}*** Add File: separated.txt
            *** End Patch
            """
        #expect(CodexPatch.files(in: patch) == ["notes.txt"])
    }

    @Test("Windows line ends are not part of a path")
    func windowsLineEnds() {
        let patch = "*** Begin Patch\r\n*** Update File: a.txt\r\n@@\r\n+b\r\n*** Delete File: c.txt\r\n*** End Patch"
        #expect(CodexPatch.files(in: patch) == ["a.txt", "c.txt"])
    }

    @Test("A text that is no patch or a header without a path names no file", arguments: ["", "ls", "*** Add File: "])
    func noFiles(text: String) {
        #expect(CodexPatch.files(in: text).isEmpty)
    }
}
