#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The files one commit changes against its first parent, as a push lists them.
package struct CommitChanges: Codable, Sendable, Hashable {
    package var hash: String
    /// The first parent; `nil` for a root commit, whose changes are against the empty tree.
    package var parent: String?
    package var changes: [FileChange]

    package init(hash: String, parent: String?, changes: [FileChange]) {
        self.hash = hash
        self.parent = parent
        self.changes = changes
    }
}

/// The two ends of the diff that shows what several commits did to a file together.
package struct CommitSpan: Codable, Sendable, Hashable {
    /// The first parent of the earliest commit; `nil` for the empty tree, before a root commit.
    package var base: String?
    /// The latest commit.
    package var tip: String

    package init(base: String?, tip: String) {
        self.base = base
        self.tip = tip
    }
}

/// One file as a run of commits changes it, followed through its renames.
package struct ZippedChange: Codable, Sendable, Hashable {
    /// The path before the first commit that touched the file; `nil` when one of them added it.
    package var before: String?
    /// The path after the last; `nil` when one of them deleted it.
    package var after: String?
    /// The change itself when one commit touched the file.
    package var only: FileChange?
    /// The ends of the file's diff when several commits touched it; `nil` when one did.
    package var span: CommitSpan?
    /// Lines the commits add to the file, added up; `nil` when it is binary in one of them.
    package var summedAdditions: Int?
    /// Lines the commits remove from the file, added up; `nil` when it is binary in one of them.
    package var summedDeletions: Int?

    /// The paths the span's diff is read over: before and after.
    package var paths: [String] {
        before == after ? [after].compactMap(\.self) : [before, after].compactMap(\.self)
    }

    /// Returns the file as one change: the only commit's own change, else the run's kind with the counts of the
    /// span's diff.
    ///
    /// - Parameter counts: The span's diff read over ``paths``, `nil` while it is not read.
    /// - Returns: The change; while the diff is not read, or it does not show the file as the commits leave it,
    ///   with the commits' counts added up.
    package func change(counts: [FileChange]?) -> FileChange {
        if let only { return only }
        let kind: FileChangeKind =
            switch (before, after) {
            case (nil, _): .added
            case (_, nil): .deleted
            case (let before?, let after?): before == after ? .modified : .renamed
            }
        let lines = counts.flatMap(diffCounts(in:)) ?? (summedAdditions, summedDeletions)
        return FileChange(
            path: after ?? before ?? "",
            oldPath: kind == .renamed ? before : nil,
            kind: kind,
            additions: lines.additions,
            deletions: lines.deletions
        )
    }

    /// The counts the span's diff shows for the file, `nil` when it does not show it as the commits leave it, as
    /// when git paired it with another file as a rename.
    private func diffCounts(in diff: [FileChange]) -> (additions: Int?, deletions: Int?)? {
        func entry(_ path: String) -> FileChange? { diff.first { $0.path == path } }
        guard let after else {
            guard let before, let gone = entry(before), gone.kind == .deleted else { return nil }
            return (gone.additions, gone.deletions)
        }
        // Not in the diff: the commits put the file back as it was.
        guard let now = entry(after) else { return before == after ? (0, 0) : nil }
        switch now.kind {
        case .renamed where now.oldPath == before, .added where before == nil, .modified where before == after:
            return (now.additions, now.deletions)
        case .added:
            // A rename git did not pair, the content changed too much: the old file goes, the new one comes.
            guard let before, let gone = entry(before), gone.kind == .deleted else { return nil }
            return (Self.sum(now.additions, gone.additions), Self.sum(now.deletions, gone.deletions))
        default:
            return nil
        }
    }

    private static func sum(_ one: Int?, _ other: Int?) -> Int? {
        one.flatMap { first in other.map { first + $0 } }
    }
}

/// The files of commits selected together as one list, their changes zipped into one entry per file.
package enum ChangeZip {
    /// Returns each file the commits change once, followed through renames from the earliest commit to the latest:
    /// from its path before the first change to its path after the last.
    ///
    /// A file one of them adds is added and one they delete is deleted; a file added and then deleted is left out,
    /// and one deleted and then added again is modified. Each commit's changes are against the files as the commits
    /// before it left them, so two files that swap names in one commit stay apart. A merge listed with the commits
    /// it merged changes the same files again: an add or delete of a file already added or deleted, or a rename to
    /// where it already is, joins that file.
    ///
    /// When each commit is the first parent of the next, every file several of them touch has the span of them all:
    /// the others leave it as it is, so one diff reads them all.
    /// - Parameter commits: The commits, oldest first, each against its first parent.
    /// - Returns: The files in the order the commits first touch them.
    package static func files(of commits: [CommitChanges]) -> [ZippedChange] {
        var zipper = Zipper()
        for commit in commits { zipper.add(commit) }
        let files = zipper.runs.compactMap(\.zipped)
        guard let first = commits.first, let last = commits.last,
            zip(commits, commits.dropFirst()).allSatisfy({ $1.parent == $0.hash })
        else { return files }
        let whole = CommitSpan(base: first.parent, tip: last.hash)
        return files.map { file in
            var spanned = file
            if spanned.span != nil { spanned.span = whole }
            return spanned
        }
    }

    /// Returns the paths to read the diff of each span over, for the files several commits touch.
    package static func spans(of files: [ZippedChange]) -> [CommitSpan: [String]] {
        var paths: [CommitSpan: [String]] = [:]
        for file in files {
            guard let span = file.span else { continue }
            paths[span, default: []].append(contentsOf: file.paths)
        }
        return paths
    }

    /// The path a change starts from, `nil` when it makes a new file.
    private static func before(_ change: FileChange) -> String? {
        switch change.kind {
        case .added, .copied, .untracked: nil
        default: change.oldPath ?? change.path
        }
    }

    /// The path a change leaves, `nil` when it deletes the file.
    private static func after(_ change: FileChange) -> String? {
        change.kind == .deleted ? nil : change.path
    }

    /// The files through the commits so far.
    private struct Zipper {
        var runs: [Run] = []
        /// The run of each path a file has now.
        var live: [String: Int] = [:]
        /// The run of each path a file was deleted at.
        var gone: [String: Int] = [:]

        mutating func add(_ commit: CommitChanges) {
            let found = runs(of: commit.changes)
            // Every run leaves its old path before any takes a new one: in a swap each takes the other's.
            for case let run? in found {
                if let path = runs[run].after, live[path] == run { live[path] = nil }
                if let path = runs[run].deletedAt, gone[path] == run { gone[path] = nil }
            }
            for (change, found) in zip(commit.changes, found) {
                let run = found ?? runs.count
                if run == runs.count {
                    runs.append(Run(change, of: commit))
                } else {
                    runs[run].extend(with: change, of: commit)
                }
                if let path = runs[run].after {
                    live[path] = run
                } else if let path = runs[run].deletedAt {
                    gone[path] = run
                }
            }
        }

        /// The run each of one commit's changes goes on, `nil` for a new one; each run takes one change at most.
        private func runs(of changes: [FileChange]) -> [Int?] {
            var claimed: Set<Int> = []
            var found = [Int?](repeating: nil, count: changes.count)
            // A change from where a file is now goes first: another one only lands on the same path.
            for (index, change) in changes.enumerated() {
                guard let from = before(change), let run = live[from], claimed.insert(run).inserted else { continue }
                found[index] = run
            }
            for (index, change) in changes.enumerated() where found[index] == nil {
                let candidates =
                    before(change).map { [gone[$0], after(change).flatMap { live[$0] }] }
                    ?? [gone[change.path], live[change.path]]
                found[index] = candidates.compactMap(\.self).first { claimed.insert($0).inserted }
            }
            return found
        }
    }

    /// One file through the commits so far.
    private struct Run {
        var before: String?
        var after: String?
        /// The path the file was deleted at, while it is deleted.
        var deletedAt: String?
        var base: String?
        var tip: String
        var only: FileChange?
        var touches = 1
        var additions: Int?
        var deletions: Int?

        init(_ change: FileChange, of commit: CommitChanges) {
            before = ChangeZip.before(change)
            after = ChangeZip.after(change)
            deletedAt = after == nil ? before : nil
            base = commit.parent
            tip = commit.hash
            only = change
            additions = change.additions
            deletions = change.deletions
        }

        mutating func extend(with change: FileChange, of commit: CommitChanges) {
            after = ChangeZip.after(change)
            deletedAt = after == nil ? ChangeZip.before(change) : nil
            tip = commit.hash
            touches += 1
            additions = additions.flatMap { sum in change.additions.map { sum + $0 } }
            deletions = deletions.flatMap { sum in change.deletions.map { sum + $0 } }
        }

        /// The file as the commits leave it; `nil` for one they added and deleted.
        var zipped: ZippedChange? {
            if touches == 1 {
                return ZippedChange(
                    before: before,
                    after: after,
                    only: only,
                    summedAdditions: additions,
                    summedDeletions: deletions
                )
            }
            guard before != nil || after != nil else { return nil }
            return ZippedChange(
                before: before,
                after: after,
                span: CommitSpan(base: base, tip: tip),
                summedAdditions: additions,
                summedDeletions: deletions
            )
        }
    }
}
