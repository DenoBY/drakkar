import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// Conflicts on conflicts no edit of a file resolves: the buttons of each kind and the line under them, the
/// choice and how the summary says it, the question when work is lost, and a file against a link as one.
extension ResolveConflictsTests {
    static let kinds: [String: ConflictKind] = [
        "daemon/helper.py": .deletedOnOneSide(.incoming),
        "assets/Drakkar.icns": .whole,
        "docs/CHANGELOG.md": .unmarkedText,
        "START.md": .link,
        "vendor/lib": .submodule,
        "config~HEAD": .fileAgainstFolder(name: "config", fileSide: .branch),
        "l": .fileAgainstLink(name: "l", fileSide: .incoming),
        "l~main": .fileAgainstLink(name: "l", fileSide: .incoming),
    ]

    /// The merge of main into fix stopped on a text file and a conflict of every kind no edit resolves.
    static func kindsStop() -> GitOperation {
        var stop = mergeStop(["a.py"] + kinds.keys.sorted())
        stop.terminalPaths = kinds.keys.sorted()
        stop.conflictKinds = kinds
        return stop
    }

    /// What `conflictDetails` reads for `path`: both sides as given, and the work tree holding `onDisk`, a
    /// stage's object or another.
    static func details(
        _ path: String,
        branch: ConflictSideContent,
        incoming: ConflictSideContent,
        onDisk: String = "ours"
    ) -> ConflictDetails {
        ConflictDetails(
            kind: kinds[path] ?? .whole,
            entries: [UnmergedEntry(path: path, code: "UU", oursObject: "ours", theirsObject: "theirs")],
            branch: branch,
            incoming: incoming,
            onDisk: ConflictDisk(workTree: [path: IndexEntry(mode: "100644", object: onDisk, stage: 0, path: path)])
        )
    }

    private func openKinds(_ change: (inout ReviewRepository) -> Void = { _ in }) async throws -> Opened {
        let opened = try await open {
            $0.operationAfterStart = Self.kindsStop()
            $0.conflictDetails = [
                "daemon/helper.py": Self.details(
                    "daemon/helper.py",
                    branch: .changed(added: 1, removed: 1),
                    incoming: .deleted
                ),
                "assets/Drakkar.icns": Self.details(
                    "assets/Drakkar.icns",
                    branch: .whole(bytes: 18),
                    incoming: .whole(bytes: 21)
                ),
                "START.md": Self.details(
                    "START.md",
                    branch: .link(target: "docs/start.md"),
                    incoming: .link(target: "docs/install.md")
                ),
                "vendor/lib": Self.details(
                    "vendor/lib",
                    branch: .commit(hash: "a3f02c4aaaa", subject: nil),
                    incoming: .commit(hash: "6b1d951bbbb", subject: "Drop the legacy socket path")
                ),
            ]
            $0.stageBlobs = [2: ["assets/Drakkar.icns": Data([0x89, 0, 1])]]
            change(&$0)
        }
        _ = try await mergeIntoConflict(opened)
        await opened.review.conflicts.resolveMyself()
        return opened
    }

    @Test("Each kind gets its buttons and the line under them; several files get Accept either side")
    func buttonsByKind() async throws {
        let opened = try await openKinds()
        let facts = try conflicts(opened.review)
        let actions = { (path: String) in facts.actions(for: [path]) }
        let sides: [ConflictsResolve] = [.choose(.accept(.branch)), .choose(.accept(.incoming))]
        #expect(
            actions("daemon/helper.py")
                == ConflictsActions(
                    resolves: [.choose(.keep), .choose(.delete)],
                    merge: false,
                    line: "Deleted on main, changed on fix."
                )
        )
        #expect(
            actions("assets/Drakkar.icns")
                == ConflictsActions(resolves: sides, merge: false, line: "Binary: fix 18 B, main 21 B.")
        )
        #expect(
            actions("docs/CHANGELOG.md")
                == ConflictsActions(
                    resolves: sides,
                    merge: true,
                    line: "Marked binary in .gitattributes, but it is text: Merge… shows both versions."
                )
        )
        #expect(
            actions("START.md")
                == ConflictsActions(
                    resolves: sides,
                    merge: false,
                    line: "Link: fix → docs/start.md, main → docs/install.md."
                )
        )
        #expect(
            actions("vendor/lib")
                == ConflictsActions(resolves: sides, merge: false, line: "Submodule: fix at a3f02c4, main at 6b1d951.")
        )
        #expect(
            actions("config~HEAD")
                == ConflictsActions(
                    resolves: [.choose(.keepFile), .choose(.keepFolder)],
                    merge: nil,
                    line: "File config on fix, folder config/ on main."
                )
        )
        #expect(actions("l").resolves == [.choose(.keepFile), .choose(.keepLink)])
        #expect(actions("l~main").merge == nil)
        #expect(actions("l~main").line == "File l on main, link l on fix.")
        #expect(
            facts.actions(for: ["daemon/helper.py", "a.py"])
                == ConflictsActions(
                    resolves: [.accept(.branch), .accept(.incoming)],
                    merge: false,
                    line: "Merge… takes one file at a time."
                )
        )
        #expect(
            [ConflictsResolve.accept(.incoming), .choose(.accept(.branch)), .choose(.keep), .choose(.keepFolder)].map(
                { $0.title(names: facts.names) }
            ) == ["Accept main", "Accept fix", "Keep", "Keep folder"]
        )
        await opened.review.conflicts.openMergeEditor("START.md")
        #expect(try conflicts(opened.review).editor == nil)
    }

    @Test("A choice resolves its conflict, and the summary says how: kept, deleted, file kept, folder kept")
    func choiceResolves() async throws {
        let opened = try await openKinds()
        let review = opened.review
        let delete = try #require(await review.conflicts.conflictsChoice(.choose(.delete), paths: ["daemon/helper.py"]))
        #expect(delete.question == nil)
        await review.conflicts.resolveConflicts(delete)
        #expect(opened.calls.last == "choose delete daemon/helper.py")
        let folder = try #require(await review.conflicts.conflictsChoice(.choose(.keepFolder), paths: ["config~HEAD"]))
        await review.conflicts.resolveConflicts(folder)
        #expect(opened.calls.last == "choose keepFolder config~HEAD")
        let facts = try conflicts(review)
        #expect(facts.resolved["daemon/helper.py"] == .deleted)
        #expect(facts.resolved["config~HEAD"] == .folderKept)
        #expect(!facts.open.map(\.path).contains("daemon/helper.py"))
        #expect(ConflictResolution(.keep) == .kept)
        #expect(ConflictResolution(.keepFile) == .fileKept)
    }

    @Test("Either path of a file against a link resolves the pair, and both say how, not resolved outside")
    func pairResolvesBoth() async throws {
        let opened = try await openKinds()
        let choice = try #require(await opened.review.conflicts.conflictsChoice(.choose(.keepLink), paths: ["l~main"]))
        #expect(choice.picks.map(\.details.paths) == [["l", "l~main"]])
        await opened.review.conflicts.resolveConflicts(choice)
        #expect(opened.calls.last == "choose keepLink l,l~main")
        let facts = try conflicts(opened.review)
        #expect(facts.resolved["l"] == .linkKept)
        #expect(facts.resolved["l~main"] == .linkKept)

        // Accept of both rows of a pair resolves it once.
        let again = try await openKinds()
        let both = try #require(
            await again.review.conflicts.conflictsChoice(.accept(.incoming), paths: ["l", "l~main"])
        )
        #expect(both.picks.map(\.choice) == [.keepFile])
    }

    @Test("Accept of several files: a text file takes the side, a conflict no edit resolves takes what the side did")
    func acceptSeveral() async throws {
        let opened = try await openKinds()
        await opened.review.conflicts.acceptConflicts(.incoming, paths: ["a.py", "daemon/helper.py", "config~HEAD"])
        #expect(
            opened.calls.suffix(3) == [
                "accept incoming a.py", "choose keepFolder config~HEAD", "choose delete daemon/helper.py",
            ]
        )
        let facts = try conflicts(opened.review)
        #expect(facts.resolved["a.py"] == .accepted(.incoming))
        #expect(facts.resolved["daemon/helper.py"] == .deleted)
        #expect(facts.resolved["config~HEAD"] == .folderKept)
    }

    @Test("Only a choice that loses work asks, as in Commit; Accept of several losing work lists them")
    func questionWhenWorkIsLost() async throws {
        let opened = try await openKinds {
            $0.conflictDetails["assets/Drakkar.icns"] = Self.details(
                "assets/Drakkar.icns",
                branch: .whole(bytes: 18),
                incoming: .whole(bytes: 21),
                onDisk: "edited"
            )
            $0.conflictDetails["daemon/helper.py"] = Self.details(
                "daemon/helper.py",
                branch: .changed(added: 1, removed: 1),
                incoming: .deleted,
                onDisk: "edited"
            )
        }
        let review = opened.review
        let keep = try #require(await review.conflicts.conflictsChoice(.choose(.keep), paths: ["daemon/helper.py"]))
        #expect(keep.question == nil)
        let replace = try #require(
            await review.conflicts.conflictsChoice(.choose(.accept(.incoming)), paths: ["assets/Drakkar.icns"])
        )
        #expect(
            replace.question
                == ConflictQuestion(
                    title: "Replace assets/Drakkar.icns?",
                    lead: "It was changed after the merge stopped. Accept main writes main’s version over it.",
                    button: "Accept main"
                )
        )
        let several = try #require(
            await review.conflicts.conflictsChoice(
                .accept(.incoming),
                paths: ["a.py", "assets/Drakkar.icns", "daemon/helper.py"]
            )
        )
        #expect(
            several.question
                == ConflictQuestion(
                    title: "Accept main over 2 changed files?",
                    lead: "They were changed after the merge stopped. The changes are lost:",
                    files: ["assets/Drakkar.icns", "daemon/helper.py"],
                    button: "Accept main"
                )
        )
        // Asking changed nothing.
        #expect(opened.calls == ["merge main in fix"])
        await review.conflicts.resolveConflicts(replace)
        #expect(try conflicts(review).resolved["assets/Drakkar.icns"] == .accepted(.incoming))
    }

    @Test("Files changed while the user chose: nothing changes and a notice says so; a submodule left is told")
    func refusalsAndSubmodule() async throws {
        let opened = try await openKinds()
        let review = opened.review
        let delete = try #require(await review.conflicts.conflictsChoice(.choose(.delete), paths: ["daemon/helper.py"]))
        opened.change { $0.choiceFailure = .changedOnDisk(path: "daemon/helper.py") }
        await review.conflicts.resolveConflicts(delete)
        #expect(opened.calls.last == "refused delete")
        #expect(
            review.notice
                == .failure(
                    title: "Not resolved",
                    detail: "daemon/helper.py changed on disk while you chose, so nothing was changed. Choose again."
                )
        )
        #expect(try conflicts(review).open.map(\.path).contains("daemon/helper.py"))

        let submodule = try #require(
            await review.conflicts.conflictsChoice(.choose(.accept(.incoming)), paths: ["vendor/lib"])
        )
        opened.change { $0.choiceOutcome = .submoduleLeft(path: "vendor/lib", reason: .changed) }
        await review.conflicts.resolveConflicts(submodule)
        #expect(
            review.notice
                == .done(
                    title: "vendor/lib records main’s commit",
                    detail: "Its folder holds changes or new files, so it stays at the commit it was on."
                )
        )
        #expect(try conflicts(review).resolved["vendor/lib"] == .accepted(.incoming))
    }
}
