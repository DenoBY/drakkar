import Foundation

/// Whether the project folder is a git repository, or a folder of several.
package enum RepositoryState: Sendable, Hashable {
    /// Not checked yet.
    case unknown
    /// A plain folder with no repository on its first level: no workspaces, review or Git log.
    case plainFolder
    /// A repository; workspaces need at least one commit.
    case git(hasCommits: Bool)
    /// A folder whose first level holds repositories, which is itself a repository or a plain folder:
    /// one project of several.
    case multiRepo(MultiRepoRoot)

    /// True when the root folder is itself a repository: git runs in it.
    package var isGit: Bool {
        rootHasCommits != nil
    }

    /// True for a repository or a folder of repositories: workspaces, Review and the Git log are on.
    package var hasRepositories: Bool {
        switch self {
        case .git, .multiRepo: true
        case .unknown, .plainFolder: false
        }
    }

    /// True for a folder of several repositories: its git actions run in each of them.
    package var isMultiRepo: Bool {
        if case .multiRepo = self { return true }
        return false
    }

    /// Whether the root repository has a commit; `nil` when the root folder is no repository or not
    /// checked yet.
    package var rootHasCommits: Bool? {
        switch self {
        case .git(let hasCommits): hasCommits
        case .multiRepo(let root): root.rootHasCommits
        case .unknown, .plainFolder: nil
        }
    }

    /// The repositories of a folder of several, the root first when it is one; empty otherwise.
    package var projects: [RootProject] {
        if case .multiRepo(let root) = self { return root.projects }
        return []
    }

    /// The state once the root repository's first commit is made.
    var withRootCommit: RepositoryState {
        switch self {
        case .git: return .git(hasCommits: true)
        case .multiRepo(var root) where root.rootHasCommits != nil:
            root.rootHasCommits = true
            return .multiRepo(root)
        default: return self
        }
    }
}

/// A folder whose first level holds git repositories.
package struct MultiRepoRoot: Sendable, Hashable {
    /// The repositories: the root first when it is one, then those on its first level by name.
    package var projects: [RootProject]
    /// Whether the root repository has a commit; `nil` when the root is a plain folder.
    package var rootHasCommits: Bool?

    package init(projects: [RootProject], rootHasCommits: Bool?) {
        self.projects = projects
        self.rootHasCommits = rootHasCommits
    }
}

/// One repository of a folder of several.
package struct RootProject: Sendable, Hashable {
    /// The folder's name, which names the project.
    package var name: String
    package var path: URL
    /// True for the root folder itself.
    package var isRoot: Bool

    package init(name: String, path: URL, isRoot: Bool) {
        self.name = name
        self.path = path
        self.isRoot = isRoot
    }
}
