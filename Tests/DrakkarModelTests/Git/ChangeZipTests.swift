import Foundation
import Testing

@testable import DrakkarModel

@Suite("Change zip")
struct ChangeZipTests {
    private func modified(_ path: String, _ added: Int = 1, _ removed: Int = 1) -> FileChange {
        FileChange(path: path, kind: .modified, additions: added, deletions: removed)
    }

    private func added(_ path: String, _ lines: Int = 1) -> FileChange {
        FileChange(path: path, kind: .added, additions: lines, deletions: 0)
    }

    private func deleted(_ path: String, _ lines: Int = 1) -> FileChange {
        FileChange(path: path, kind: .deleted, additions: 0, deletions: lines)
    }

    private func moved(_ from: String, _ to: String) -> FileChange {
        FileChange(path: to, oldPath: from, kind: .renamed, additions: 0, deletions: 0)
    }

    /// Zips commits `c1`, `c2`… made in that order; `pN` is the first parent of `cN+1`, the commit before it only
    /// when `chained`.
    private func zip(_ commits: [FileChange]..., chained: Bool = false) -> [ZippedChange] {
        ChangeZip.files(
            of: commits.enumerated().map { index, changes in
                CommitChanges(hash: "c\(index + 1)", parent: "\(chained ? "c" : "p")\(index)", changes: changes)
            }
        )
    }

    /// Each file as `before → after` over `base..tip`, or `only` for one commit's own change.
    private func shape(_ files: [ZippedChange]) -> [String] {
        files.map { file in
            let paths = "\(file.before ?? "∅") → \(file.after ?? "∅")"
            guard let span = file.span else { return "\(paths) only" }
            return "\(paths) \(span.base ?? "∅")..\(span.tip)"
        }
    }

    @Test("One commit's files stay as they are")
    func single() {
        let files = zip([modified("A"), moved("B", "C"), deleted("D"), added("E")])
        #expect(shape(files) == ["A → A only", "B → C only", "D → ∅ only", "∅ → E only"])
        #expect(files.map { $0.change(counts: nil) } == [modified("A"), moved("B", "C"), deleted("D"), added("E")])
    }

    @Test("A file several commits change is one, from before the first of them to after the last")
    func chained() {
        #expect(shape(zip([modified("A")], [modified("A")])) == ["A → A p0..c2"])
        #expect(
            shape(zip([deleted("X"), modified("A")], [modified("A")], [added("B")]))
                == ["X → ∅ only", "A → A p0..c2", "∅ → B only"]
        )
        #expect(
            shape(zip([modified("A"), modified("X")], [modified("A")], [], [modified("X")])) == [
                "A → A p0..c2", "X → X p0..c4",
            ]
        )
        #expect(shape(zip([added("A")], [modified("A")])) == ["∅ → A p0..c2"])
        #expect(shape(zip([modified("A")], [], [deleted("A")])) == ["A → ∅ p0..c3"])
    }

    @Test("A file is followed through its renames")
    func renames() {
        #expect(shape(zip([modified("A")], [moved("A", "B")], [modified("B")])) == ["A → B p0..c3"])
        #expect(shape(zip([moved("A", "B")], [deleted("B")])) == ["A → ∅ p0..c2"])
        #expect(shape(zip([modified("A")], [moved("A", "B")], [moved("B", "C")])) == ["A → C p0..c3"])
        #expect(
            shape(zip([moved("A", "B")], [moved("B", "C"), added("A")], [moved("A", "X")]))
                == ["A → C p0..c2", "∅ → X p1..c3"]
        )
    }

    @Test("Of commits that follow one another, every file several touch is read from before the first to the last")
    func chain() {
        let files = zip([modified("A")], [modified("A"), modified("B")], [modified("B")], [added("C")], chained: true)
        #expect(shape(files) == ["A → A c0..c4", "B → B c0..c4", "∅ → C only"])
        #expect(ChangeZip.spans(of: files) == [CommitSpan(base: "c0", tip: "c4"): ["A", "B"]])
    }

    @Test("Two files that swap names in one commit stay apart")
    func swap() {
        #expect(shape(zip([moved("A", "B"), moved("B", "A")], [modified("A")])) == ["A → B only", "B → A p0..c2"])
    }

    @Test("Added and then deleted is left out; deleted and then added is modified")
    func addedAndDeleted() {
        #expect(zip([added("A")], [deleted("A")]).isEmpty)
        #expect(zip([added("A")], [moved("A", "B")], [deleted("B")]).isEmpty)
        #expect(shape(zip([added("A")], [deleted("A")], [added("A")])) == ["∅ → A p0..c3"])
        #expect(shape(zip([deleted("A")], [added("A")])) == ["A → A p0..c2"])
        #expect(shape(zip([moved("A", "B")], [deleted("B")], [added("B")])) == ["A → B p0..c3"])
    }

    @Test("A merge listed with the commits it merged joins the files they changed")
    func mergeWithItsCommits() {
        let commits = [
            CommitChanges(hash: "f1", parent: "base", changes: [modified("x"), added("y"), moved("a", "b")]),
            CommitChanges(hash: "f2", parent: "f1", changes: [modified("x"), deleted("z")]),
            CommitChanges(
                hash: "merge",
                parent: "main",
                changes: [moved("a", "b"), modified("x"), added("y"), deleted("z")]
            ),
        ]
        #expect(
            shape(ChangeZip.files(of: commits)) == [
                "x → x base..merge", "∅ → y base..merge", "a → b base..merge", "z → ∅ f1..merge",
            ]
        )
    }

    @Test("A root commit's run starts from the empty tree")
    func root() {
        let commits = [
            CommitChanges(hash: "r", parent: nil, changes: [added("A")]),
            CommitChanges(hash: "n", parent: "r", changes: [modified("A")]),
        ]
        #expect(shape(ChangeZip.files(of: commits)) == ["∅ → A ∅..n"])
    }

    @Test("Several commits' file has the counts of its diff, and their counts added up while it is not read")
    func counts() throws {
        let edited = try #require(zip([modified("A", 2, 1)], [modified("A", 1, 1)]).first)
        #expect(edited.change(counts: nil) == modified("A", 3, 2))
        #expect(edited.change(counts: [modified("B", 9, 9), modified("A", 1, 0)]) == modified("A", 1, 0))
        // Put back as it was: the diff does not show it.
        #expect(edited.change(counts: []) == modified("A", 0, 0))

        let renamed = try #require(zip([moved("A", "B")], [modified("B", 4, 2)]).first)
        let pair = FileChange(path: "B", oldPath: "A", kind: .renamed, additions: 3, deletions: 1)
        #expect(renamed.change(counts: [pair]) == pair)
        // Changed too much for git to pair: the old file goes and the new one comes.
        #expect(
            renamed.change(counts: [deleted("A", 10), added("B", 12)])
                == FileChange(path: "B", oldPath: "A", kind: .renamed, additions: 12, deletions: 10)
        )
        // Paired by git with another file: the counts stay added up.
        let other = FileChange(path: "B", oldPath: "C", kind: .renamed, additions: 1, deletions: 1)
        #expect(
            renamed.change(counts: [other])
                == FileChange(path: "B", oldPath: "A", kind: .renamed, additions: 4, deletions: 2)
        )

        let gone = try #require(zip([modified("A", 1, 0)], [deleted("A", 5)]).first)
        #expect(gone.change(counts: [deleted("A", 4)]) == deleted("A", 4))
        #expect(gone.change(counts: []) == FileChange(path: "A", kind: .deleted, additions: 1, deletions: 5))

        let new = try #require(zip([added("A", 2)], [modified("A", 1, 1)]).first)
        #expect(new.change(counts: [added("A", 2)]) == added("A", 2))
        let binary = FileChange(path: "A", kind: .added)
        #expect(new.change(counts: [binary]) == binary)
    }

    @Test("Spans are read over the paths of their files")
    func spans() {
        let files = zip([modified("A"), moved("B", "C"), added("D")], [modified("A"), modified("C")], [added("E")])
        #expect(ChangeZip.spans(of: files) == [CommitSpan(base: "p0", tip: "c2"): ["A", "B", "C"]])
    }
}
