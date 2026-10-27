import DrakkarCore
import Foundation
import os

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
    /// The root's own setup and approvals, run in the workspace's folder after the projects'.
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
    /// The one block of ports every project shares, as their markers keep it; `nil` when none was free.
    package var ports: PortBlock?
    /// The workspace's folder: what the root's own copy did when the root is a repository, and the root's
    /// setup.
    package var root: CreatedWorkspace
    /// Every chosen project but the root's own, with what its copy and setup did, in the order added.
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
/// guard refuses it. The agent files and `.drakkar/` are not linked: each workspace takes its own copy.
package enum RootFileLinks {
    private static let log = Logger(subsystem: "dev.drakkar", category: "worktree")

    /// Names never linked: git's folder, Finder's file, the agents' files and Drakkar's folder.
    static var ownNames: Set<String> {
        Set([".git", ".DS_Store", DrakkarFolder.name] + AgentFileSet.all.flatMap(\.roots))
    }

    /// Links each entry of `root` that `folder` lacks into it, by the same name.
    ///
    /// - Parameters:
    ///   - root: The folder of several repositories.
    ///   - folder: A workspace's folder.
    ///   - leaving: Folders never linked: every project of the root and the workspace location.
    /// - Returns: The names that could not be linked, with why.
    @discardableResult
    package static func link(root: URL, into folder: URL, leaving: [URL]) -> [FailedCopy] {
        let files = FileManager.default
        let names: [String]
        do {
            names = try files.contentsOfDirectory(atPath: root.path(percentEncoded: false))
        } catch {
            return [FailedCopy(path: root.path(percentEncoded: false), reason: error.localizedDescription)]
        }
        let left = leaving.map(WorktreeGroupPath.key)
        var failures: [FailedCopy] = []
        for name in names.sorted() where !ownNames.contains(name) {
            let source = root.appending(path: name)
            let sourceKey = WorktreeGroupPath.key(source)
            // A project, the location or a folder holding it: never reached through a link.
            guard !left.contains(where: { $0 == sourceKey || $0.hasPrefix(sourceKey) }) else { continue }
            let target = folder.appending(path: name).path(percentEncoded: false)
            // lstat: a dangling link is still there.
            var info = stat()
            guard lstat(target, &info) != 0 else { continue }
            do {
                try files.createSymbolicLink(atPath: target, withDestinationPath: source.path(percentEncoded: false))
            } catch {
                failures.append(FailedCopy(path: name, reason: error.localizedDescription))
            }
        }
        return failures
    }

    /// Removes the links ``link(root:into:leaving:)`` made in `folder`, and nothing else.
    package static func unlink(root: URL, in folder: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        for name in names where isLink(name, in: folder, root: root) {
            do {
                try FileManager.default.removeItem(atPath: folder.appending(path: name).path(percentEncoded: false))
            } catch {
                log.error("Removing a link to the root failed: \(String(describing: error), privacy: .private)")
            }
        }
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
