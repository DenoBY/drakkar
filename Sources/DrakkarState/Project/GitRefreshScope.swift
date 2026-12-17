import DrakkarModel
import Foundation

/// What a git refresh reads again.
nonisolated enum GitRefreshScope: Sendable, Hashable {
    /// Everything: the worktree list, links, the main checkout and every copy's counts.
    case full
    /// Only what changes at these paths, as FSEvents reported them, can have moved.
    case paths(Set<String>)

    /// Both scopes in one: any full request makes the whole refresh full.
    func merged(with other: GitRefreshScope) -> GitRefreshScope {
        switch (self, other) {
        case (.paths(let mine), .paths(let theirs)): .paths(mine.union(theirs))
        default: .full
        }
    }
}

/// The part of a project a batch of changed paths touches.
nonisolated struct GitRefreshTargets: Sendable, Hashable {
    /// True when only the whole pass will do: a copy's folder came or went, or a path is unknown.
    var needsFullPass = false
    /// True when the main checkout's status and counts are to be read again.
    var main = false
    /// Normalized paths (``GitRefreshRouter/key(_:)``) of the copies whose counts are to be read again.
    var copies: Set<String> = []
    /// True when a ref moved: a branch, a remote-tracking branch or a tag, which the Git log draws even when
    /// no count above changes, as a push of a branch not checked out.
    var refs = false
}

/// Sends changed paths to the copies they belong to, so a refresh reads only those.
///
/// Changes inside a copy's folder or its gitdir touch that copy; a branch's ref touches the copies on
/// it and those counted against it. A copy's folder coming or going, a moved main branch and `packed-refs`
/// touch the list or every copy: the whole pass runs. Git's records of worktrees (`<common dir>/worktrees`,
/// their `locked`, `gitdir` and marker files) and what comes or goes in a workspaces folder touch nothing
/// here: the host follows them and tells the list's changes (``HostWorkspaceLists``). Other files of the
/// common dir (`HEAD`, `index`, objects) touch the main checkout.
nonisolated struct GitRefreshRouter: Sendable {
    /// A copy of the project: its folder and its gitdir, as keys.
    struct Copy: Sendable, Hashable {
        var folder: String
        var gitdir: String?
        var branch: String?
        /// The branch it is counted against: a child workspace's parent's, an agent's copy's
        /// parent's.
        var base: String?

        init(folder: String, gitdir: String?, branch: String?, base: String? = nil) {
            self.folder = GitRefreshRouter.key(folder)
            self.gitdir = gitdir.map(GitRefreshRouter.key)
            self.branch = branch
            self.base = base
        }
    }

    /// Git's records of a worktree whose change changes the list, which the host reads again.
    private static let recordFiles: Set<String> = ["locked", "gitdir", "drakkar.json"]

    private let mainRoot: String
    private let mainGitdir: String?
    private let commonDir: String?
    private let workspacesFolders: [String]
    private let mainBranch: String?
    /// Longest folder first, so a copy nested in another wins.
    private let copies: [Copy]

    /// Creates a router.
    ///
    /// - Parameters:
    ///   - mainRoot: The main checkout's folder.
    ///   - mainGitdir: Its gitdir when the project is itself a linked worktree, `nil` otherwise.
    ///   - commonDir: The repository's common git directory, `nil` when unknown.
    ///   - workspacesFolders: Folders that hold the project's workspaces.
    ///   - mainBranch: The main checkout's branch.
    ///   - copies: Every copy that is present.
    init(
        mainRoot: String,
        mainGitdir: String?,
        commonDir: String?,
        workspacesFolders: [String],
        mainBranch: String?,
        copies: [Copy]
    ) {
        self.mainRoot = Self.key(mainRoot)
        self.mainGitdir = mainGitdir.map(Self.key)
        self.commonDir = commonDir.map(Self.key)
        self.workspacesFolders = workspacesFolders.map(Self.key)
        self.mainBranch = mainBranch
        self.copies = copies.sorted { $0.folder.count > $1.folder.count }
    }

    /// Returns what the changed `paths` touch.
    func targets(of paths: Set<String>) -> GitRefreshTargets {
        var targets = GitRefreshTargets()
        for path in paths {
            route(Self.key(path), into: &targets)
            if targets.needsFullPass { return targets }
        }
        return targets
    }

    private func route(_ path: String, into targets: inout GitRefreshTargets) {
        if let commonDir, let relative = PathKey.relative(path, to: commonDir) {
            routeGitFile(relative, into: &targets)
        } else if let mainGitdir, PathKey.isWithin(path, mainGitdir) {
            targets.main = true
        } else if let copy = copies.first(where: { PathKey.isWithin(path, $0.folder) }) {
            // The copy's own folder came or went: its row changes, not just its counts.
            if PathKey.isStrictlyInside(path, copy.folder) {
                targets.copies.insert(copy.folder)
            } else {
                targets.needsFullPass = true
            }
        } else if path == mainRoot {
            targets.needsFullPass = true
        } else if workspacesFolders.contains(where: { PathKey.isWithin(path, $0) }) {
            // A workspace that came or went: the host tells.
            return
        } else if PathKey.isWithin(path, mainRoot) {
            targets.main = true
        } else {
            targets.needsFullPass = true
        }
    }

    /// Routes a path inside the common dir, given relative to it.
    private func routeGitFile(_ relative: String, into targets: inout GitRefreshTargets) {
        let parts = relative.split(separator: "/").map(String.init)
        if parts.first == "worktrees" {
            // The records, and the gitdirs of worktrees not listed yet, are the list's: the host tells.
            guard parts.count > 2, !Self.recordFiles.contains(parts[2]), let commonDir else { return }
            let gitdir = Self.key(PathKey.joined(commonDir, "worktrees/" + parts[1]))
            if gitdir == mainGitdir {
                targets.main = true
            } else if let copy = copies.first(where: { $0.gitdir == gitdir }) {
                targets.copies.insert(copy.folder)
            }
            return
        }
        if parts.first == "refs" || parts.starts(with: ["logs", "refs"]) {
            targets.refs = true
        }
        if parts.first == "packed-refs" || parts.first == "packed-refs.lock" {
            targets.needsFullPass = true
            return
        }
        let headsPrefixes = [["refs", "heads"], ["logs", "refs", "heads"]]
        if let prefix = headsPrefixes.first(where: { parts.starts(with: $0) }), parts.count > prefix.count {
            var branch = parts.dropFirst(prefix.count).joined(separator: "/")
            if branch.hasSuffix(".lock") { branch.removeLast(".lock".count) }
            if branch == mainBranch {
                // Main moved: every copy is measured against it.
                targets.needsFullPass = true
                return
            }
            // Copies counted against the branch move too: a child whose parent took it in or was reset.
            let owners = copies.filter { $0.branch == branch || $0.base == branch }
            if !owners.isEmpty {
                targets.copies.formUnion(owners.map(\.folder))
                return
            }
        }
        targets.main = true
    }

    /// The path as a key: without the trailing `/` and the `/private` macOS adds, which FSEvents reports.
    static func key(_ path: String) -> String {
        PathKey.withoutPrivate(PathKey.plain(path))
    }
}
