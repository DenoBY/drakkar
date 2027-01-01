import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension CLIGitClient {
    package func status(in repository: URL) async throws -> StatusSnapshot {
        GitParser.status(try await git(GitOutput.statusArguments, in: repository).stdoutText)
    }

    package func diff(
        _ target: DiffTarget,
        paths: [String],
        contextLines: Int,
        in repository: URL
    ) async throws -> [FileDiff] {
        let format = GitOutput.unifiedDiffArguments(contextLines: contextLines)
        var diffs = GitParser.unifiedDiff(try await diffOutput(target, format: format, paths: paths, in: repository))
        try await markBinariesWithoutPatch(&diffs, of: target, in: repository)
        return diffs
    }

    /// Marks binary the files git printed no patch for: a binary renamed or copied unchanged, or with only its mode
    /// changed, has no `Binary files` line, and only numstat tells it from text.
    private func markBinariesWithoutPatch(_ diffs: inout [FileDiff], of target: DiffTarget, in repository: URL)
        async throws
    {
        let unsure = diffs.indices.filter { diffs[$0].hunks.isEmpty && diffs[$0].unreadable == nil }
        guard !unsure.isEmpty else { return }
        // Both sides of a rename: numstat finds it only with both in the pathspec.
        let paths = Set(unsure.flatMap { [diffs[$0].change.path] + (diffs[$0].change.oldPath.map { [$0] } ?? []) })
        let stats = try await numstat(target, paths: Array(paths), in: repository)
        let binary = Set(stats.filter(\.isBinary).map(\.path))
        for index in unsure where binary.contains(diffs[index].change.path) { diffs[index].unreadable = .binary }
    }

    package func numstat(_ target: DiffTarget, paths: [String], in repository: URL) async throws -> [DiffStat] {
        GitParser.numstat(
            try await diffOutput(target, format: GitOutput.numstatArguments, paths: paths, in: repository)
        )
    }

    package func changedFiles(_ target: DiffTarget, in repository: URL) async throws -> [FileChange] {
        GitParser.changedFiles(
            try await diffOutput(target, format: GitOutput.changedFilesArguments, paths: [], in: repository)
        )
    }

    /// Runs the diff of `target`.
    ///
    /// `diff` and `show` read no pathspec file: past ``pathsOnCommandLine`` paths the diff runs a batch of them at
    /// a time, in the order git sorts them, and their output is joined.
    private func diffOutput(
        _ target: DiffTarget,
        format: [String],
        paths: [String],
        in repository: URL
    ) async throws -> String {
        guard paths.count > Self.pathsOnCommandLine else {
            return try await diffOutput(target, format: format, batch: paths, in: repository)
        }
        let sorted = paths.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        var output = ""
        for start in stride(from: 0, to: sorted.count, by: Self.pathsOnCommandLine) {
            let batch = Array(sorted[start..<min(start + Self.pathsOnCommandLine, sorted.count)])
            output += try await diffOutput(target, format: format, batch: batch, in: repository)
        }
        return output
    }

    /// Runs the diff of `target` for paths that fit the command line.
    ///
    /// `--merge-base` refuses a base that shares several merge bases with `HEAD` (criss-cross merges);
    /// the diff then starts at the one `git merge-base` picks, as `git diff base...HEAD` does.
    private func diffOutput(
        _ target: DiffTarget,
        format: [String],
        batch paths: [String],
        in repository: URL
    ) async throws -> String {
        let arguments = try await diffArguments(target, format: format, in: repository)
        do {
            return try await git(arguments + Self.pathspec(paths), in: repository).stdoutText
        } catch GitError.commandFailed(let command, let status, let message, let output)
            where message.contains("multiple merge bases")
        {
            let base: String
            let tip: [String]
            switch target {
            case .sinceMergeBase(let named): (base, tip) = (named, [])
            case .committedSinceMergeBase(let named): (base, tip) = (named, ["HEAD"])
            default: throw GitError.commandFailed(command: command, status: status, message: message, output: output)
            }
            guard let fork = try await mergeBase(base, "HEAD", in: repository) else {
                throw GitError.commandFailed(command: command, status: status, message: message, output: output)
            }
            return try await git(["diff"] + format + [fork] + tip + Self.pathspec(paths), in: repository).stdoutText
        }
    }

    /// The diff command for `target` with `format` options, without paths.
    func diffArguments(_ target: DiffTarget, format: [String], in repository: URL) async throws -> [String] {
        switch target {
        case .workingTree:
            let base = try await hasCommits(in: repository) ? "HEAD" : try await emptyTree(in: repository)
            return ["diff"] + format + [base]
        case .sinceMergeBase(let base):
            return ["diff"] + format + ["--merge-base", try Self.notAnOption(base)]
        case .committedSinceMergeBase(let base):
            return ["diff"] + format + ["--merge-base", try Self.notAnOption(base), "HEAD"]
        case .commit(let commit):
            // `--diff-merges=first-parent` keeps a merge commit as one plain diff.
            return ["show", "--format=", "--diff-merges=first-parent"] + format + [try Self.notAnOption(commit)]
        case .commitAgainst(let commit, let parent):
            return ["diff"] + format + [try Self.notAnOption(parent), commit]
        case .staged(let base):
            return ["diff", "--cached"] + format + [try Self.notAnOption(base)]
        case .unstaged:
            return ["diff"] + format
        }
    }

    package func mergeBase(_ first: String, _ second: String, in repository: URL) async throws -> String? {
        let ends = [try Self.notAnOption(first), try Self.notAnOption(second)]
        let result = try await git(["merge-base"] + ends, in: repository, accepting: [0, 1])
        return result.succeeded ? Self.trimmed(result) : nil
    }

    package func commitCount(_ revisions: String, in repository: URL) async throws -> Int {
        // `--` keeps a revision that is also a file name from being read as a path.
        Int(Self.trimmed(try await git(["rev-list", "--count", Self.notAnOption(revisions), "--"], in: repository)))
            ?? 0
    }

    /// git lets a ref be named `--output=<file>`, and would empty that file.
    static func notAnOption(_ revision: String) throws -> String {
        guard !revision.hasPrefix("-") else {
            throw GitError.commandFailed(
                command: "diff",
                status: -1,
                message: "A branch whose name starts with - can't be compared with."
            )
        }
        return revision
    }
}
