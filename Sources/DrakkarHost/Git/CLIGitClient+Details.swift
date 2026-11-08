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
