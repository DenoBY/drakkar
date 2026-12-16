import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// ``WorktreeInventory`` of the host's repositories: git's list, the gitdirs and the agents' probes of their copies.
package struct DiskWorktreeInventory: WorktreeInventory {
    /// The file in an agent copy's gitdir that keeps the parent learned while the agent ran.
    static let learnedParentFileName = "drakkar-parent.json"

    private let git: any GitClient
    private let agents: AgentRegistry
    private let probes: [AgentKind: any AgentCopyProbe]
    private let home: URL
    private let creationDate: @Sendable (String) -> Date?
    private let log: DrakkarLog

    /// Creates the inventory.
    ///
    /// - Parameters:
    ///   - git: Client for `worktree list` and the common dir.
    ///   - agents: The agents whose conventions and locks tell their copies.
    ///   - probes: Each agent's probe, which tells which workspace a copy of its own is for.
    ///   - home: The user's home folder, for the agents' path rules.
    ///   - creationDate: When the item at a path was made: the gitdir's dates its worktree.
    ///   - log: Where a learned parent that does not read or cannot be kept is told of.
    package init(
        git: any GitClient,
        agents: AgentRegistry,
        probes: [AgentKind: any AgentCopyProbe],
        home: URL,
        creationDate: @escaping @Sendable (String) -> Date?,
        log: DrakkarLog
    ) {
        self.git = git
        self.agents = agents
        self.probes = probes
        self.home = home
        self.creationDate = creationDate
        self.log = log
    }

    package func inventory(of repository: URL, inRepositoryFolder: String, drakkarRoot: URL?) async throws -> Inventory
    {
        var listed = try await git.worktrees(in: repository)
        for index in listed.indices {
            listed[index].path = WorktreePaths.canonical(listed[index].path)
        }
        guard let main = listed.first else {
            return Inventory(entries: [])
        }
        let gitdirs = WorktreePaths.gitdirs(commonDir: WorktreePaths.canonical(try await git.commonDir(in: repository)))
        // A worktree in the trash is deleted as far as the user knows: not missing, not someone else's.
        let kept = listed.dropFirst().filter { entry in
            gitdirs[entry.path].map { !Self.isTrashed(gitdir: $0) } ?? true
        }
        listed = [main] + kept
        var facts: [URL: GitdirFacts] = [:]
        var madeAt: [URL: Date] = [:]
        let markerNames = Set(agents.worktreeConventions.flatMap(\.gitdirMarkers))
        for entry in listed.dropFirst() {
            guard let gitdir = gitdirs[entry.path] else {
                continue
            }
            facts[entry.path] = GitdirFacts(
                markerFiles: markerNames.filter { Self.exists(gitdir.appending(path: $0)) },
                marker: WorktreeMarkers.read(gitdir: gitdir, log: log)
            )
            madeAt[entry.path] = creationDate(gitdir.path(percentEncoded: false))
        }
        let context = ClassifierContext(
            mainRoot: main.path,
            inRepositoryFolder: inRepositoryFolder,
            drakkarRoot: drakkarRoot.map(WorktreePaths.canonical),
            home: WorktreePaths.canonical(home),
            agents: agents
        )
        var entries = WorktreeClassifier.classify(entries: listed, gitdirFacts: facts, context: context)
        resolveCopyParents(&entries, gitdirs: gitdirs)
        return Inventory(
            entries: entries,
            nestedByCopy: Self.nested(listed.map(\.path)),
            gitdirs: gitdirs,
            madeAt: madeAt
        )
    }

    package func forgetEntry(gitdir: URL) async throws {
        let entries = gitdir.deletingLastPathComponent()
        try WorktreeEntries().dropEntry(id: gitdir.lastPathComponent, commonDir: entries.deletingLastPathComponent())
    }

    // MARK: - Copy parents

    /// Puts each copy of an agent with a probe under the worktree it was made for.
    ///
    /// Such an agent may keep every copy in its folder of the main checkout, such as
    /// `<main checkout>/.claude/worktrees`, even when it runs in a workspace elsewhere, so the containing
    /// folder always names the main checkout. Evidence, strongest first: the working directory of the live
    /// process that holds the lock (remembered in the copy's gitdir for when it exits), the remembered
    /// parent, the base commit matching the HEAD of exactly one workspace. Without any, the copy stays under
    /// the main checkout.
    private func resolveCopyParents(_ entries: inout [ClassifiedWorktree], gitdirs: [URL: URL]) {
        guard let main = entries.first?.worktree.path else {
            return
        }
        for index in entries.indices.dropFirst() {
            guard case .agent(let owner) = entries[index].kind,
                let probe = AgentKind(rawValue: owner.agent).flatMap({ probes[$0] }),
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
            let stored = readLearnedParent(gitdir: gitdir)
            if let live = liveParent(of: entries[index], probe: probe, among: candidates, entries: entries) {
                entries[index].parent = live
                if stored.map(WorktreePaths.realPath) != WorktreePaths.realPath(live) {
                    writeLearnedParent(live, gitdir: gitdir)
                }
            } else if let stored,
                let known = candidates.first(where: { Self.samePath(entries[$0].worktree.path, stored) })
            {
                entries[index].parent = entries[known].worktree.path
            } else if let base = probe.copyBase(gitdir: gitdir) {
                entries[index].parent = Self.parent(byBase: base, among: candidates, entries: entries) ?? main
            } else {
                entries[index].parent = main
            }
        }
    }

    /// Returns the worktree that holds the working directory of the agent process that locked the copy.
    private func liveParent(
        of copy: ClassifiedWorktree,
        probe: any AgentCopyProbe,
        among candidates: [Int],
        entries: [ClassifiedWorktree]
    ) -> URL? {
        guard case .agentLock(let lock) = copy.lock, let cwd = probe.holderFolder(of: lock) else {
            return nil
        }
        let directory = WorktreePaths.realPath(cwd)
        let holder =
            candidates
            .filter { candidate in
                let folder = WorktreePaths.realPath(entries[candidate].worktree.path)
                return PathKey.isWithin(directory, folder)
            }
            .max {
                Self.directoryPath(entries[$0].worktree.path).count
                    < Self.directoryPath(entries[$1].worktree.path).count
            }
        return holder.map { entries[$0].worktree.path }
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

    /// What `drakkar-parent.json` holds.
    struct LearnedParent: Codable, Sendable {
        var parent: String
        var learnedAt: Date
    }

    private enum LearnedParentVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    /// The file, version 1 which it does not state.
    static func learnedParent(gitdir: URL) -> VersionedFile<LearnedParent> {
        VersionedFile(
            url: gitdir.appending(path: learnedParentFileName),
            versions: LearnedParentVersions.self,
            stamp: .implied,
            coding: VersionedFileCoding.readable.dates(.iso8601)
        )
    }

    private func readLearnedParent(gitdir: URL) -> URL? {
        let file = Self.learnedParent(gitdir: gitdir)
        let found = file.read()
        switch found {
        case .missing:
            return nil
        case .content(let learned, _):
            return URL(filePath: learned.parent, directoryHint: .isDirectory)
        case .newer, .older, .unreadable, .broken:
            log.error("Ignoring an unreadable learned parent", detail: file.url.path(percentEncoded: false))
            return nil
        }
    }

    /// Writes the parent learned, a broken file set aside first; a newer or unreadable one is left as it is.
    private func writeLearnedParent(_ parent: URL, gitdir: URL) {
        let file = Self.learnedParent(gitdir: gitdir)
        do throws(VersionedFileError) {
            _ = try file.contentToChange()
            try file.write(LearnedParent(parent: parent.path(percentEncoded: false), learnedAt: Date()))
        } catch {
            // Only the memory is lost: the next scan while the agent runs learns the parent again.
            log.error("Cannot remember the parent of an agent copy", error: error)
        }
    }

    // MARK: - Paths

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

    private static func directoryPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        return path.hasSuffix("/") ? path : path + "/"
    }

    /// Returns whether `inner` is `outer` or lies inside it.
    private static func contains(_ outer: URL, _ inner: URL) -> Bool {
        directoryPath(inner).hasPrefix(directoryPath(outer))
    }

    private static func samePath(_ lhs: URL, _ rhs: URL) -> Bool {
        WorktreePaths.realPath(lhs) == WorktreePaths.realPath(rhs)
    }

    private static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    /// True when the gitdir belongs to a worktree in the host's trash: marked, with its record still there.
    ///
    /// A mark whose record is gone hides nothing: the worktree then shows as missing and can be forgotten.
    private static func isTrashed(gitdir: URL) -> Bool {
        let mark = gitdir.appending(path: TrashedWorktree.markFileName)
        guard let data = FileManager.default.contents(atPath: mark.path(percentEncoded: false)) else {
            return false
        }
        let record = data.lossyUTF8.trimming(.whitespacesAndNewlines)
        return !record.isEmpty && FileManager.default.fileExists(atPath: record)
    }
}
