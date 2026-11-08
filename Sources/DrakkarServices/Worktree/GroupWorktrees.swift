import DrakkarModel
import Foundation

/// One project of a workspace of a folder of several repositories.
package struct GroupProjectOptions: Sendable, Hashable {
    /// Root of the project's main checkout: the folder itself or a repository on its first level.
    package var project: URL
    /// From `WorktreeManager.layout(for:settings:)`.
    package var layout: WorktreeLayout
    /// Branch or commit the project's branch starts at.
    package var base: String
    /// The project's own setup, copy list and approvals.
    package var preferences: ProjectPreferences
    /// The worktree of this project the member is made from, `nil` for the main checkout.
    package var parent: URL?
    /// The branch of `parent` at creation, which its Merge goes back into.
    package var parentBranch: String?

    package init(
        project: URL,
        layout: WorktreeLayout,
        base: String,
        preferences: ProjectPreferences,
        parent: URL? = nil,
        parentBranch: String? = nil
    ) {
        self.project = project
        self.layout = layout
        self.base = base
        self.preferences = preferences
        self.parent = parent
        self.parentBranch = parentBranch
    }
}

/// What a workspace of a folder of several repositories starts from.
package struct GroupWorkspaceOptions: Sendable, Hashable {
    /// The id the members' markers carry; the `WorkspaceGroup` keeps the same one.
    package var id: UUID
    /// The folder name, `nil` for the next `ws-N` free in every project.
    package var name: String?
    /// The branch made in every chosen project, such as `feature/login`; `nil` names it after the folder.
    package var branch: String?
    /// The folder of several repositories.
    package var root: URL
    /// From `WorktreeManager.groupLayout(for:isRepository:settings:)`: where the workspace's folder goes.
    package var layout: WorktreeLayout
    /// The root's own preferences, for the agent files it syncs: its setup, teardown and copy list are its
    /// window's and never run for a workspace.
    package var rootPreferences: ProjectPreferences
    /// The chosen projects; the root's own, when it is a repository, has `project` equal to `root`.
    package var projects: [GroupProjectOptions]
    /// Every project of the folder, chosen or not: none is linked from the root, and a name is free in all.
    package var allProjects: [URL]
    /// What the workspace is made to do, kept in every member's marker.
    package var task: String?
    /// Who asked for the workspace.
    package var createdBy: WorkspaceCreator
    /// The pane (`DRAKKAR_AGENT_ID`) of the agent that asked, kept in every member's marker.
    package var paneID: String?
    /// The Claude Code session of the agent that asked, kept in every member's marker.
    package var sessionID: String?

    package init(
        id: UUID = UUID(),
        name: String? = nil,
        branch: String? = nil,
        root: URL,
        layout: WorktreeLayout,
        rootPreferences: ProjectPreferences,
        projects: [GroupProjectOptions],
        allProjects: [URL],
        task: String? = nil,
        createdBy: WorkspaceCreator = .user,
        paneID: String? = nil,
        sessionID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.branch = branch
        self.root = root
        self.layout = layout
        self.rootPreferences = rootPreferences
        self.projects = projects
        self.allProjects = allProjects
        self.task = task
        self.createdBy = createdBy
        self.paneID = paneID
        self.sessionID = sessionID
    }

    /// The chosen projects in the order their worktrees are added: the root's own first, as the others go
    /// inside its folder.
    package var orderedProjects: [GroupProjectOptions] {
        let rootKey = WorktreeGroupPath.key(root)
        return projects.filter { WorktreeGroupPath.key($0.project) == rootKey }
            + projects.filter { WorktreeGroupPath.key($0.project) != rootKey }
    }
}

/// A workspace of a folder of several repositories that was just created.
package struct CreatedGroup: Sendable, Hashable {
    package var name: String
    package var branch: String
    /// The workspace's folder, where its agent runs.
    package var folder: URL
    /// The workspace's block of ports, ten for each project of the folder, as the projects' markers keep it;
    /// `nil` when none was free.
    package var ports: PortBlock?
    /// The workspace's folder, with the root's files that failed to come along; it runs no setup.
    package var root: CreatedWorkspace
    /// Every chosen project but the root's own, with its ten ports and what its copy did, in the order added;
    /// none ran its setup yet.
    package var members: [CreatedWorkspace]

    package init(
        name: String,
        branch: String,
        folder: URL,
        ports: PortBlock?,
        root: CreatedWorkspace,
        members: [CreatedWorkspace]
    ) {
        self.name = name
        self.branch = branch
        self.folder = folder
        self.ports = ports
        self.root = root
        self.members = members
    }
}

/// Why a workspace of a folder of several repositories was not created.
package struct GroupCreationError: Error, Sendable, Hashable {
    /// Root of the project that refused, or the folder of several itself.
    package var project: URL
    package var error: WorktreeError
    /// What was made in the other projects and could not be removed again; empty when nothing is left.
    package var leftBehind: [RollbackFailure]

    package init(project: URL, error: WorktreeError, leftBehind: [RollbackFailure] = []) {
        self.project = project
        self.error = error
        self.leftBehind = leftBehind
    }
}

/// Paths of a workspace's folder compared as folders.
enum WorktreeGroupPath {
    /// The standardized path with a trailing `/`.
    static func key(_ url: URL) -> String {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        return path.hasSuffix("/") ? path : path + "/"
    }
}

/// The files of a folder of several repositories that no project holds, linked into each workspace's folder.
///
/// The agent reads them where it runs; an edit through a link reaches the root, which is why the edit
/// guard refuses it. The agent files and `.drakkar/` are not linked, nor what the copy list of a root without
/// git takes (``PlainRootCopies``): each workspace takes its own copy.
package enum RootFileLinks {
    /// Names never linked: git's folder, Finder's file, the files of `agents` and Drakkar's folder.
    static func ownNames(agents: AgentRegistry) -> Set<String> {
        Set(
            [".git", ".DS_Store", DrakkarFolder.name, PlainWorkspaceNotes.name] + agents.fileSets.flatMap(\.roots)
        )
    }

    /// Links each of the entries `names` of `root` that `folder` lacks into it, by the same name.
    ///
    /// - Parameters:
    ///   - names: Names of entries of `root`, as ``GitWorktreeManager/rootFileNames(_:leaving:)`` gives them.
    ///   - root: The folder of several repositories.
    ///   - folder: A workspace's folder.
    /// - Returns: The names that could not be linked, with why.
    static func link(_ names: [String], of root: URL, into folder: URL) -> [FailedCopy] {
        var failures: [FailedCopy] = []
        for name in names {
            let source = root.appending(path: name)
            let target = folder.appending(path: name).path(percentEncoded: false)
            // lstat: a dangling link is still there.
            var info = stat()
            guard lstat(target, &info) != 0 else { continue }
            do {
                try FileManager.default.createSymbolicLink(
                    atPath: target,
                    withDestinationPath: source.path(percentEncoded: false)
                )
            } catch {
                failures.append(FailedCopy(path: name, reason: error.localizedDescription))
            }
        }
        return failures
    }

    /// Returns the names of the entries of `root` a workspace's folder links to, sorted.
    ///
    /// - Parameters:
    ///   - root: The folder of several repositories.
    ///   - leaving: Folders never linked: every project of the root and the workspace location.
    ///   - agents: The agents whose files are never linked.
    /// - Returns: The names, without git's folder, the agents' files and Drakkar's folder.
    /// - Throws: The error of reading `root`.
    static func linkedNames(root: URL, leaving: [URL], agents: AgentRegistry) throws -> [String] {
        let own = ownNames(agents: agents)
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))
        let left = leaving.map(WorktreeGroupPath.key)
        return names.sorted().filter { name in
            guard !own.contains(name) else { return false }
            let sourceKey = WorktreeGroupPath.key(root.appending(path: name))
            // A project, the location or a folder holding it: never reached through a link.
            return !left.contains { $0 == sourceKey || $0.hasPrefix(sourceKey) }
        }
    }

    /// Removes the links ``link(root:into:leaving:)`` made in `folder`, and nothing else.
    ///
    /// - Throws: The error of reading `folder`, or the first of removing a link; the others go all the same.
    static func unlink(root: URL, in folder: URL) throws {
        let path = folder.path(percentEncoded: false)
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        let names = try FileManager.default.contentsOfDirectory(atPath: path)
        var failure: (any Error)?
        for name in names where isLink(name, in: folder, root: root) {
            do {
                try FileManager.default.removeItem(atPath: folder.appending(path: name).path(percentEncoded: false))
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
    }

    /// Returns true when `name` in `folder` is a link to the entry of `root` named so: one Drakkar made.
    package static func isLink(_ name: String, in folder: URL, root: URL) -> Bool {
        guard !name.isEmpty, !name.contains("/"),
            let destination = try? FileManager.default.destinationOfSymbolicLink(
                atPath: folder.appending(path: name).path(percentEncoded: false)
            )
        else { return false }
        return WorktreeGroupPath.key(URL(filePath: destination)) == WorktreeGroupPath.key(root.appending(path: name))
    }
}

/// The folder of a subagent's copy of a workspace of a folder of several repositories, which the
/// `worktree-create` hook fills with a copy of each project.
package enum GroupCopyFolder {
    /// The projects' copies on disk: the folder itself when it is a git work tree, then each folder on its
    /// first level that is one, links left out.
    package static func projectCopies(in folder: URL) -> [URL] {
        let files = FileManager.default
        let path = folder.path(percentEncoded: false)
        var copies: [URL] = []
        for name in ((try? files.contentsOfDirectory(atPath: path)) ?? []).sorted() {
            let entry = folder.appending(path: name, directoryHint: .isDirectory)
            var info = stat()
            guard lstat(entry.path(percentEncoded: false), &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
                hasGit(entry)
            else { continue }
            copies.append(entry)
        }
        return (hasGit(folder) ? [folder] : []) + copies
    }

    /// Removes the folder of a copy whose projects' copies are gone, when nothing but the hook's links is
    /// left in it; a folder without git is no worktree that git removes.
    ///
    /// - Returns: False when it holds anything else, which keeps it; true when it is gone.
    /// - Throws: The error of removing a link or the folder.
    static func removeIfOnlyLinks(_ folder: URL) throws -> Bool {
        let files = FileManager.default
        let path = folder.path(percentEncoded: false)
        var info = stat()
        guard lstat(path, &info) == 0 else { return true }
        let names = try files.contentsOfDirectory(atPath: path)
        let links = names.filter { name in
            var info = stat()
            return lstat(folder.appending(path: name).path(percentEncoded: false), &info) == 0
                && (info.st_mode & S_IFMT) == S_IFLNK
        }
        guard links.count == names.count else { return false }
        // Removing a link never touches what it points to.
        for name in links {
            try files.removeItem(atPath: folder.appending(path: name).path(percentEncoded: false))
        }
        try files.removeItem(atPath: path)
        return true
    }

    private static func hasGit(_ folder: URL) -> Bool {
        var info = stat()
        return lstat(folder.appending(path: ".git").path(percentEncoded: false), &info) == 0
    }
}

/// What a worktree's gitdir holds for Drakkar, kept for the folder of a workspace of several repositories
/// whose root is no repository: the snapshot and record of its synced files and the note of its copied
/// `.drakkar/workspace/`.
///
/// The folder has no gitdir, so the notes live hidden in it: they go to the trash and come back with it.
package enum PlainWorkspaceNotes {
    /// The notes' folder name inside the workspace's folder.
    package static let name = ".drakkar-notes"

    /// `<folder>/.drakkar-notes` for a folder git does not hold, `nil` for any worktree or checkout.
    package static func folder(of workspace: URL) -> URL? {
        var info = stat()
        guard lstat(workspace.appending(path: ".git").path(percentEncoded: false), &info) != 0 else { return nil }
        return workspace.appending(path: name, directoryHint: .isDirectory)
    }

    /// `name` in the notes of `workspace`, the folder made first; `nil` for a folder git holds.
    static func file(_ name: String, of workspace: URL) throws -> URL? {
        guard let notes = folder(of: workspace) else { return nil }
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        return notes.appending(path: name)
    }

    /// Removes from the folder of a workspace without git what Drakkar put there, before the folder goes: the
    /// synced files at `roots`, the copied entries of the root (``PlainRootCopies``) and the `.drakkar/workspace/` it
    /// copied with the `.drakkar` left empty, each when unchanged, then the notes.
    ///
    /// - Parameters:
    ///   - workspace: The workspace's folder.
    ///   - roots: The synced roots its record took; empty when they hold edits not carried, which stay.
    /// - Throws: The first error of removing one; the others go all the same.
    static func removeOwnCopies(in workspace: URL, roots: [String]) throws {
        guard let notes = folder(of: workspace) else { return }
        let files = FileManager.default
        var paths = (roots + PlainRootCopies.unchanged(in: workspace)).map { workspace.appending(path: $0) }
        let holdsCopiedFolder = holdsCopiedDrakkarFolder(workspace, notes: notes)
        if holdsCopiedFolder { paths.append(DrakkarFolder.entry(in: workspace)) }
        var failure: (any Error)?
        for path in paths + [notes] {
            var info = stat()
            guard lstat(path.path(percentEncoded: false), &info) == 0 else { continue }
            do {
                try files.removeItem(at: path)
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
        if holdsCopiedFolder { try DrakkarFolder.removeHolderIfEmpty(in: workspace) }
    }

    private static func holdsCopiedDrakkarFolder(_ workspace: URL, notes: URL) -> Bool {
        let copied = notes.appending(path: GitWorktreeManager.copiedFolderFile)
        guard let data = FileManager.default.contents(atPath: copied.path(percentEncoded: false)),
            let recorded = try? JSONDecoder().decode([String: String].self, from: data)
        else { return false }
        return DrakkarFolder.contents(in: workspace) == recorded
    }
}
