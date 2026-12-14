import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Ignore files: which rule ignores a path, and a line that ignores one more.
extension CLIGitClient {
    package func ignoreRule(of path: String, in repository: URL) async throws -> IgnoreRule? {
        // `check-ignore` takes no `:(literal)` pathspec: the path goes on stdin. Status 1: nothing ignores it.
        let result = try await git(
            ["check-ignore", "-v", "-z", "--stdin"],
            in: repository,
            input: Data((path + "\0").utf8),
            accepting: [0, 1]
        )
        guard var rule = GitParser.ignoreRules(result.stdoutText).values.first else { return nil }
        // git names the `info/exclude` a worktree shares by its absolute path.
        if rule.source.hasPrefix("/") {
            let source = DiskFiles.realPath(rule.source)
            let exclude = try await commonDir(in: repository).appending(path: "info/exclude")
            let root = DiskFiles.realPath(repository.path(percentEncoded: false)) + "/"
            if source == DiskFiles.realPath(exclude.path(percentEncoded: false)) {
                rule.source = IgnoreFile.exclude.name
            } else if source.hasPrefix(root) {
                rule.source = String(source.dropFirst(root.count))
            }
        }
        return rule
    }

    package func ignore(_ path: String, isFolder: Bool, in file: IgnoreFile, repository: URL) async throws
        -> IgnoreOutcome
    {
        guard Self.isInside(path) else {
            return .failed(file: repository, reason: "\(path) is not a path inside the repository")
        }
        guard let line = IgnoreLine.exact(path, isFolder: isFolder) else {
            return .failed(file: repository, reason: "a name with a line break cannot be written to an ignore file")
        }
        if let refusal = try await refusal(of: path, isFolder: isFolder, repository: repository) { return refusal }
        let target: InfoExclude.IgnoreTarget
        let named: URL
        switch file {
        case .gitignore:
            target = .gitignore(repository: repository)
            named = repository.appending(path: ".gitignore", directoryHint: .notDirectory)
        case .exclude:
            let commonDir = try await commonDir(in: repository)
            target = .exclude(commonDir: commonDir)
            named = commonDir.appending(path: "info/exclude", directoryHint: .notDirectory)
        }
        let written: Bool
        do {
            written = try await InfoExclude.append(line, to: target)
        } catch {
            switch error {
            case .readFailed(_, let reason), .writeFailed(_, let reason): return .failed(file: named, reason: reason)
            case .configExists, .changedMeanwhile: return .failed(file: named, reason: "it changed meanwhile")
            }
        }
        // A line naming the same entry stopped the write: `/x/` is there for a file `x`, which it does not match.
        let ignores = written ? true : try await ignoreRule(of: path, in: repository) != nil
        guard ignores else {
            return .failed(file: named, reason: "a line for it is there already, yet git does not ignore it")
        }
        return .added(line: line, file: named)
    }

    /// Why `path` is not to be ignored: git tracks it (a folder: all of it) or ignores it already; `nil` when it may.
    private func refusal(of path: String, isFolder: Bool, repository: URL) async throws -> IgnoreOutcome? {
        if isFolder {
            if let rule = try await ignoreRule(of: path, in: repository) { return .ignored(rule) }
            return try await tracksEverything(in: path, repository: repository) ? .tracked : nil
        }
        if try await !trackedFiles(under: [path], in: repository).isEmpty { return .tracked }
        return try await ignoreRule(of: path, in: repository).map(IgnoreOutcome.ignored)
    }

    /// Whether `path` names something inside the repository by its path from the root: not empty, not absolute,
    /// without `.` or `..` steps and empty ones.
    static func isInside(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/") else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".."
        }
    }

    /// Whether git tracks files in `folder` and finds none new there.
    private func tracksEverything(in folder: String, repository: URL) async throws -> Bool {
        guard try await !trackedFiles(under: [folder], in: repository).isEmpty else { return false }
        let new = try await git(
            ["ls-files", "-z", "--others", "--exclude-standard"] + Self.pathspec([folder]),
            in: repository
        )
        return GitParser.paths(new.stdoutText).isEmpty
    }
}
