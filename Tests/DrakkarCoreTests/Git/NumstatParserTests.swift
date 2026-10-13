import DrakkarCore
import Testing

struct NumstatParserTests {
    @Test("Counts, binary files and renames sent as separate fields")
    func numstat() {
        // Captured from `git -c core.quotepath=off diff --numstat -z -M HEAD`.
        let output =
            "0\t1\tfeat.txt\0" + "1\t1\tfile with space.txt\0" + "-\t-\timg.bin\0" + "0\t0\t\0old.txt\0new name.txt\0"
            + "2\t0\tnoeol.txt\0" + "1\t1\tзаметка.md\0"
        let stats = GitParser.numstat(output)
        #expect(
            stats == [
                DiffStat(path: "feat.txt", additions: 0, deletions: 1),
                DiffStat(path: "file with space.txt", additions: 1, deletions: 1),
                DiffStat(path: "img.bin", additions: nil, deletions: nil),
                DiffStat(path: "new name.txt", oldPath: "old.txt", additions: 0, deletions: 0),
                DiffStat(path: "noeol.txt", additions: 2, deletions: 0),
                DiffStat(path: "заметка.md", additions: 1, deletions: 1),
            ]
        )
        #expect(stats[2].isBinary)
        #expect(!stats[0].isBinary)
    }

    @Test("Garbage and a truncated rename are skipped")
    func tolerant() {
        #expect(GitParser.numstat("warning: something\0" + "3\t1\ta.txt\0" + "1\t1\t\0only-old.txt\0").count == 1)
        #expect(GitParser.numstat("").isEmpty)
    }
}
