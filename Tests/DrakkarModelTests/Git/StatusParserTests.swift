import DrakkarModel
import Testing

struct StatusParserTests {
    // Captured from git 2.45 with core.quotepath=off, --untracked-files=all and --ignored.
    static let workingTree =
        "# branch.oid 1832fe4de939e25ae5a4f6d4dc7c7ce86c8e6c15\0# branch.head main\0"
        + "1 .D N... 100644 100644 000000 c7747099cf9e073babc68f52cdfb4d280ba5689f "
        + "c7747099cf9e073babc68f52cdfb4d280ba5689f feat.txt\0"
        + "1 MM N... 100644 100644 100644 66d7f366884e472636eac412840c3a09403e9fa1 "
        + "cbb5f056b945052cca5bf2b6275daa16d1d1828c file with space.txt\0"
        + "1 A. N... 000000 100644 100644 0000000000000000000000000000000000000000 "
        + "677273046bce3115f56c248238f3b83f77cfc239 img.bin\0"
        + "2 R. N... 100644 100644 100644 2fa992c0b8b5c6acd2bdd4fa31de29d29799bdd5 "
        + "2fa992c0b8b5c6acd2bdd4fa31de29d29799bdd5 R100 new name.txt\0old.txt\0"
        + "1 .A N... 000000 000000 100644 0000000000000000000000000000000000000000 "
        + "0000000000000000000000000000000000000000 noeol.txt\0"
        + "1 .M N... 100644 100644 100644 701478ccf5fda0a6d7fc285dc02c578007029dbe "
        + "701478ccf5fda0a6d7fc285dc02c578007029dbe заметка.md\0"
        + "? untracked dir/a b.txt\0! debug.log\0"

    static let conflicted =
        "# branch.oid bde5d5cdf70669f3f66e7404fa817144a1593bab\0# branch.head main\0"
        + "1 M. N... 100644 100644 100644 2fa992c0b8b5c6acd2bdd4fa31de29d29799bdd5 "
        + "0f62d67e76ce1255a098942495a846df0f8a2c11 new name.txt\0"
        + "u UD N... 100644 100644 000000 100644 3e757656cf36eca53338e520d134963a44f793f8 "
        + "ba2906d0666cf726c7eaadd2cd3db615dedfdf3a 0000000000000000000000000000000000000000 staged-new.txt\0"
        + "u UU N... 100644 100644 100644 100644 2d70f87180af4132ec306e7ff6eeebffb6bd67a2 "
        + "abd82dff563c33bd93afe51ee53d60e7aa20123d 77c4ef0acd923d2771fae5f01dcab266c95b8628 заметка.md\0"

    @Test("Branch headers, staged and unstaged sides, rename, untracked and ignored")
    func workingTreeChanges() {
        let status = GitParser.status(Self.workingTree)
        #expect(status.branch == "main")
        #expect(status.head == "1832fe4de939e25ae5a4f6d4dc7c7ce86c8e6c15")
        #expect(status.upstream == nil)
        #expect(status.ahead == 0 && status.behind == 0)
        #expect(
            status.changes == [
                FileChange(path: "feat.txt", kind: .deleted),
                FileChange(path: "file with space.txt", kind: .modified, isStaged: true),
                FileChange(path: "file with space.txt", kind: .modified),
                FileChange(path: "img.bin", kind: .added, isStaged: true),
                FileChange(path: "new name.txt", oldPath: "old.txt", kind: .renamed, isStaged: true),
                FileChange(path: "noeol.txt", kind: .added),
                FileChange(path: "заметка.md", kind: .modified),
                FileChange(path: "untracked dir/a b.txt", kind: .untracked),
            ]
        )
        #expect(status.ignored == ["debug.log"])
    }

    @Test("Unmerged entries are conflicted")
    func unmerged() {
        let status = GitParser.status(Self.conflicted)
        #expect(
            status.changes == [
                FileChange(path: "new name.txt", kind: .modified, isStaged: true),
                FileChange(path: "staged-new.txt", kind: .conflicted),
                FileChange(path: "заметка.md", kind: .conflicted),
            ]
        )
        #expect(
            status.unmerged == [
                UnmergedEntry(
                    path: "staged-new.txt",
                    code: "UD",
                    theirsMode: "000000",
                    baseObject: "3e757656cf36eca53338e520d134963a44f793f8",
                    oursObject: "ba2906d0666cf726c7eaadd2cd3db615dedfdf3a",
                    theirsObject: "0000000000000000000000000000000000000000"
                ),
                UnmergedEntry(
                    path: "заметка.md",
                    code: "UU",
                    baseObject: "2d70f87180af4132ec306e7ff6eeebffb6bd67a2",
                    oursObject: "abd82dff563c33bd93afe51ee53d60e7aa20123d",
                    theirsObject: "77c4ef0acd923d2771fae5f01dcab266c95b8628"
                ),
            ]
        )
    }

    static let unmergedKinds =
        "u AA N... 000000 100644 100644 100644 0000000000000000000000000000000000000000 "
        + "abd82dff563c33bd93afe51ee53d60e7aa20123d 77c4ef0acd923d2771fae5f01dcab266c95b8628 both added.txt\0"
        + "u UU SC.. 160000 160000 160000 160000 2d70f87180af4132ec306e7ff6eeebffb6bd67a2 "
        + "abd82dff563c33bd93afe51ee53d60e7aa20123d 77c4ef0acd923d2771fae5f01dcab266c95b8628 vendor/lib\0"
        + "u UU N... 100644 100644 120000 120000 2d70f87180af4132ec306e7ff6eeebffb6bd67a2 "
        + "abd82dff563c33bd93afe51ee53d60e7aa20123d 77c4ef0acd923d2771fae5f01dcab266c95b8628 link\0"
        + "u AU N... 000000 100644 000000 100644 0000000000000000000000000000000000000000 "
        + "abd82dff563c33bd93afe51ee53d60e7aa20123d 0000000000000000000000000000000000000000 x~HEAD\0"
        + "u DU N... 100644 000000 100644 100644 2d70f87180af4132ec306e7ff6eeebffb6bd67a2 "
        + "0000000000000000000000000000000000000000 77c4ef0acd923d2771fae5f01dcab266c95b8628 gone.txt\0"
        + "u UU N... 100644 100755 100755 100755 2d70f87180af4132ec306e7ff6eeebffb6bd67a2 "
        + "abd82dff563c33bd93afe51ee53d60e7aa20123d 77c4ef0acd923d2771fae5f01dcab266c95b8628 run.sh\0"

    @Test("Only both sides changing a regular file is a conflict the file itself can resolve")
    func unmergedKindsOfConflict() {
        let entries = GitParser.status(Self.unmergedKinds).unmerged
        #expect(entries.map(\.code) == ["AA", "UU", "UU", "AU", "DU", "UU"])
        #expect(entries.map(\.isSubmodule) == [false, true, false, false, false, false])
        #expect(entries.map(\.isContentConflict) == [true, false, false, false, false, true])
        #expect(entries[2].theirsMode == "120000")
    }

    @Test("The merge attribute decides whether git left markers: unset, binary or a driver of one's own do not")
    func mergeAttribute() {
        let values = GitParser.attributeValues(
            "a.txt\0merge\0unspecified\0b.txt\0merge\0set\0c.txt\0merge\0unset\0d.txt\0merge\0binary\0"
                + "e.txt\0merge\0ours\0f.txt\0merge\0text\0broken\0merge\0"
        )
        #expect(values.count == 6)
        let markers = ["a.txt", "b.txt", "c.txt", "d.txt", "e.txt", "f.txt"].map {
            UnmergedEntry.mergesWithMarkers(attribute: values[$0])
        }
        #expect(markers == [true, true, false, false, false, true])
        // A path git printed nothing for is not trusted to hold markers.
        #expect(UnmergedEntry.mergesWithMarkers(attribute: nil) == false)
    }

    @Test("Repository without commits has no head")
    func noCommitsYet() {
        let status = GitParser.status("# branch.oid (initial)\0# branch.head main\0? README.md\0")
        #expect(status.head == nil)
        #expect(status.branch == "main")
        #expect(status.changes == [FileChange(path: "README.md", kind: .untracked)])
    }

    @Test("Detached HEAD has no branch")
    func detached() {
        let status = GitParser.status(
            "# branch.oid bde5d5cdf70669f3f66e7404fa817144a1593bab\0# branch.head (detached)\0"
        )
        #expect(status.branch == nil)
        #expect(status.head == "bde5d5cdf70669f3f66e7404fa817144a1593bab")
    }

    @Test("Upstream with ahead and behind counts")
    func upstream() {
        let status = GitParser.status(
            "# branch.oid 5ed3d2ef\0# branch.head feature/x\0# branch.upstream origin/feature/x\0# branch.ab +2 -3\0"
        )
        #expect(status.branch == "feature/x")
        #expect(status.upstream == "origin/feature/x")
        #expect(status.ahead == 2)
        #expect(status.behind == 3)
        #expect(status.isUpstreamGone == false)
        #expect(status.existingUpstream == "origin/feature/x")
    }

    @Test("An upstream without counts is gone from the remote and counts as none")
    func goneUpstream() {
        // Captured from git 2.45 after the remote branch was deleted and `fetch --prune` ran.
        let status = GitParser.status("# branch.oid dbed4330\0# branch.head main\0# branch.upstream origin/gone\0")
        #expect(status.upstream == "origin/gone")
        #expect(status.isUpstreamGone)
        #expect(status.existingUpstream == nil)
        #expect(GitParser.status("# branch.oid dbed4330\0# branch.head main\0").isUpstreamGone == false)
    }

    @Test("Unknown headers, records and truncated lines are skipped")
    func unknownLines() {
        let status = GitParser.status(
            "# branch.head main\0# stash 3\0# future.header x\0z something new\0" + "1 M. N... 100644\0? kept.txt\0"
        )
        #expect(status.branch == "main")
        #expect(status.changes == [FileChange(path: "kept.txt", kind: .untracked)])
    }

    @Test("Copy and type change in the index")
    func copyAndTypeChange() {
        let status = GitParser.status(
            "2 C. N... 100644 100644 100644 aaaa aaaa C75 copy of a.txt\0a.txt\0"
                + "1 T. N... 100644 120000 120000 bbbb cccc link\0"
        )
        #expect(
            status.changes == [
                FileChange(path: "copy of a.txt", oldPath: "a.txt", kind: .copied, isStaged: true),
                FileChange(path: "link", kind: .modified, isStaged: true),
            ]
        )
    }

    @Test("Empty output is a clean, unknown branch")
    func empty() {
        #expect(GitParser.status("") == StatusSnapshot(branch: nil, head: nil))
    }
}
