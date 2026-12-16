#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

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

/// Where the repository and Drakkar's folders are, and the agents Drakkar runs, for `WorktreeClassifier`.
package struct ClassifierContext: Sendable {
    package var mainRoot: URL
    /// The folder inside the repository that held workspaces before the workspace root moved out of it.
    package var inRepositoryFolder: String
    /// The workspace root, such as `~/.drakkar/worktrees`; `nil` while workspaces still live in the repository.
    package var drakkarRoot: URL?
    package var home: URL
    /// The agents whose conventions and locks tell their copies.
    package var agents: AgentRegistry

    package init(
        mainRoot: URL,
        inRepositoryFolder: String = ".worktrees",
        drakkarRoot: URL?,
        home: URL,
        agents: AgentRegistry
    ) {
        self.mainRoot = mainRoot
        self.inRepositoryFolder = inRepositoryFolder
        self.drakkarRoot = drakkarRoot
        self.home = home
        self.agents = agents
    }
}

/// Tells Drakkar's workspaces, agents' copies and other worktrees of a repository apart.
package enum WorktreeClassifier {
    /// Classifies the worktrees of one repository.
    ///
    /// Evidence, strongest first: Drakkar's marker, the hook's folder for subagents' copies or a workspace
    /// folder under the workspace root,
    /// a direct child of the in-repository folder, an agent's gitdir marker or lock, an agent's path rule.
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
        let locks = entries.map { $0.lockReason.map { WorktreeLock(reason: $0, agents: context.agents) } }
        let kinds = entries.indices.map { index -> WorktreeKind in
            let path = paths[index]
            if index == 0 || path == mainPath {
                return .main
            }
            let toplevels = paths.enumerated().filter { $0.offset != index }.map(\.element)
            return classify(path: path, fact: facts[path], lock: locks[index], toplevels: toplevels, context: context)
        }
        let listing = Listing(entries: entries, paths: paths, kinds: kinds)
        return entries.enumerated().map { index, entry in
            let marker = facts[paths[index]]?.marker
            return ClassifiedWorktree(
                worktree: entry,
                kind: kinds[index],
                parent: parent(of: index, in: listing, marker: marker, context: context),
                lock: locks[index],
                marker: marker
            )
        }
    }

    /// The worktrees being classified, with their standardized paths and kinds, by index.
    private struct Listing {
        let entries: [Worktree]
        let paths: [String]
        let kinds: [WorktreeKind]
    }

    private static func classify(
        path: String,
        fact: GitdirFacts?,
        lock: WorktreeLock?,
        toplevels: [String],
        context: ClassifierContext
    ) -> WorktreeKind {
        // A subagent's copy made by Drakkar's `WorktreeCreate` hook lies under the workspace root, so
        // its marker decides before any folder rule. The hook writes the marker after `git worktree add`,
        // and may fail to: its folder says the worktree is a copy before the marker can.
        if fact?.marker?.createdBy == .subagent || agentsFolderComponents(path, root: context.drakkarRoot) != nil,
            let maker = context.agents.copyMaker
        {
            return .agent(owner(path, convention: maker))
        }
        if fact?.marker != nil || isWorkspaceFolder(path, root: context.drakkarRoot) {
            return .workspace
        }
        let inRepositoryFolder = directoryPath(context.mainRoot.appending(path: context.inRepositoryFolder))
        // A direct child only: an agent's copy inside an in-repository workspace is the agent's.
        if relativeComponents(path, under: inRepositoryFolder)?.count == 1 {
            return .inRepositoryWorkspace
        }
        let markerFiles = fact?.markerFiles ?? []
        let conventions = context.agents.worktreeConventions
        let byGitdir = conventions.first { convention in
            convention.gitdirMarkers.contains { markerFiles.contains($0) }
        }
        let byLock: AgentWorktreeConvention? =
            if case .agentLock(let held) = lock { context.agents[held.agent]?.worktrees } else { nil }
        let byPath = conventions.first { convention in
            convention.pathRules.contains { rule in
                folders(for: rule, toplevels: toplevels, context: context).contains {
                    relativeComponents(path, under: $0)?.isEmpty == false
                }
            }
        }
        guard let convention = byGitdir ?? byLock ?? byPath else {
            return .external
        }
        return .agent(owner(path, convention: convention))
    }

    /// The owner of the copy at `path` an agent with `convention` made.
    private static func owner(_ path: String, convention: AgentWorktreeConvention) -> AgentWorktreeOwner {
        AgentWorktreeOwner(
            agent: convention.id,
            displayName: convention.displayName,
            isDisposable: convention.isDisposable(name: URL(filePath: path).lastPathComponent),
            locksCopies: convention.locksCopies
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

    /// Returns the path components below `<root>/<repo key>/agents/`, where the `WorktreeCreate` hook puts
    /// subagents' copies, such as `["ws-1", "agent-a1"]`; `nil` for a path outside it.
    private static func agentsFolderComponents(_ path: String, root: URL?) -> [Substring]? {
        // No workspace may take the name `agents`, so nothing but the hook's copies lives there.
        guard let root, let components = relativeComponents(path, under: directoryPath(root)), components.count > 2,
            components[1] == WorktreeLocation.agentsFolder
        else {
            return nil
        }
        return Array(components.dropFirst(2))
    }

    /// Returns the worktree whose copies `<root>/<repo key>/agents/<name>/` holds: the main checkout for
    /// `main`, else the workspace named so.
    private static func workspaceOfAgentsFolder(
        _ path: String,
        in listing: Listing,
        context: ClassifierContext
    ) -> URL? {
        guard let name = agentsFolderComponents(path, root: context.drakkarRoot)?.first.map(String.init) else {
            return nil
        }
        let entries = listing.entries
        if name == WorktreeLocation.mainAgentsName {
            return entries.first?.path
        }
        let workspace = entries.indices.first { index in
            switch listing.kinds[index] {
            case .workspace:
                return workspaceName(directoryPath(entries[index].path), root: context.drakkarRoot) == name
            case .inRepositoryWorkspace:
                return entries[index].path.lastPathComponent == name
            case .main, .agent, .external:
                return false
            }
        }
        return workspace.map { entries[$0].path }
    }

    /// Returns the name of the workspace at `<root>/<repo key>/<name>/` or `<root>/<root key>/<name>/<project>/`.
    private static func workspaceName(_ path: String, root: URL?) -> String? {
        guard let root, let components = relativeComponents(path, under: directoryPath(root)),
            components.count >= 2
        else {
            return nil
        }
        return String(components[1])
    }

    /// Returns whether a path is `<root>/<repo key>/<name>/` or a project of a folder of several repositories
    /// at `<root>/<root key>/<name>/<project>/`.
    private static func isWorkspaceFolder(_ path: String, root: URL?) -> Bool {
        // Exact depths, so an agent's copy nested inside a workspace is not taken for one.
        guard let root, let components = relativeComponents(path, under: directoryPath(root)) else {
            return false
        }
        return components.count == 2 || components.count == 3
    }

    private static func parent(
        of index: Int,
        in listing: Listing,
        marker: DrakkarWorktreeMarker?,
        context: ClassifierContext
    ) -> URL? {
        let (kind, paths, entries) = (listing.kinds[index], listing.paths, listing.entries)
        switch kind {
        case .main, .external:
            return nil
        case .workspace, .inRepositoryWorkspace, .agent:
            break
        }
        // The hook's fallback puts a subagent's copy in the agent's own folder of the main checkout even
        // when a workspace asked for it: the marker knows better than the folder.
        if marker?.createdBy == .subagent, let parent = marker?.parent {
            return URL(filePath: parent, directoryHint: .isDirectory)
        }
        let path = paths[index]
        // Until the hook writes the marker, its folder names the workspace the copy is for.
        if case .agent = kind, let workspace = workspaceOfAgentsFolder(path, in: listing, context: context) {
            return workspace
        }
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
