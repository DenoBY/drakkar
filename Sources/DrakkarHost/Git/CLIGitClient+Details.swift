import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension CLIGitClient: GitDetails {
    package func commitMessage(of commit: String, in repository: URL) async throws -> String {
        let output = try await git(
            ["log", "-1", "--no-show-signature", "--no-color", "--format=%B", commit, "--"],
            in: repository
        ).stdoutText
        return output.trimming(.newlines)
    }

    package func branches(containing commit: String, in repository: URL) async throws -> [String] {
        let listed = try await git(GitParser.containingBranchArguments(commit), in: repository).stdoutText
        // `merge-base --is-ancestor` exits with 1 when the commit is not in HEAD's history.
        let head = try await git(["merge-base", "--is-ancestor", commit, "HEAD"], in: repository, accepting: [0, 1])
        return (head.succeeded ? ["HEAD"] : []) + GitParser.branchRefs(listed).map(\.name)
    }

    package func userName(in repository: URL) async throws -> String? {
        // `config --get` exits with 1 when the key is not set.
        let result = try await git(["config", "--get", "user.name"], in: repository, accepting: [0, 1])
        let name = Self.trimmed(result)
        return name.isEmpty ? nil : name
    }

    package func userEmail(in repository: URL) async throws -> String? {
        // `config --get` exits with 1 when the key is not set.
        let result = try await git(["config", "--get", "user.email"], in: repository, accepting: [0, 1])
        let email = Self.trimmed(result)
        return email.isEmpty ? nil : email
    }

    package func trackedFiles(in repository: URL) async throws -> [String] {
        GitParser.paths(try await git(["ls-files", "-z"], in: repository).stdoutText)
    }

    package func numstat(from base: String, to tip: String, in repository: URL) async throws -> [DiffStat] {
        let arguments = ["diff"] + GitOutput.numstatArguments + ["\(base)...\(tip)", "--"]
        return GitParser.numstat(try await git(arguments, in: repository).stdoutText)
    }

    package func unpushedChangedFiles(of tip: String, in repository: URL) async throws -> [FileChange]? {
        switch try await unpushedStart(of: tip, in: repository) {
        case .nothingUnpushed:
            return []
        case .commit(let start):
            let arguments = ["diff"] + GitOutput.changedFilesArguments + [start, tip, "--"]
            return GitParser.changedFiles(try await git(arguments, in: repository).stdoutText)
        case .independent:
            return nil
        }
    }

    package func unpushedCommits(of tip: String, in repository: URL) async throws -> [String] {
        let arguments = ["rev-list", "--no-merges", "--reverse"] + Self.unpushed(tip) + ["--"]
        return try await git(arguments, in: repository).stdoutText.split(whereSeparator: \.isNewline).map(String.init)
    }

    package func mergeChanges(of merge: String, in repository: URL) async throws -> MergeCommitChanges {
        let parents = try await git(["log", "-1", "--format=%P", merge, "--"], in: repository).stdoutText
            .split(whereSeparator: \.isWhitespace).map(String.init)
        guard !parents.isEmpty else { return MergeCommitChanges(own: [], parents: []) }
        let subjects = try await git(
            ["log", "--no-walk=unsorted", "-z", "--format=%s"] + parents + ["--"],
            in: repository
        )
        .stdoutText.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        var groups: [MergeParentChanges] = []
        for (index, parent) in parents.enumerated() {
            let arguments = ["diff"] + GitOutput.changedFilesArguments + [parent, merge, "--"]
            let files = GitParser.changedFiles(try await git(arguments, in: repository).stdoutText)
            let subject = index < subjects.count ? subjects[index].trimming(.newlines) : ""
            groups.append(MergeParentChanges(hash: parent, subject: subject, files: files))
        }
        let combined = try await git(
            ["diff-tree", "--cc", "--name-only", "-z", "--no-commit-id", merge, "--"],
            in: repository
        )
        let own = Set(GitParser.paths(combined.stdoutText))
        let first = groups.first?.files ?? []
        // As against the first parent, without its counts: they would not be the merge's own lines.
        let ownFiles = first.filter { own.contains($0.path) }.map { change in
            var change = change
            change.additions = nil
            change.deletions = nil
            return change
        }
        return MergeCommitChanges(own: ownFiles, parents: groups)
    }

    package func changedFiles(ofCommits commits: [String], in repository: URL) async throws -> [String: CommitChanges] {
        guard !commits.isEmpty else { return [:] }
        // On stdin: every commit of a long-lived branch would outgrow the argument list.
        let arguments = ["log"] + GitOutput.commitsChangedFilesArguments + ["--stdin", "--"]
        let hashes = Data(commits.map { "\($0)\n" }.joined().utf8)
        return GitParser.changedFilesByCommit(try await git(arguments, in: repository, input: hashes).stdoutText)
    }

    package func changedFiles(over spans: [CommitSpan: [String]], in repository: URL) async throws
        -> [CommitSpan: [FileChange]]
    {
        var empty: String?
        var read: [CommitSpan: [FileChange]] = [:]
        for (span, paths) in spans {
            let base: String
            if let named = span.base ?? empty {
                base = named
            } else {
                base = try await emptyTree(in: repository)
                empty = base
            }
            try Task.checkCancellation()
            let named = Set(paths).sorted().map(Self.literal)
            // Too long for the arguments of a process: the whole diff holds the paths too.
            let fits = named.reduce(0) { $0 + $1.utf8.count + 1 } <= Self.pathspecBytes
            let arguments = ["diff"] + GitOutput.changedFilesArguments + [base, span.tip, "--"] + (fits ? named : [])
            read[span] = GitParser.changedFiles(try await git(arguments, in: repository).stdoutText)
        }
        return read
    }

    /// The most bytes of paths a span's diff names: a quarter of macOS's 1 MB `ARG_MAX`, which the environment
    /// shares.
    private static let pathspecBytes = 256 * 1024

    /// Where the commits of a tip that no remote-tracking branch has start from.
    private enum UnpushedStart {
        /// Every commit of the tip is pushed.
        case nothingUnpushed
        /// One commit, or the empty tree before anything was pushed, that the others build on.
        case commit(String)
        /// Several pushed commits none of which holds the others.
        case independent
    }

    private static func unpushed(_ tip: String) -> [String] {
        [tip, "--not", "--remotes"]
    }

    private func unpushedStart(of tip: String, in repository: URL) async throws -> UnpushedStart {
        let listed = try await git(["rev-list", "--boundary"] + Self.unpushed(tip) + ["--"], in: repository)
            .stdoutText
        let lines = listed.split(whereSeparator: \.isNewline)
        // `--boundary` marks with `-` the pushed parents the unpushed commits start from.
        let starts = lines.filter { $0.hasPrefix("-") }.map { String($0.dropFirst()) }
        guard lines.count > starts.count else { return .nothingUnpushed }
        // A branch that merged a pushed branch starts from both, and the merged tip holds the older start: one
        // diff from it is what the push adds, without what the merge brought.
        let tips =
            starts.count > 1
            ? try await git(["merge-base", "--independent"] + starts, in: repository).stdoutText
                .split(whereSeparator: \.isNewline).map(String.init)
            : starts
        guard tips.count <= 1 else { return .independent }
        if let first = tips.first { return .commit(first) }
        return .commit(try await emptyTree(in: repository))
    }

    package func upstream(of branch: String, in repository: URL) async throws -> UpstreamRef? {
        let arguments = GitParser.upstreamArguments + ["refs/heads/\(branch)"]
        return GitParser.upstream(try await git(arguments, in: repository).stdoutText)
    }

    package func remotes(in repository: URL) async throws -> [String] {
        GitParser.remotes(try await git(["remote"], in: repository).stdoutText)
    }

    package func pushRemote(of branch: String, in repository: URL) async throws -> String? {
        for key in ["branch.\(branch).pushRemote", "remote.pushDefault"] {
            // `config --get` exits with 1 when the key is not set.
            let value = Self.trimmed(try await git(["config", "--get", key], in: repository, accepting: [0, 1]))
            if !value.isEmpty { return value }
        }
        return nil
    }

    package func pushDefault(in repository: URL) async throws -> String? {
        // `config --get` exits with 1 when the key is not set.
        let value = Self.trimmed(
            try await git(["config", "--get", "push.default"], in: repository, accepting: [0, 1])
        )
        return value.isEmpty ? nil : value
    }

    package func createdFrom(_ branch: String, in repository: URL) async throws -> String? {
        let arguments = ["log", "--walk-reflogs", "--format=%gs", "refs/heads/\(branch)", "--"]
        return GitParser.createdFrom(try await git(arguments, in: repository).stdoutText)
    }
}

// MARK: - Files a workspace copies

extension CLIGitClient {
    package func untrackedPaths(matching patterns: [String], in repository: URL) async throws -> [String] {
        let arguments = ["ls-files", "-z", "--others", "--ignored", "--directory"] + patterns.map { "--exclude=\($0)" }
        return GitParser.paths(try await git(arguments, in: repository, timeout: Self.copyQueryTimeout).stdoutText)
    }

    package func ignoredPaths(_ paths: [String], in repository: URL) async throws -> [String] {
        // Status 1: none of them is ignored.
        let result = try await git(
            ["check-ignore", "-z", "--stdin"],
            in: repository,
            input: Data(paths.map { $0 + "\0" }.joined().utf8),
            timeout: Self.copyQueryTimeout,
            accepting: [0, 1]
        )
        return GitParser.paths(result.stdoutText)
    }

    package func trackedFiles(under paths: [String], in repository: URL) async throws -> [String] {
        // `ls-files` reads no pathspec file: past the command line's paths it runs a batch of them at a time.
        var files: [String] = []
        for start in stride(from: 0, to: paths.count, by: Self.pathsOnCommandLine) {
            let batch = Array(paths[start..<min(start + Self.pathsOnCommandLine, paths.count)])
            let output = try await git(["ls-files", "-z"] + Self.pathspec(batch), in: repository).stdoutText
            files += GitParser.paths(output)
        }
        return files
    }

    /// How long a listing for a workspace's copy may take, as a new workspace waits for it.
    private static let copyQueryTimeout = Duration.seconds(30)
}
