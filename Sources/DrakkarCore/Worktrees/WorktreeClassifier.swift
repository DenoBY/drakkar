import Foundation

/// What the gitdir of one worktree (`.git/worktrees/<id>/`) holds.
package struct GitdirFacts: Sendable, Hashable {
    /// Names found in the gitdir among the agents' `gitdirMarkers`.
    package var markerFiles: Set<String>
    /// Drakkar's marker, when the gitdir has one that decodes.
    package var marker: DrakkarWorktreeMarker?

    package init(markerFiles: Set<String> = [], marker: DrakkarWorktreeMarker? = nil) {
        self.markerFiles = markerFiles
        self.marker = marker
    }
}

/// Where the repository and Drakkar's folders are, for `WorktreeClassifier`.
package struct ClassifierContext: Sendable, Hashable {
    package var mainRoot: URL
    /// The folder inside the repository that held workspaces before the workspace root moved out of it.
    package var legacyFolder: String
    /// The workspace root, such as `~/.drakkar/worktrees`; `nil` while workspaces still live in the repository.
    package var drakkarRoot: URL?
    package var home: URL

    package init(mainRoot: URL, legacyFolder: String = ".worktrees", drakkarRoot: URL?, home: URL) {
        self.mainRoot = mainRoot
        self.legacyFolder = legacyFolder
        self.drakkarRoot = drakkarRoot
        self.home = home
    }
}

/// Tells Drakkar's workspaces, agents' copies and other worktrees of a repository apart.
package enum WorktreeClassifier {
    /// Classifies the worktrees of one repository.
    ///
    /// Evidence, strongest first: Drakkar's marker or a workspace folder under the workspace root,
    /// a direct child of the legacy folder, an agent's gitdir marker or Claude lock, an agent's path rule.
    /// Paths are compared as given (standardized, not resolved): callers pass canonical URLs,
    /// with symlinks resolved the same way for the entries, the facts and the context.
    ///
    /// - Parameters:
    ///   - entries: `git worktree list` output, the main checkout first.
    ///   - gitdirFacts: Facts keyed by worktree path; a worktree without an entry has none.
    ///   - context: Where the repository and Drakkar's folders are.
    /// - Returns: One classified worktree per entry, in the same order.
    package static func classify(
        entries: [Worktree],
        gitdirFacts: [URL: GitdirFacts],
        context: ClassifierContext
    ) -> [ClassifiedWorktree] {
        let paths = entries.map { directoryPath($0.path) }
        var facts: [String: GitdirFacts] = [:]
        for (url, fact) in gitdirFacts {
            facts[directoryPath(url)] = fact
        }
        let mainPath = directoryPath(context.mainRoot)
        return entries.enumerated().map { index, entry in
            let path = paths[index]
            let fact = facts[path]
            let lock = entry.lockReason.map(WorktreeLock.init(reason:))
            let kind: WorktreeKind
            if index == 0 || path == mainPath {
                kind = .main
            } else {
                let toplevels = paths.enumerated().filter { $0.offset != index }.map(\.element)
                kind = classify(
                    path: path,
                    fact: fact,
                    lock: lock,
                    toplevels: toplevels,
                    context: context
                )
            }
            return ClassifiedWorktree(
                worktree: entry,
                kind: kind,
                parent: parent(
                    of: index,
                    kind: kind,
                    paths: paths,
                    entries: entries,
                    marker: fact?.marker
                ),
                lock: lock,
                marker: fact?.marker
            )
        }
    }

    private static func classify(
        path: String,
        fact: GitdirFacts?,
        lock: WorktreeLock?,
        toplevels: [String],
        context: ClassifierContext
    ) -> WorktreeKind {
        // A subagent's copy made by Drakkar's `WorktreeCreate` hook lies under the workspace root, so
        // its marker decides before any folder rule.
        if fact?.marker?.createdBy == .subagent {
            let claude = AgentWorktreeConventions.claude
            return .agent(
                AgentWorktreeOwner(
                    agent: claude.id,
                    displayName: claude.displayName,
                    isDisposable: claude.isDisposable(name: URL(filePath: path).lastPathComponent)
                )
            )
        }
        if fact?.marker != nil || isWorkspaceFolder(path, root: context.drakkarRoot) {
            return .workspace
        }
        let legacyFolder = directoryPath(context.mainRoot.appending(path: context.legacyFolder))
        // A direct child only: an agent's copy inside a legacy workspace is the agent's.
        if relativeComponents(path, under: legacyFolder)?.count == 1 {
            return .legacyWorkspace
        }
        let markerFiles = fact?.markerFiles ?? []
        let byGitdir = AgentWorktreeConventions.all.first { convention in
            convention.gitdirMarkers.contains { markerFiles.contains($0) }
        }
        let byLock: AgentWorktreeConvention? = if case .claude = lock { AgentWorktreeConventions.claude } else { nil }
        let byPath = AgentWorktreeConventions.all.first { convention in
            convention.pathRules.contains { rule in
                folders(for: rule, toplevels: toplevels, context: context).contains {
                    relativeComponents(path, under: $0)?.isEmpty == false
                }
            }
        }
        guard let convention = byGitdir ?? byLock ?? byPath else {
            return .external
        }
        return .agent(
            AgentWorktreeOwner(
                agent: convention.id,
                displayName: convention.displayName,
                isDisposable: convention.isDisposable(name: URL(filePath: path).lastPathComponent)
            )
        )
    }

    /// Returns the folders a path rule points at, each ending with `/`.
    private static func folders(
        for rule: AgentWorktreeConvention.PathRule,
        toplevels: [String],
        context: ClassifierContext
    ) -> [String] {
        switch rule {
        case .insideWorktree(let folder):
            return toplevels.map { $0 + folder + "/" }
        case .underHome(let folder):
            return [directoryPath(context.home) + folder + "/"]
        case .besideRepository(let suffix):
            return [String(directoryPath(context.mainRoot).dropLast()) + suffix + "/"]
        }
    }

    /// Returns whether a path is `<root>/<repo key>/<name>/` or `<root>/links/<link>/<repo>/`.
    private static func isWorkspaceFolder(_ path: String, root: URL?) -> Bool {
        // Exact depth, so an agent's copy nested inside a workspace is not taken for one.
        guard let root, let components = relativeComponents(path, under: directoryPath(root)) else {
            return false
        }
        return components.first.map(String.init) == WorktreeLocation.linksFolder
            ? components.count == 3 : components.count == 2
    }

    private static func parent(
        of index: Int,
        kind: WorktreeKind,
        paths: [String],
        entries: [Worktree],
        marker: DrakkarWorktreeMarker?
    ) -> URL? {
        switch kind {
        case .main, .external:
            return nil
        case .workspace, .legacyWorkspace, .agent:
            break
        }
        // The hook's fallback puts a subagent's copy in the main checkout's `.claude/worktrees` even
        // when a workspace asked for it: the marker knows better than the folder.
        if marker?.createdBy == .subagent, let parent = marker?.parent {
            return URL(filePath: parent, directoryHint: .isDirectory)
        }
        let path = paths[index]
        let containing = paths.indices
            .filter { $0 != index && path.count > paths[$0].count && path.hasPrefix(paths[$0]) }
            .max { paths[$0].count < paths[$1].count }
        if let containing {
            return entries[containing].path
        }
        if let parent = marker?.parent {
            return URL(filePath: parent, directoryHint: .isDirectory)
        }
        if case .agent = kind {
            return entries[0].path
        }
        return nil
    }

    /// Returns the path components of `path` below `folder`, or `nil` when it is not inside it.
    private static func relativeComponents(_ path: String, under folder: String) -> [Substring]? {
        guard path.hasPrefix(folder) else {
            return nil
        }
        return path.dropFirst(folder.count).split(separator: "/")
    }

    /// Returns the standardized path of a folder, ending with `/` so prefixes match whole components.
    static func directoryPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        return path.hasSuffix("/") ? path : path + "/"
    }
}
