import DrakkarCore
import Foundation
import os

/// The worktrees of one repository, classified, with what lies inside what.
package struct Inventory: Sendable, Hashable {
    /// Every worktree, the main checkout first; paths have symlinks resolved and end with `/`.
    package var entries: [ClassifiedWorktree]
    /// Paths of the worktrees nested in a worktree, relative to it, keyed by its path.
    ///
    /// Only worktrees that hold others have an entry. Claude Code's copies live in the main checkout
    /// whichever workspace they belong to, so the main checkout's status and file tree exclude them.
    package var nestedByCopy: [URL: [String]]
    /// The gitdir (`.git/worktrees/<id>/`) of each linked worktree, keyed by its path.
    package var gitdirs: [URL: URL]
    /// When each linked worktree was added, by the creation date of its gitdir, keyed by its path.
    package var madeAt: [URL: Date]

    package init(
        entries: [ClassifiedWorktree],
        nestedByCopy: [URL: [String]] = [:],
        gitdirs: [URL: URL] = [:],
        madeAt: [URL: Date] = [:]
    ) {
        self.entries = entries
        self.nestedByCopy = nestedByCopy
        self.gitdirs = gitdirs
        self.madeAt = madeAt
    }
}

/// Lists and classifies the worktrees of a repository.
package protocol WorktreeInventory: Sendable {
    /// Returns the classified worktrees of the repository.
    ///
    /// - Parameters:
    ///   - repository: Any worktree of the repository.
    ///   - legacyFolder: The folder inside the repository that held workspaces before the workspace root.
    ///   - drakkarRoot: The workspace root, `nil` while workspaces live in the repository.
    /// - Returns: The worktrees with their kinds, parents, nesting and gitdirs.
    /// - Throws: `GitError` when git cannot list the worktrees or find the common dir.
    func inventory(of repository: URL, legacyFolder: String, drakkarRoot: URL?) async throws -> Inventory
}

/// `WorktreeInventory` on git, the gitdirs and Claude Code's session registry.
package actor GitWorktreeInventory: WorktreeInventory {
    private static let log = Logger(subsystem: "dev.drakkar", category: "worktree")
    /// The file in a Claude copy's gitdir that keeps the parent learned while Claude ran.
    static let learnedParentFileName = "drakkar-parent.json"
    private static let claudeBaseFileName = "CLAUDE_BASE"

    private let git: any GitClient
    private let claudeHome: ClaudeHome
    private let home: URL
    private let isAlive: @Sendable (Int32) -> Bool

    /// Creates the inventory.
    ///
    /// - Parameters:
    ///   - git: Client for `worktree list` and the common dir.
    ///   - claudeHome: Claude Code's folder, whose session registry tells which workspace a copy is for.
    ///   - home: The user's home folder, for the agents' path rules.
    ///   - isAlive: Whether a process with the pid exists.
    package init(
        git: any GitClient,
        claudeHome: ClaudeHome,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        isAlive: @escaping @Sendable (Int32) -> Bool = ClaudeSessionStore.isProcessAlive
    ) {
        self.git = git
        self.claudeHome = claudeHome
        self.home = home
        self.isAlive = isAlive
    }

    package func inventory(of repository: URL, legacyFolder: String, drakkarRoot: URL?) async throws -> Inventory {
        var listed = try await git.worktrees(in: repository)
        for index in listed.indices {
            listed[index].path = Self.canonical(listed[index].path)
        }
        guard let main = listed.first else {
            return Inventory(entries: [])
        }
        let gitdirs = Self.gitdirs(commonDir: Self.canonical(try await git.commonDir(in: repository)))
        // A worktree in the trash is deleted as far as the user knows: not missing, not someone else's.
        let kept = listed.dropFirst().filter { entry in
            gitdirs[entry.path].map { !WorktreeTrash.isTrashed(gitdir: $0) } ?? true
        }
        listed = [main] + kept
        var facts: [URL: GitdirFacts] = [:]
        var madeAt: [URL: Date] = [:]
        let markerNames = Set(AgentWorktreeConventions.all.flatMap(\.gitdirMarkers))
        for entry in listed.dropFirst() {
            guard let gitdir = gitdirs[entry.path] else {
                continue
            }
            facts[entry.path] = GitdirFacts(
                markerFiles: markerNames.filter { Self.exists(gitdir.appending(path: $0)) },
                marker: WorktreeMarkerStore.read(gitdir: gitdir)
            )
            madeAt[entry.path] = try? gitdir.resourceValues(forKeys: [.creationDateKey]).creationDate
        }
        let context = ClassifierContext(
            mainRoot: main.path,
            legacyFolder: legacyFolder,
            drakkarRoot: drakkarRoot.map(Self.canonical),
            home: Self.canonical(home)
        )
        var entries = WorktreeClassifier.classify(entries: listed, gitdirFacts: facts, context: context)
        resolveClaudeParents(&entries, gitdirs: gitdirs)
        return Inventory(
            entries: entries,
            nestedByCopy: Self.nested(listed.map(\.path)),
            gitdirs: gitdirs,
            madeAt: madeAt
        )
    }

    // MARK: - Claude parents

    /// Puts each Claude copy under the worktree it was made for.
    ///
    /// Claude Code keeps every copy in `<main checkout>/.claude/worktrees`, even when it runs in a
    /// workspace elsewhere, so the containing folder always names the main checkout. Evidence, strongest
    /// first: the working directory of the live Claude process that holds the lock (remembered in the
    /// copy's gitdir for when it exits), the remembered parent, the base commit matching the HEAD of
    /// exactly one workspace. Without any, the copy stays under the main checkout.
    private func resolveClaudeParents(_ entries: inout [ClassifiedWorktree], gitdirs: [URL: URL]) {
        guard let main = entries.first?.worktree.path else {
            return
        }
        for index in entries.indices.dropFirst() {
            guard case .agent(let owner) = entries[index].kind, owner.agent == AgentWorktreeConventions.claude.id,
                entries[index].parent == nil || entries[index].parent == main,
                let gitdir = gitdirs[entries[index].worktree.path]
            else {
                continue
            }
            let candidates = entries.indices.filter { candidate in
                // A copy's own nested worktrees cannot be what it was made from.
                candidate != index
                    && !Self.contains(entries[index].worktree.path, entries[candidate].worktree.path)
            }
            let stored = Self.readLearnedParent(gitdir: gitdir)
            if let live = liveParent(of: entries[index], among: candidates, entries: entries) {
                entries[index].parent = live
                if stored.map(ClaudeHome.realPath) != ClaudeHome.realPath(of: live) {
                    Self.writeLearnedParent(live, gitdir: gitdir)
                }
            } else if let stored,
                let known = candidates.first(where: { Self.samePath(entries[$0].worktree.path, stored) })
            {
                entries[index].parent = entries[known].worktree.path
            } else if let base = Self.claudeBase(gitdir: gitdir) {
                entries[index].parent = Self.parent(byBase: base, among: candidates, entries: entries) ?? main
            } else {
                entries[index].parent = main
            }
        }
    }

    /// Returns the worktree that holds the working directory of the Claude process that locked the copy.
    private func liveParent(of copy: ClassifiedWorktree, among candidates: [Int], entries: [ClassifiedWorktree]) -> URL?
    {
        guard case .claude(_, _, let pid, let start) = copy.lock, let pid = Int32(exactly: pid), isAlive(pid),
            let session = readSession(pid: pid), let cwd = session.cwd
        else {
            return nil
        }
        // A registry file of a reused pid belongs to another process than the lock's holder.
        if let start, let procStart = session.procStart,
            SystemWorktreeOccupancy.normalizedTime(start) != SystemWorktreeOccupancy.normalizedTime(procStart)
        {
            return nil
        }
        let directory = ClaudeHome.realPath(of: URL(filePath: cwd, directoryHint: .isDirectory))
        let holder =
            candidates
            .filter { candidate in
                let folder = ClaudeHome.realPath(of: entries[candidate].worktree.path)
                return directory == folder || directory.hasPrefix(folder + "/")
            }
            .max {
                Self.directoryPath(entries[$0].worktree.path).count
                    < Self.directoryPath(entries[$1].worktree.path).count
            }
        return holder.map { entries[$0].worktree.path }
    }

    /// The fields Drakkar needs from Claude Code's `sessions/<pid>.json`.
    private struct SessionRegistryFile: Decodable {
        var cwd: String?
        var procStart: String?
    }

    private func readSession(pid: Int32) -> SessionRegistryFile? {
        let file = claudeHome.sessions.appending(path: "\(pid).json")
        guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else {
            return nil
        }
        // A file being rewritten reads again on the next scan; it must not fail the list.
        return try? JSONDecoder().decode(SessionRegistryFile.self, from: data)
    }

    /// Returns the one workspace whose HEAD is the copy's base, unless the main checkout is there too.
    private static func parent(byBase base: String, among candidates: [Int], entries: [ClassifiedWorktree]) -> URL? {
        if entries.first?.worktree.head == base {
            return nil
        }
        let matches = candidates.filter { candidate in
            if case .agent = entries[candidate].kind {
                // Sibling copies start at the same commit; they are not where a copy is made from.
                return false
            }
            return candidate != 0 && entries[candidate].worktree.head == base
        }
        return matches.count == 1 ? entries[matches[0]].worktree.path : nil
    }

    private static func claudeBase(gitdir: URL) -> String? {
        let file = gitdir.appending(path: claudeBaseFileName)
        guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else {
            return nil
        }
        let base = data.lossyUTF8.trimmingCharacters(in: .whitespacesAndNewlines)
        return base.isEmpty ? nil : base
    }

    /// What `drakkar-parent.json` holds.
    private struct LearnedParent: Codable {
        var parent: String
        var learnedAt: Date
    }

    private static func readLearnedParent(gitdir: URL) -> URL? {
        let file = gitdir.appending(path: learnedParentFileName)
        guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let learned = try? decoder.decode(LearnedParent.self, from: data) else {
            log.error("Ignoring an unreadable learned parent at \(file.path(percentEncoded: false), privacy: .private)")
            return nil
        }
        return URL(filePath: learned.parent, directoryHint: .isDirectory)
    }

    private static func writeLearnedParent(_ parent: URL, gitdir: URL) {
        let file = gitdir.appending(path: learnedParentFileName)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            let learned = LearnedParent(parent: parent.path(percentEncoded: false), learnedAt: Date())
            try encoder.encode(learned).write(to: file, options: .atomic)
        } catch {
            // Only the memory is lost: the next scan while Claude runs learns the parent again.
            log.error("Cannot remember the parent of a Claude copy: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Paths

    /// Maps each linked worktree's path to its gitdir, from the `gitdir` files under `<common dir>/worktrees`.
    ///
    /// Read from the common dir rather than from each worktree's `.git` file, so a worktree whose folder
    /// is gone still has its gitdir.
    static func gitdirs(commonDir: URL) -> [URL: URL] {
        let folder = commonDir.appending(path: "worktrees", directoryHint: .isDirectory)
        let ids: [URL]
        do {
            ids = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        } catch {
            // The folder appears with the first linked worktree.
            return [:]
        }
        var gitdirs: [URL: URL] = [:]
        for gitdir in ids {
            let gitdir = URL(filePath: gitdir.path(percentEncoded: false), directoryHint: .isDirectory)
            guard let dotGit = WorktreeAdmin.worktreeDotGit(gitdir: gitdir) else {
                continue
            }
            gitdirs[canonical(dotGit.deletingLastPathComponent())] = gitdir
        }
        return gitdirs
    }

    /// Returns the relative paths of the worktrees inside each worktree that holds any.
    static func nested(_ paths: [URL]) -> [URL: [String]] {
        var nested: [URL: [String]] = [:]
        for outer in paths {
            let prefix = directoryPath(outer)
            let inside = paths.compactMap { inner -> String? in
                let path = directoryPath(inner)
                guard path != prefix, path.hasPrefix(prefix) else {
                    return nil
                }
                return String(path.dropFirst(prefix.count).dropLast())
            }
            if !inside.isEmpty {
                nested[outer] = inside.sorted()
            }
        }
        return nested
    }

    /// Returns the path with symlinks resolved, as a folder URL ending with `/`.
    ///
    /// `resolvingSymlinksInPath()` drops git's `/private` of `/private/var/…` only from paths that exist;
    /// a worktree whose folder is gone resolves through the nearest folder above it that exists, so it
    /// still lies inside its parent's path.
    static func canonical(_ url: URL) -> URL {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        let parent = (trimmed as NSString).deletingLastPathComponent
        guard !FileManager.default.fileExists(atPath: trimmed), !parent.isEmpty, parent != trimmed else {
            return URL(filePath: url.resolvingSymlinksInPath().path(percentEncoded: false), directoryHint: .isDirectory)
        }
        return canonical(URL(filePath: parent, directoryHint: .isDirectory))
            .appending(path: (trimmed as NSString).lastPathComponent, directoryHint: .isDirectory)
    }

    private static func directoryPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        return path.hasSuffix("/") ? path : path + "/"
    }

    /// Returns whether `inner` is `outer` or lies inside it.
    private static func contains(_ outer: URL, _ inner: URL) -> Bool {
        directoryPath(inner).hasPrefix(directoryPath(outer))
    }

    private static func samePath(_ lhs: URL, _ rhs: URL) -> Bool {
        ClaudeHome.realPath(of: lhs) == ClaudeHome.realPath(of: rhs)
    }

    private static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }
}
