import DrakkarModel
import Testing

struct MergeTreeParserTests {
    @Test("Conflicted merge with --name-only lists files and messages")
    func conflicted() {
        // Captured from `git merge-tree --write-tree --name-only -z main topic` (exit status 1).
        let output =
            "4f84e5e1d260aff19c35df877a6ce8f27db06421\0staged-new.txt\0заметка.md\0\0"
            + "1\0staged-new.txt\0CONFLICT (modify/delete)\0"
            + "CONFLICT (modify/delete): staged-new.txt deleted in topic and modified in main.  "
            + "Version main of staged-new.txt left in tree.\n\0"
            + "1\0заметка.md\0Auto-merging\0Auto-merging заметка.md\n\0"
            + "1\0заметка.md\0CONFLICT (contents)\0CONFLICT (content): Merge conflict in заметка.md\n\0"
        let result = GitParser.mergeTree(output)
        #expect(result.tree == "4f84e5e1d260aff19c35df877a6ce8f27db06421")
        #expect(!result.isClean)
        #expect(result.conflictedPaths == ["staged-new.txt", "заметка.md"])
        #expect(result.messages.count == 3)
        #expect(result.messages[0].paths == ["staged-new.txt"])
        #expect(result.messages[0].kind == "CONFLICT (modify/delete)")
        #expect(result.messages[2].text == "CONFLICT (content): Merge conflict in заметка.md")
    }

    @Test("Stage lines without --name-only collapse to one path each")
    func stageLines() {
        let output =
            "f510c5cc7159489e4b220f1ba48815d6cf39b200\0"
            + "100644 3e757656cf36eca53338e520d134963a44f793f8 1\tstaged-new.txt\0"
            + "100644 ba2906d0666cf726c7eaadd2cd3db615dedfdf3a 2\tstaged-new.txt\0"
            + "100644 2d70f87180af4132ec306e7ff6eeebffb6bd67a2 1\tdir/with\ttab.md\0"
            + "100644 abd82dff563c33bd93afe51ee53d60e7aa20123d 3\tdir/with\ttab.md\0\0"
        let result = GitParser.mergeTree(output)
        #expect(result.conflictedPaths == ["staged-new.txt", "dir/with\ttab.md"])
        #expect(result.messages.isEmpty)
    }

    @Test("A --name-only path containing a tab is kept whole")
    func pathWithTab() {
        #expect(GitParser.mergeTree("abc\0notes\tdraft.md\0\0").conflictedPaths == ["notes\tdraft.md"])
    }

    @Test("Clean merge prints only the tree")
    func clean() {
        let result = GitParser.mergeTree("b864446d1e9618f0936513c87da914bb5af7c22b\0")
        #expect(result.isClean)
        #expect(result.tree == "b864446d1e9618f0936513c87da914bb5af7c22b")
        #expect(result.messages.isEmpty)
    }

    @Test("Conflicts with --no-messages and a truncated message section")
    func noMessages() {
        #expect(GitParser.mergeTree("abc\0a.txt\0").conflictedPaths == ["a.txt"])
        let truncated = GitParser.mergeTree("abc\0a.txt\0\0" + "2\0a.txt\0")
        #expect(truncated.conflictedPaths == ["a.txt"])
        #expect(truncated.messages.isEmpty)
        #expect(GitParser.mergeTree("").tree == nil)
    }
}
