import DrakkarModel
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

    @Test("Two blobs compared by their names read as one file, with a path made of their names")
    func numstatOfBlobs() {
        // Captured from `git diff --numstat -z <blob> <blob>`: no path, then both object names as a rename sends.
        let base = "422c2b7ab3b3c668038da977e4e93a5fc623169c"
        let side = "63720831039cc40e6b74a24ccf18a9294d28437c"
        #expect(
            GitParser.numstat("2\t1\t\0\(base)\0\(side)\0")
                == [DiffStat(path: side, oldPath: base, additions: 2, deletions: 1)]
        )
        #expect(GitParser.numstat("-\t-\t\0\(base)\0\(side)\0").first?.isBinary == true)
    }

    @Test("Changed files come from raw records with the counts beside them, binary and renamed ones too")
    func changedFiles() {
        // Captured from `git show --format= --raw --numstat -z --find-renames HEAD`.
        let output =
            ":100644 100644 bdc955b 8835708 M\0bin.dat\0" + ":100644 000000 1191247 0000000 D\0gone.txt\0"
            + ":000000 100644 0000000 3e75765 A\0n.txt\0" + ":100644 100644 0fdf397 f9d9a01 R085\0x.txt\0y.txt\0"
            + "-\t-\tbin.dat\0" + "0\t2\tgone.txt\0" + "1\t0\tn.txt\0" + "1\t0\t\0x.txt\0y.txt\0"
        #expect(
            GitParser.changedFiles(output) == [
                FileChange(path: "bin.dat", kind: .modified),
                FileChange(path: "gone.txt", kind: .deleted, additions: 0, deletions: 2),
                FileChange(path: "n.txt", kind: .added, additions: 1, deletions: 0),
                FileChange(path: "y.txt", oldPath: "x.txt", kind: .renamed, additions: 1, deletions: 0),
            ]
        )
        #expect(GitParser.changedFiles(":100644 100644 a b R100\0only-old.txt\0").isEmpty)
        #expect(GitParser.changedFiles("").isEmpty)
    }

    @Test(
        "Files of several commits are split by commit with their first parent; a commit that changes nothing has none"
    )
    func changedFilesByCommit() {
        // Captured from `git log --no-walk --root --format='%x01%H %P' --raw --numstat -z <hashes>`.
        let output =
            "\u{1}da1e7d 51e3ad\0" + "\u{1}51e3ad c4120a 9f00b1\0\n"
            + ":100644 000000 587be6b 0000000 D\0x.txt\0" + "0\t1\tx.txt\0"
            + "\u{1}c4120a \0\n" + ":000000 100644 0000000 7898192 A\0a.txt\0" + "1\t0\ta.txt\0"
        #expect(
            GitParser.changedFilesByCommit(output) == [
                "da1e7d": CommitChanges(hash: "da1e7d", parent: "51e3ad", changes: []),
                "51e3ad": CommitChanges(
                    hash: "51e3ad",
                    parent: "c4120a",
                    changes: [FileChange(path: "x.txt", kind: .deleted, additions: 0, deletions: 1)]
                ),
                "c4120a": CommitChanges(
                    hash: "c4120a",
                    parent: nil,
                    changes: [FileChange(path: "a.txt", kind: .added, additions: 1, deletions: 0)]
                ),
            ]
        )
        #expect(GitParser.changedFilesByCommit("").isEmpty)
    }

    @Test("Garbage and a truncated rename are skipped")
    func tolerant() {
        #expect(GitParser.numstat("warning: something\0" + "3\t1\ta.txt\0" + "1\t1\t\0only-old.txt\0").count == 1)
        #expect(GitParser.numstat("").isEmpty)
    }
}
