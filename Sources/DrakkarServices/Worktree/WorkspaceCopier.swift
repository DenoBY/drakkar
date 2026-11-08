import DrakkarModel
import Foundation

/// Copies the untracked files a project names into a new workspace, cloning them on APFS.
struct WorkspaceCopier: Sendable {
    /// What a copy did.
    struct Result: Sendable, Hashable {
        var copied = CopyProgress()
        var failures: [FailedCopy] = []
    }

    let runner: any ProcessRunner
    /// The agents whose files no sync carries.
    let agents: AgentRegistry

    /// The reason given for a folder skipped because it is a repository or a worktree of its own.
    static let nestedRepositoryReason = "a git repository or worktree of its own; not copied"

    /// Copies the untracked files of the main checkout that match `patterns` into `workspace`.
    ///
    /// Git matches the patterns (gitignore syntax, `!` negations included) and names a wholly
    /// matched folder once, so `node_modules/` is one clone call, not a listing of every file.
    /// A folder holding a `.git` entry (a nested repository, an agent's worktree) is never copied,
    /// even inside a matched folder such as `.claude/`: it is listed in the failures with
    /// ``nestedRepositoryReason``. A path the workspace already has, or has under a link (such as an agent
    /// copy's link to its parent's `.claude`), is left alone. What the synced roots bring
    /// (``withoutSynced(_:roots:in:)``) is left to them. Of a line in `marked` only what git ignores is
    /// copied (``withoutMarked(_:marked:in:)``).
    ///
    /// - Parameters:
    ///   - patterns: Patterns relative to the project root.
    ///   - project: Root of the main checkout.
    ///   - workspace: The new worktree.
    ///   - synced: The roots synced into it (``WorkspaceCopyList/syncedRoots``), normalized.
    ///   - marked: Lines of `patterns` an agent saved that wait for the user's Allow while git sees their files
    ///     (``ProjectWorkspaceSettings/markedCopyLines(_:)``).
    ///   - progress: Called at most every 100 ms and once at the end.
    /// - Returns: What was copied and what failed; cancellation stops the copy early.
    @concurrent
    func copy(
        _ patterns: [String],
        from project: URL,
        to workspace: URL,
        synced: [String] = [],
        marked: [String] = [],
        progress: (@Sendable (CopyProgress) -> Void)?
    ) async -> Result {
        guard !patterns.isEmpty else {
            return Result()
        }
        var paths: [String]
        do {
            paths = try await matchingUntracked(patterns, in: project)
            paths = try await withoutMarked(paths, marked: marked.filter(patterns.contains), in: project)
        } catch {
            let reason = (error as? WorktreeError).map(String.init(describing:)) ?? error.localizedDescription
            return Result(failures: [FailedCopy(path: patterns.joined(separator: ", "), reason: reason)])
        }
        let kept = await withoutSynced(paths, roots: synced, in: project)
        return await copy(paths: kept, from: project, to: workspace, progress: progress)
    }

    /// Copies `paths` of `project` into `workspace` as they are, as ``copy(_:from:to:synced:progress:)`` copies
    /// what its patterns match: a path the workspace has, or has under a link, is left alone, and a folder that
    /// is a repository of its own is not copied.
    ///
    /// - Parameters:
    ///   - paths: Paths relative to `project`; a folder may end with `/`.
    ///   - project: The folder they are copied from.
    ///   - workspace: The folder they are copied into.
    ///   - progress: Called at most every 100 ms and once at the end.
    /// - Returns: What was copied and what failed; cancellation stops the copy early.
    @concurrent
    func copy(
        paths: [String],
        from project: URL,
        to workspace: URL,
        progress: (@Sendable (CopyProgress) -> Void)?
    ) async -> Result {
        let tally = CopyTally(root: project, report: progress)
        for path in paths {
            if Task.isCancelled {
                break
            }
            Self.copy(path, from: project, to: workspace, tally: tally)
        }
        progress?(tally.progress)
        return Result(copied: tally.progress, failures: tally.failures)
    }

    /// Lists untracked paths matching `patterns`; a folder ends with `/` when matched as a whole.
    func matchingUntracked(_ patterns: [String], in project: URL) async throws -> [String] {
        let arguments = ["--others", "--ignored", "--directory"] + patterns.map { "--exclude=\($0)" }
        return Self.wholeEntries(try await listFiles(arguments, in: project))
    }

    /// Runs `git ls-files -z` with `arguments` in `project`.
    ///
    /// - Returns: The paths it printed.
    func listFiles(_ arguments: [String], in project: URL) async throws -> [String] {
        let result = try await runner.run(
            ProcessRequest(
                executable: "git",
                arguments: GitOptions.config + ["ls-files", "-z"] + arguments,
                currentDirectory: project,
                environment: ["GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"],
                timeout: .seconds(30)
            )
        )
        guard result.succeeded else {
            throw WorktreeError.git(
                .commandFailed(command: "ls-files", status: result.status, message: result.stderrText)
            )
        }
        return GitParser.paths(result.stdoutText)
    }

    /// Leaves out the files of the `marked` lines git sees.
    ///
    /// An agent saved those lines, and until the user's Allow keeps the files out of git on this Mac, an agent in the workspace could commit them. What git
    /// ignores of them is copied; a line git sees nothing of now, such as one whose file went into
    /// `.gitignore`, is copied whole. A file inside a folder another line copies whole comes with that folder.
    ///
    /// - Parameters:
    ///   - paths: The untracked paths the whole list matches (``matchingUntracked(_:in:)``).
    ///   - marked: The marked lines of the list.
    ///   - project: The checkout copied from, whose git tells what it sees.
    /// - Returns: The paths to copy, in order.
    /// - Throws: `WorktreeError.git` when git cannot tell what it sees: nothing is copied then.
    private func withoutMarked(_ paths: [String], marked: [String], in project: URL) async throws -> [String] {
        guard !marked.isEmpty, !paths.isEmpty else { return paths }
        let waiting = try await visibleUntracked(marked, among: paths, in: project).values.joined()
        let files = Set(waiting)
        let folders = files.filter { $0.hasSuffix("/") }
        return paths.filter { path in !files.contains(path) && !folders.contains { path.hasPrefix($0) } }
    }

    /// Returns the paths of `matches` each of `lines` brings that git does not ignore, by the line as given.
    ///
    /// A line's paths are those it matches that `matches` copies too (``shared(_:with:)``), so a `!` line of
    /// the list keeps its paths out of the others'. `!` lines have none.
    ///
    /// - Parameters:
    ///   - lines: Copied lines of the list, in gitignore syntax.
    ///   - matches: What the whole list matches (``matchingUntracked(_:in:)``).
    ///   - project: The checkout whose git is asked.
    /// - Returns: The sorted paths of each line that has any.
    /// - Throws: `WorktreeError.git` when git cannot tell.
    func visibleUntracked(_ lines: [String], among matches: [String], in project: URL) async throws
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
    ///
    /// One list may name a folder whole where the other names files in it: beside `notes/`, the line
    /// `notes/a.md` alone finds `notes/a.md` while the whole list finds `notes/`.
    static func shared(_ own: [String], with all: [String]) -> [String] {
        let allSet = Set(all)
        let allFolders = all.filter { $0.hasSuffix("/") }
        let ownFolders = own.filter { $0.hasSuffix("/") }
        var shared = Set(own.filter { path in allSet.contains(path) || allFolders.contains { path.hasPrefix($0) } })
        shared.formUnion(all.filter { path in ownFolders.contains { path != $0 && path.hasPrefix($0) } })
        return shared.sorted()
    }

    /// Leaves out the paths inside a synced root git ignores: ``AgentFileCopies`` gives a workspace its
    /// own copy of those, and brings its edits back on merge, which a copy made here would not; an agent
    /// copy links to its parent's (``AgentFileLinks``).
    ///
    /// The paths a sync never carries (``AgentFileSet/neverCarried``), such as `.claude/settings.local.json`,
    /// stay, and a folder left out whole still brings those inside it: they are a workspace's own and only
    /// this copy makes them. In an agent copy their path goes through the link, so the copy skips them and
    /// the copy reads the parent's. When git cannot tell what it ignores, every path stays.
    ///
    /// - Parameters:
    ///   - paths: Untracked paths of the main checkout; a folder ends with `/`.
    ///   - roots: The synced roots, normalized.
    ///   - project: Root of the main checkout.
    /// - Returns: The paths to copy, in order.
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

    /// Returns the paths of `paths` git ignores in `project`, one `check-ignore` for all.
    func ignored(_ paths: [String], in project: URL) async throws -> Set<String> {
        let result = try await runner.run(
            ProcessRequest(
                executable: "git",
                arguments: GitOptions.config + ["check-ignore", "-z", "--stdin"],
                currentDirectory: project,
                environment: ["GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"],
                input: Data(paths.map { $0 + "\0" }.joined().utf8),
                timeout: .seconds(30)
            )
        )
        // Status 1: none of them is ignored.
        guard result.succeeded || result.status == 1 else {
            throw WorktreeError.git(
                .commandFailed(command: "check-ignore", status: result.status, message: result.stderrText)
            )
        }
        return Set(GitParser.paths(result.stdoutText))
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

    private static func copy(_ path: String, from project: URL, to workspace: URL, tally: CopyTally) {
        let relative = path.hasSuffix("/") ? String(path.dropLast()) : path
        let source = project.appending(path: relative).path(percentEncoded: false)
        let destination = workspace.appending(path: relative)
        // A tracked file is already checked out; the copy must not overwrite it. Nor write through a
        // link, such as one to the main checkout's `.claude/skills`: that would change files outside the copy.
        var existing = stat()
        guard lstat(destination.path(percentEncoded: false), &existing) != 0,
            !passesThroughLink(relative, in: workspace)
        else {
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            tally.fail(relative, reason: error.localizedDescription)
            return
        }
        var info = stat()
        guard lstat(source, &info) == 0 else {
            tally.fail(relative, reason: String(cString: strerror(errno)))
            return
        }
        let isFolder = (info.st_mode & S_IFMT) == S_IFDIR
        if isFolder, NestedRepositories.holdsRepository(atPath: source) {
            tally.fail(relative, reason: nestedRepositoryReason)
            return
        }
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        // COPYFILE_CLONE falls back to a plain copy off APFS; in a folder it clones file by file.
        var flags = copyfile_flags_t(COPYFILE_CLONE)
        if isFolder {
            flags |= copyfile_flags_t(COPYFILE_RECURSIVE)
            copyfile_state_set(
                state,
                UInt32(COPYFILE_STATE_STATUS_CB),
                unsafeBitCast(copyStatus, to: UnsafeRawPointer.self)
            )
        }
        let failuresBefore = tally.failures.count
        let (status, failure) = withExtendedLifetime(tally) {
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(tally).toOpaque())
            let status = copyfile(source, destination.path(percentEncoded: false), state, flags)
            return (status, errno)
        }
        // `copyfile` makes a skipped folder before it asks; an empty one is all that is left of it.
        for skipped in tally.takeSkippedFolders() where skipped.hasPrefix(source + "/") {
            rmdir(destination.path(percentEncoded: false) + skipped.dropFirst(source.count))
        }
        if status != 0 {
            // The callback has named the files that failed inside a folder already.
            if !Task.isCancelled, tally.failures.count == failuresBefore {
                tally.fail(relative, reason: String(cString: strerror(failure)))
            }
        } else if !isFolder {
            tally.add(bytes: Int64(info.st_size))
        }
    }
}

/// Counts what a copy did; `copyfile` hands it to `copyStatus` as the context.
///
/// Only touched synchronously by the one copy that owns it.
private final class CopyTally {
    /// The shortest pause between two progress reports.
    private static let reportInterval: Duration = .milliseconds(100)

    private(set) var progress = CopyProgress()
    private(set) var failures: [FailedCopy] = []
    /// Absolute paths of the folders the callback skipped as repositories, since the last take.
    private var skippedFolders: [String] = []
    private let rootPath: String
    private let report: (@Sendable (CopyProgress) -> Void)?
    private var lastReport = ContinuousClock.now

    init(root: URL, report: (@Sendable (CopyProgress) -> Void)?) {
        var path = root.path(percentEncoded: false)
        if !path.hasSuffix("/") {
            path += "/"
        }
        rootPath = path
        self.report = report
    }

    func add(bytes: Int64) {
        progress.files += 1
        progress.bytes += bytes
        let now = ContinuousClock.now
        if let report, now - lastReport >= Self.reportInterval {
            lastReport = now
            report(progress)
        }
    }

    /// Records a folder skipped as a repository: a failure, and an empty folder to remove afterwards.
    func skipRepository(_ path: String) {
        skippedFolders.append(path)
        fail(path, reason: WorkspaceCopier.nestedRepositoryReason)
    }

    func takeSkippedFolders() -> [String] {
        defer { skippedFolders = [] }
        return skippedFolders
    }

    /// Records a failure; an absolute path inside the project becomes relative to it.
    func fail(_ path: String, reason: String) {
        let relative = path.hasPrefix(rootPath) ? String(path.dropFirst(rootPath.count)) : path
        failures.append(FailedCopy(path: relative, reason: reason))
    }
}

/// `copyfile` status callback of a folder copy: counts finished files, records failed ones and
/// stops when the task is cancelled.
private let copyStatus: copyfile_callback_t = { what, stage, _, source, _, context in
    guard let context else {
        return COPYFILE_CONTINUE
    }
    let tally = Unmanaged<CopyTally>.fromOpaque(context).takeUnretainedValue()
    if Task.isCancelled {
        return COPYFILE_QUIT
    }
    switch (what, stage) {
    case (COPYFILE_RECURSE_DIR, COPYFILE_START):
        // An agent's worktree under a copied `.claude/` would be a second checkout sharing the git data.
        if let source, NestedRepositories.holdsRepository(atPath: String(cString: source)) {
            tally.skipRepository(String(cString: source))
            return COPYFILE_SKIP
        }
    case (COPYFILE_RECURSE_FILE, COPYFILE_FINISH):
        var info = stat()
        let size = source.map { lstat($0, &info) == 0 ? Int64(info.st_size) : 0 } ?? 0
        tally.add(bytes: size)
    case (_, COPYFILE_ERR), (COPYFILE_RECURSE_ERROR, _):
        let path = source.map { String(cString: $0) } ?? ""
        tally.fail(path, reason: String(cString: strerror(errno)))
        // One unreadable file must not cost the rest of the folder.
        return COPYFILE_SKIP
    default:
        break
    }
    return COPYFILE_CONTINUE
}
