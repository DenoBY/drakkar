import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// Copies the untracked files a project names into a new workspace on the host's disk, by the platform's copy:
/// clones where the disk can make them.
struct WorkspaceFileCopier: Sendable {
    /// What a copy did.
    struct Result: Sendable, Hashable {
        var copied = CopyProgress()
        var failures: [FailedCopy] = []
    }

    /// The machine's git, which tells what it tracks and ignores.
    let git: any GitClient
    /// The agents whose files no sync carries.
    let agents: AgentRegistry
    /// Makes the copies.
    let platform: any HostPlatform

    /// The reason given for a folder skipped because it is a repository or a worktree of its own.
    static let nestedRepositoryReason = "a git repository or worktree of its own; not copied"

    /// True when the folder at `path` has a `.git` file, folder or link: a checkout of its own.
    static func holdsRepository(atPath path: String) -> Bool {
        var info = stat()
        let folder = path.hasSuffix("/") ? String(path.dropLast()) : path
        return lstat(folder + "/.git", &info) == 0
    }

    /// Copies the untracked files of the main checkout that match `patterns` into `workspace`.
    ///
    /// Git matches the patterns (gitignore syntax, `!` negations included) and names a wholly
    /// matched folder once, so `node_modules/` is one clone call, not a listing of every file.
    /// A folder holding a `.git` entry (a nested repository, an agent's worktree) is never copied,
    /// even inside a matched folder such as `.claude/`: it is listed in the failures with
    /// ``nestedRepositoryReason``. A path the workspace already has, or has under a link, is left alone. What the
    /// synced roots bring is left to them. Of a line in `marked` only what git ignores is copied.
    ///
    /// - Parameters:
    ///   - patterns: Patterns relative to the project root.
    ///   - project: Root of the main checkout.
    ///   - workspace: The new worktree.
    ///   - synced: The roots synced into it (``WorkspaceCopyList/syncedRoots``), normalized.
    ///   - marked: Lines of `patterns` an agent saved that wait for the user's Allow while git sees their files
    ///     (``ProjectWorkspaceSettings/markedCopyLines(_:)``).
    ///   - progress: Called at most every 100 ms and once at the end.
    /// - Returns: What was copied and what failed.
    func copy(
        _ patterns: [String],
        from project: URL,
        to workspace: URL,
        synced: [String] = [],
        marked: [String] = [],
        progress: (@Sendable (CopyProgress) -> Void)?
    ) async -> Result {
        guard !patterns.isEmpty else { return Result() }
        var paths: [String]
        do {
            paths = try await matchingUntracked(patterns, in: project)
            paths = try await withoutMarked(paths, marked: marked.filter(patterns.contains), in: project)
        } catch {
            let reason = (error as? WorktreeError).map(String.init(describing:)) ?? String(describing: error)
            return Result(failures: [FailedCopy(path: patterns.joined(separator: ", "), reason: reason)])
        }
        let kept = await withoutSynced(paths, roots: synced, in: project)
        return await copy(paths: kept, from: project, to: workspace, progress: progress)
    }

    /// Copies `paths` of `project` into `workspace` as they are, as ``copy(_:from:to:synced:marked:progress:)``
    /// copies what its patterns match.
    ///
    /// - Parameters:
    ///   - paths: Paths relative to `project`; a folder may end with `/`.
    ///   - project: The folder they are copied from.
    ///   - workspace: The folder they are copied into.
    ///   - progress: Called at most every 100 ms and once at the end.
    /// - Returns: What was copied and what failed; cancellation stops the copy after the file it is on.
    @concurrent
    func copy(
        paths: [String],
        from project: URL,
        to workspace: URL,
        progress: (@Sendable (CopyProgress) -> Void)?
    ) async -> Result {
        var tally = CopyTally(root: project, report: progress)
        for path in paths {
            if Task.isCancelled { break }
            Self.copy(path, from: project, to: workspace, tally: &tally, platform: platform)
        }
        progress?(tally.progress)
        return Result(copied: tally.progress, failures: tally.failures)
    }

    /// Lists untracked paths matching `patterns`; a folder ends with `/` when matched as a whole.
    func matchingUntracked(_ patterns: [String], in project: URL) async throws -> [String] {
        let paths = try await gitCall { try await git.untrackedPaths(matching: patterns, in: project) }
        return Self.wholeEntries(paths)
    }

    /// Returns the paths of `paths` git ignores in `project`, one `check-ignore` for all.
    func ignored(_ paths: [String], in project: URL) async throws -> Set<String> {
        Set(try await gitCall { try await git.ignoredPaths(paths, in: project) })
    }

    /// Runs a call of the machine's git, its failure as a ``WorktreeError``.
    private func gitCall<Value>(_ call: () async throws -> Value) async throws -> Value {
        do {
            return try await call()
        } catch let error as GitError {
            throw WorktreeError.git(error)
        }
    }

    /// Leaves out the files of the `marked` lines git sees.
    ///
    /// Until the user's Allow keeps them out of git, an agent in the workspace could commit them. What git ignores of them is copied; a line git sees nothing of now is
    /// copied whole.
    private func withoutMarked(_ paths: [String], marked: [String], in project: URL) async throws -> [String] {
        guard !marked.isEmpty, !paths.isEmpty else { return paths }
        let waiting = try await visibleUntracked(marked, among: paths, in: project).values.joined()
        let files = Set(waiting)
        let folders = files.filter { $0.hasSuffix("/") }
        return paths.filter { path in !files.contains(path) && !folders.contains { path.hasPrefix($0) } }
    }

    /// Returns the paths of `matches` each of `lines` brings that git does not ignore, by the line as given.
    private func visibleUntracked(_ lines: [String], among matches: [String], in project: URL) async throws
        -> [String: [String]]
    {
        var found: [String: [String]] = [:]
        for line in Set(lines) where !line.isEmpty && !line.hasPrefix("!") {
            let paths = Self.shared(try await matchingUntracked([line], in: project), with: matches)
            if !paths.isEmpty { found[line] = paths }
        }
        let candidates = Set(found.values.joined())
        guard !candidates.isEmpty else { return [:] }
        let ignored = try await ignored(candidates.sorted(), in: project)
        return found.compactMapValues { paths in
            let visible = paths.filter { !ignored.contains($0) }
            return visible.isEmpty ? nil : visible
        }
    }

    /// The paths of one line's matches `own` that the whole list's matches `all` copy: those `all` names or
    /// holds a folder of, and those of `all` inside a folder `own` names whole.
    static func shared(_ own: [String], with all: [String]) -> [String] {
        let allSet = Set(all)
        let allFolders = all.filter { $0.hasSuffix("/") }
        let ownFolders = own.filter { $0.hasSuffix("/") }
        var shared = Set(own.filter { path in allSet.contains(path) || allFolders.contains { path.hasPrefix($0) } })
        shared.formUnion(all.filter { path in ownFolders.contains { path != $0 && path.hasPrefix($0) } })
        return shared.sorted()
    }

    /// Leaves out the paths inside a synced root git ignores.
    ///
    /// ``AgentFileCopies`` gives a workspace its own copy of those. The paths a sync never carries, such as `.claude/settings.local.json`, stay, and a folder left out
    /// whole still brings those inside it. When git cannot tell what it ignores, every path stays.
    private func withoutSynced(_ paths: [String], roots: [String], in project: URL) async -> [String] {
        let neverCarried = agents.fileSets.flatMap(\.neverCarried)
        let owners = paths.map { path -> String? in
            guard !neverCarried.contains(where: { WorkspaceCopyList.path(path, isIn: $0) }) else { return nil }
            return roots.first { WorkspaceCopyList.path(path, isIn: $0) }
        }
        let owning = Set(owners.compactMap(\.self))
        guard !owning.isEmpty, let ignored = try? await ignored(owning.sorted(), in: project) else {
            return paths
        }
        var kept: [String] = []
        for (path, owner) in zip(paths, owners) {
            guard let owner, ignored.contains(owner) else {
                kept.append(path)
                continue
            }
            guard path.hasSuffix("/") else { continue }
            kept += neverCarried.filter { inside in
                var info = stat()
                return inside.hasPrefix(path)
                    && lstat(project.appending(path: inside).path(percentEncoded: false), &info) == 0
            }
        }
        return kept
    }

    /// Drops the folders git lists only because a matched file lies inside them.
    static func wholeEntries(_ paths: [String]) -> [String] {
        let sorted = paths.sorted()
        return sorted.enumerated().compactMap { index, path in
            guard path.hasSuffix("/"), index + 1 < sorted.count, sorted[index + 1].hasPrefix(path) else {
                return path
            }
            return nil
        }
    }

    /// True when a folder between `workspace` and `relative` is a link.
    static func passesThroughLink(_ relative: String, in workspace: URL) -> Bool {
        var folder = workspace
        for component in relative.split(separator: "/").dropLast() {
            // Without a trailing `/`, which would make lstat follow the link.
            folder.append(path: String(component), directoryHint: .notDirectory)
            var info = stat()
            guard lstat(folder.path(percentEncoded: false), &info) == 0 else { return false }
            if (info.st_mode & S_IFMT) == S_IFLNK { return true }
        }
        return false
    }

    private static func copy(
        _ path: String,
        from project: URL,
        to workspace: URL,
        tally: inout CopyTally,
        platform: any HostPlatform
    ) {
        let relative = path.hasSuffix("/") ? String(path.dropLast()) : path
        let source = project.appending(path: relative).path(percentEncoded: false)
        let destination = workspace.appending(path: relative)
        // A tracked file is already checked out; the copy must not overwrite it. Nor write through a
        // link, such as one to the main checkout's `.claude/skills`: that would change files outside the copy.
        var existing = stat()
        guard lstat(destination.path(percentEncoded: false), &existing) != 0,
            !passesThroughLink(relative, in: workspace)
        else { return }
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            tally.fail(relative, reason: FileFailure.text(of: error))
            return
        }
        var info = stat()
        guard lstat(source, &info) == 0 else {
            tally.fail(relative, reason: FileFailure.text(errno: errno))
            return
        }
        if (info.st_mode & S_IFMT) == S_IFDIR, holdsRepository(atPath: source) {
            tally.fail(relative, reason: nestedRepositoryReason)
            return
        }
        let failuresBefore = tally.failures.count
        let failure = platform.copy(source, to: destination.path(percentEncoded: false)) { event in
            if Task.isCancelled { return .stop }
            switch event {
            case .folder(let folder):
                // An agent's worktree under a copied `.claude/` would be a second checkout sharing the git data.
                guard folder != source, holdsRepository(atPath: folder) else { return .proceed }
                tally.fail(folder, reason: nestedRepositoryReason)
                return .skip
            case .copied(_, let bytes):
                tally.add(bytes: bytes)
                return .proceed
            case .failed(let file, let error):
                // One unreadable file must not cost the rest of the folder.
                tally.fail(file, reason: FileFailure.text(errno: error))
                return .skip
            }
        }
        // The events have named the files that failed inside a folder already; a cancelled copy failed nothing.
        if let failure, !Task.isCancelled, tally.failures.count == failuresBefore {
            tally.fail(relative, reason: FileFailure.text(errno: failure))
        }
    }
}

/// Counts what a copy did.
private struct CopyTally {
    /// The shortest pause between two progress reports.
    private static let reportInterval: Duration = .milliseconds(100)

    private(set) var progress = CopyProgress()
    private(set) var failures: [FailedCopy] = []
    private let rootPath: String
    private let report: (@Sendable (CopyProgress) -> Void)?
    private var lastReport = ContinuousClock.now

    init(root: URL, report: (@Sendable (CopyProgress) -> Void)?) {
        var path = root.path(percentEncoded: false)
        if !path.hasSuffix("/") { path += "/" }
        rootPath = path
        self.report = report
    }

    mutating func add(bytes: Int64) {
        progress.files += 1
        progress.bytes += bytes
        let now = ContinuousClock.now
        if let report, now - lastReport >= Self.reportInterval {
            lastReport = now
            report(progress)
        }
    }

    /// Records a failure; an absolute path inside the project becomes relative to it.
    mutating func fail(_ path: String, reason: String) {
        let relative = path.hasPrefix(rootPath) ? String(path.dropFirst(rootPath.count)) : path
        failures.append(FailedCopy(path: relative, reason: reason))
    }
}
