import DrakkarModel
import DrakkarServices
import Foundation

/// One repository of a folder of several in the Git log, with its branches.
package struct LogProject: Sendable, Hashable {
    package var name: String
    package var folder: URL
    /// Where its paths start in the folder: `web/`, empty for the root itself.
    package var prefix: String
    /// Its branches and tags.
    package var refs: [BranchRef]
    /// Names of its remotes, to split its remote branch names.
    package var remotes: [String]
    /// Its local branches merged into its HEAD or their upstream.
    package var merged: MergedBranches

    package init(
        name: String,
        folder: URL,
        prefix: String,
        refs: [BranchRef],
        remotes: [String],
        merged: MergedBranches = MergedBranches()
    ) {
        self.name = name
        self.folder = folder
        self.prefix = prefix
        self.refs = refs
        self.remotes = remotes
        self.merged = merged
    }
}

/// The log of a folder of several repositories: each project is read by itself, and their commits make one
/// feed by date.
extension GitLogStore {
    /// What one project gave the log.
    private struct ProjectRead: Sendable {
        var hasCommits = false
        var refs: [BranchRef] = []
        var remotes: [String] = []
        var log: [Commit] = []
        var merged = MergedBranches()
    }

    /// Reads every project of a folder of several side by side and merges their commits; a project git fails
    /// on is left out and named in ``error``.
    func reloadProjects(_ repositories: [RootRepository], generation current: Int) async {
        let wanted = filters.gitSide
        let nested = repositories.map(\.prefix).filter { !$0.isEmpty }
        let details = services.details
        let now = Date()
        let limit = readLimit
        async let defaultBranches: Void = Self.refreshDefaultBranches(of: repositories.map(\.store))
        var reads: [String: Result<ProjectRead, any Error>] = [:]
        await withTaskGroup(of: (String, Result<ProjectRead, any Error>).self) { group in
            for repository in repositories {
                let name = repository.project.name
                let folder = repository.project.path
                let git = repository.store.services.git
                let own = Self.filters(wanted, of: name, prefix: repository.prefix, nested: nested)
                let query = own.map { Self.query(for: $0, now: now, limit: limit) }
                group.addTask {
                    do {
                        let read = try await Self.read(
                            folder,
                            query: query,
                            branches: own?.branches.map(\.ref) ?? [],
                            git: git,
                            details: details
                        )
                        return (name, .success(read))
                    } catch {
                        return (name, .failure(error))
                    }
                }
            }
            for await (name, result) in group {
                reads[name] = result
            }
        }
        if userName == nil, let first = repositories.first {
            userName = try? await details.userName(in: first.project.path)
        }
        await defaultBranches
        // Re-check after await: a newer reload may have started meanwhile.
        guard current == generation else { return }
        var projects: [LogProject] = []
        var logs: [[Commit]] = []
        var failure: String?
        for repository in repositories {
            let name = repository.project.name
            switch reads[name] {
            case .success(let read) where read.hasCommits:
                repository.store.pruneFavourites(keeping: read.refs)
                projects.append(
                    LogProject(
                        name: name,
                        folder: repository.project.path,
                        prefix: repository.prefix,
                        refs: read.refs,
                        remotes: read.remotes,
                        merged: read.merged
                    )
                )
                logs.append(
                    read.log.map { commit in
                        var commit = commit
                        commit.project = name
                        return commit
                    }
                )
            case .failure(let error):
                failure = failure ?? "\(name): \(ProjectStore.message(of: error))"
            case .success, nil:
                continue
            }
        }
        self.projects = projects
        // The branches are each project's own.
        refs = []
        merged = MergedBranches()
        remotes = Array(Set(projects.flatMap(\.remotes))).sorted()
        hasCommits = !projects.isEmpty || failure != nil
        loaded = Self.merged(logs)
        projectCounts = Dictionary(zip(projects.map(\.name), logs.map(\.count))) { first, _ in first }
        isTruncated = logs.contains { $0.count >= limit }
        if wanted == LogFilters() {
            totalCount = loaded.count
            authors = Self.authors(of: loaded)
        }
        error = failure
    }

    /// Reads the default branch of each repository side by side, for the stars and the order of branches.
    private static func refreshDefaultBranches(of stores: [ProjectStore]) async {
        await withDiscardingTaskGroup { group in
            for store in stores {
                group.addTask { await store.refreshDefaultBranch() }
            }
        }
    }

    /// Reads one project: whether it has commits, its branches, remotes and merged branches, and the commits
    /// of `query`, of those of `branches` it has; none when the filters leave it out (`nil`) or it has none of them.
    private static func read(
        _ folder: URL,
        query: LogQuery?,
        branches: [String],
        git: any GitClient,
        details: any GitDetails
    ) async throws -> ProjectRead {
        guard try await git.hasCommits(in: folder) else { return ProjectRead() }
        async let merged = mergedBranches(in: folder, git: git)
        var read = ProjectRead(hasCommits: true)
        read.refs = try await git.refs(in: folder)
        read.remotes = try await details.remotes(in: folder)
        if var query {
            let held = branches.filter { name in read.refs.contains { $0.name == name } }
            if !held.isEmpty { query.scope = .revisions(held) }
            if branches.isEmpty || !held.isEmpty { read.log = try await git.log(query, in: folder) }
        }
        read.merged = await merged
        return read
    }

    /// The filters of one project of a folder of several, its paths made its own.
    ///
    /// - Parameters:
    ///   - filters: The filters of the log, paths from the folder.
    ///   - name: The project's name.
    ///   - prefix: Where its paths start in the folder, `web/`; empty for the root itself.
    ///   - nested: The prefixes of the projects inside the folder.
    /// - Returns: `nil` when the filters leave the project out: only other projects' branches were picked, or
    ///   every path chosen lies in other projects.
    package static func filters(
        _ filters: LogFilters,
        of name: String,
        prefix: String,
        nested: [String]
    ) -> LogFilters? {
        var filters = filters
        if !filters.branches.isEmpty {
            filters.branches.removeAll { $0.project != nil && $0.project != name }
            if filters.branches.isEmpty { return nil }
        }
        guard !filters.paths.isEmpty else { return filters }
        let own =
            prefix.isEmpty
            ? filters.paths.filter { !RootRepository.isInside($0, nested) }
            : filters.paths.compactMap { path in
                path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil
            }
        guard !own.isEmpty else { return nil }
        var copy = filters
        // The project's whole folder, picked as `web/`, is every path of it.
        copy.paths = own.map { $0.isEmpty ? "." : $0 }
        return copy
    }

    /// The logs of several repositories as one feed, newest first by date, each keeping its own order, so the
    /// commits of one of them still lie as its graph needs.
    package static func merged(_ logs: [[Commit]]) -> [Commit] {
        var next = Array(repeating: 0, count: logs.count)
        var feed: [Commit] = []
        feed.reserveCapacity(logs.reduce(0) { $0 + $1.count })
        while true {
            var newest: Int?
            for index in logs.indices where next[index] < logs[index].count {
                let date = logs[index][next[index]].date
                if let current = newest, logs[current][next[current]].date >= date { continue }
                newest = index
            }
            guard let index = newest else { return feed }
            feed.append(logs[index][next[index]])
            next[index] += 1
        }
    }

    /// Where the paths of the project `name` start in the folder: `web/`; empty for the root and a single
    /// repository.
    func prefix(of name: String?) -> String {
        guard let name else { return "" }
        return projects.first { $0.name == name }?.prefix ?? ""
    }

    /// The branches and tags of the project `name` of a folder of several, or of the single repository for `nil`.
    package func refs(of name: String?) -> [BranchRef] {
        guard let name else { return refs }
        return projects.first { $0.name == name }?.refs ?? []
    }

    /// The remotes of the project `name` of a folder of several, or of the single repository for `nil`.
    func remotes(of name: String?) -> [String] {
        guard let name else { return remotes }
        return projects.first { $0.name == name }?.remotes ?? []
    }

    /// The merged local branches of the project `name` of a folder of several, or of the single repository for
    /// `nil`.
    func merged(of name: String?) -> MergedBranches {
        guard let name else { return merged }
        return projects.first { $0.name == name }?.merged ?? MergedBranches()
    }

    /// The store that reads the project `name`: the window's own for `nil` and the root, a member otherwise.
    package func store(of name: String?) -> ProjectStore? {
        guard let project else { return nil }
        guard let name else { return project }
        return project.rootRepositories.first { $0.project.name == name }?.store
    }

    /// The path of a file of `commit` in its repository: the details list it from the window's folder.
    package func repositoryPath(of path: String, in commit: Commit) -> String {
        let prefix = prefix(of: commit.project)
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }

    /// The line under the selected merge commit's message: `Merge of feature/login · merged cleanly`, `… · 2 files
    /// resolved by hand`; `nil` for another commit and before the merge's files are read.
    ///
    /// A parent is named by a local branch at it, else a remote one, else its short hash.
    package var selectedMergeLine: String? {
        guard let commit = selected, commit.parents.count > 1, !selectedParents.isEmpty else { return nil }
        let refs = refs(of: commit.project)
        let names = commit.parents.dropFirst().map { parent in
            let pointing = refs.filter { $0.target == parent }
            let ref = pointing.first { $0.kind == .local } ?? pointing.first { $0.kind == .remote }
            return ref?.name ?? GitText.short(parent)
        }
        let resolved = selectedFiles.count
        let state = resolved == 0 ? "merged cleanly" : "\(GitText.count(resolved, "file")) resolved by hand"
        return "Merge of \(names.joined(separator: ", ")) · \(state)"
    }

    /// The path of a file of `commit` from the window's folder, as the details list it.
    package func shownPath(of path: String, in commit: Commit) -> String {
        prefix(of: commit.project) + path
    }

    /// What the panel reads the log again on: the branch, its counts, the changes and the moves of refs of every
    /// repository, and which repositories the folder holds.
    package var gitSignature: String {
        guard let project else { return "" }
        let stores = [project] + project.members
        let parts = stores.map {
            "\($0.main.branch ?? "")|\($0.ahead)|\($0.behind)|\($0.uncommittedCount)|\($0.refsRevision)"
        }
        return parts.joined(separator: ";") + "|\(project.repository)"
    }
}
