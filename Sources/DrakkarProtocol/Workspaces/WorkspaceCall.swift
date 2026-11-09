import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of the `workspace.*` group: the projects' workspaces on the host's machine and their settings.
///
/// The method is `workspace.<case>`; its params are the call itself. Paths are the host's.
package enum WorkspaceCall: Codable, Hashable, Sendable {
    /// The files of a project's workspace settings (``WorkspaceSettingsFiles``).
    case settingsGet(project: URL, copyListFiles: [String])
    /// Writes a project's `.drakkar/workspace/workspace.json` while it holds what the write expects; the answer is
    /// the bytes written.
    case settingsSave(project: URL, write: WorkspaceConfigWrite)
    /// What a repository's `info/exclude` says of `.drakkar/workspace/` (``ExcludedDrakkarFolder``).
    case excludeGet(excludeFile: URL)
    /// Edits a repository's `info/exclude`.
    case excludeEdit(excludeFile: URL, edit: ExcludeEdit)
    /// What each copy pattern finds in a project's main checkout, by pattern.
    case copyMatches(project: URL, patterns: [String])
    /// The files under a project's `.drakkar/workspace/`; the answer is on a stream.
    case drakkarFolderFiles(project: URL)
    /// Where a project's workspaces live (``WorktreeLayout``); the host counts the project's blocks of ports from
    /// then on.
    case layout(project: URL, root: URL?, legacyFolder: String, isRepository: Bool)
    /// The next free `ws-N` of a project.
    case nextFreeName(project: URL, layout: WorktreeLayout, excluding: [String])
    /// The next `ws-N` free in every project of a folder of several repositories.
    case nextFreeGroupName(options: GroupWorkspaceOptions, excluding: [String])
    /// Makes a workspace's worktree and copies its files; the answer is a stream of ``WorkspaceCreationLine``.
    case create(project: URL, layout: WorktreeLayout, options: WorkspaceOptions, preferences: ProjectPreferences)
    /// Makes the worktrees of a workspace of several repositories and copies their files; the answer is a stream of
    /// ``GroupCreationLine``.
    case createGroup(options: GroupWorkspaceOptions)
    /// Adds a project to a workspace of several repositories; the answer is a ``PreparedWorkspace`` on a stream.
    case addGroupProject(project: GroupProjectOptions, group: WorkspaceGroup, place: Int)
    /// Gives blocks of ports to the worktrees whose markers have none; the answer is ``AssignedPorts``.
    case assignPorts(worktrees: [URL], project: URL, layout: WorktreeLayout)
    /// Changes a worktree's marker.
    case changeMarker(worktree: URL, change: MarkerChange)
    /// Gives the folder of a workspace of several repositories the root's own files; the answer is the
    /// ``FailedCopy`` list on a stream.
    case provideRootFiles(root: URL, folder: URL, leaving: [URL], preferences: ProjectPreferences)
    /// Links the root's files into the folder of a workspace of several repositories; the answer is the
    /// ``FailedCopy`` list on a stream.
    case linkRootFiles(root: URL, folder: URL, leaving: [URL], preferences: ProjectPreferences)

    /// The method's name.
    package var method: String {
        switch self {
        case .settingsGet: "workspace.settings.get"
        case .settingsSave: "workspace.settings.save"
        case .excludeGet: "workspace.exclude.get"
        case .excludeEdit: "workspace.exclude.edit"
        case .copyMatches: "workspace.copyMatches"
        case .drakkarFolderFiles: "workspace.drakkarFolder.files"
        case .layout: "workspace.layout"
        case .nextFreeName: "workspace.nextFreeName"
        case .nextFreeGroupName: "workspace.nextFreeGroupName"
        case .create: "workspace.create"
        case .createGroup: "workspace.createGroup"
        case .addGroupProject: "workspace.addGroupProject"
        case .assignPorts: "workspace.assignPorts"
        case .changeMarker: "workspace.marker.change"
        case .provideRootFiles: "workspace.rootFiles.provide"
        case .linkRootFiles: "workspace.rootFiles.link"
        }
    }

    /// Whether the call changes the disk: it carries a `requestKey`, and the host runs it once.
    package var changesState: Bool {
        switch self {
        case .settingsSave, .excludeEdit, .create, .createGroup, .addGroupProject, .assignPorts, .changeMarker, .provideRootFiles,
            .linkRootFiles:
            true
        case .settingsGet, .excludeGet, .copyMatches, .drakkarFolderFiles, .layout, .nextFreeName, .nextFreeGroupName:
            false
        }
    }
}

/// A line of the stream that answers a creation: what it tells while it runs, then how it ended, the stream's last.
package enum CreationLine<Event: Codable & Sendable, Outcome: Codable & Sendable, Failure: Codable & Sendable>:
    Codable, Sendable
{
    case event(Event)
    case done(Outcome)
    case failed(Failure)

    /// True for the line that ends the creation.
    package var isOutcome: Bool {
        if case .event = self { false } else { true }
    }
}

/// A line of the answer to `workspace.create`.
package typealias WorkspaceCreationLine = CreationLine<WorkspaceCreationEvent, PreparedWorkspace, WorktreeError>
/// A line of the answer to `workspace.createGroup`.
package typealias GroupCreationLine = CreationLine<GroupCreationEvent, PreparedGroup, GroupCreationError>

/// The answer to `workspace.assignPorts`: the blocks given, by worktree.
package struct AssignedPorts: Codable, Hashable, Sendable {
    package var worktree: URL
    package var ports: PortBlock

    package init(worktree: URL, ports: PortBlock) {
        self.worktree = worktree
        self.ports = ports
    }
}

/// The answer to `workspace.settings.save`.
package struct WorkspaceSettingsSaved: Codable, Hashable, Sendable {
    /// The bytes of `workspace.json` after the write, `nil` when it deleted the file.
    package var written: Data?

    package init(written: Data?) {
        self.written = written
    }
}
