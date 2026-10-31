import DrakkarCore
import DrakkarServices
import Foundation
import os

/// A notice about a project's workspace settings, shown in the window of the project.
///
/// `✻ Workspaces set up · backend` with Show and Undo after an agent saved them; `Workspaces of
/// drakkar aren’t set up` after `create_workspaces` made workspaces in a project never set up; or a
/// follow-up saying an Undo could not be done.
package struct WorkspaceNotice: Identifiable, Sendable, Hashable {
    package enum Kind: Sendable, Hashable {
        /// An agent saved the settings with `save_workspace_settings`: Show opens Workspace settings,
        /// where its setup and teardown wait for Allow; Undo reverts the change, an
        /// ``AgentWorkspaceSettingsChange`` id.
        case agentSaved(change: UUID)
        /// Workspaces were made in a project never set up: the usual heavy untracked folders and files
        /// they did not get.
        case notSetUp(notCopied: [NotCopiedEntry])
        /// An Undo that could not be done; it offers only Show.
        case undoFailed
    }

    package let id: UUID
    /// The window of the project.
    package let windowID: UUID
    /// Root of the project whose settings the notice is about; Show opens its Workspace settings.
    package let project: URL
    /// The agent the notice is about, whose mark it shows; `nil` for none.
    package let agent: AgentKind?
    package let kind: Kind
    package let title: String
    /// `backend · main`; `look at it again` on a follow-up; `login-form and checkout were made without setup.`
    /// on ``Kind/notSetUp(notCopied:)``, shown in place of the "Not copied" line when it lists nothing.
    package let detail: String

    package init(
        id: UUID = UUID(),
        windowID: UUID,
        project: URL,
        agent: AgentKind?,
        kind: Kind,
        title: String,
        detail: String
    ) {
        self.id = id
        self.windowID = windowID
        self.project = project
        self.agent = agent
        self.kind = kind
        self.title = title
        self.detail = detail
    }
}

/// The workspace settings kept on this Mac that an agent's save may change, as one value to compare
/// and put back.
struct WorkspaceSettingsFields: Sendable, Hashable {
    var setupCommand: String?
    var teardownCommand: String?
    var fullSetupCommand: String?
    var pendingCommands: PendingWorkspaceCommands?
    var copyPaths: [String]?
    var syncPaths: [String]?
    var removedPresets: [String]
    var pendingSyncPaths: [String]
    var commandsCheckScripts: Bool

    init(_ preferences: ProjectPreferences) {
        setupCommand = preferences.setupCommand
        teardownCommand = preferences.teardownCommand
        fullSetupCommand = preferences.fullSetupCommand
        pendingCommands = preferences.pendingCommands
        copyPaths = preferences.copyPaths
        syncPaths = preferences.syncPaths
        removedPresets = preferences.removedPresets
        pendingSyncPaths = preferences.pendingSyncPaths
        commandsCheckScripts = preferences.commandsCheckScripts
    }

    /// Writes these fields into `preferences`, leaving the rest as it is.
    func apply(to preferences: inout ProjectPreferences) {
        preferences.setupCommand = setupCommand
        preferences.teardownCommand = teardownCommand
        preferences.fullSetupCommand = fullSetupCommand
        preferences.pendingCommands = pendingCommands
        preferences.copyPaths = copyPaths
        preferences.syncPaths = syncPaths
        preferences.removedPresets = removedPresets
        preferences.pendingSyncPaths = pendingSyncPaths
        preferences.commandsCheckScripts = commandsCheckScripts
    }
}

/// What Undo restores after an agent's save of workspace settings, with what the save left, so Undo
/// never overwrites a later change.
enum WorkspaceSettingsUndo: Sendable, Hashable {
    /// Settings kept on this Mac, before and after the save.
    case preferences(previous: WorkspaceSettingsFields, written: WorkspaceSettingsFields)
    /// `.drakkar/workspace.json` before the save (`nil` when there was none) and after it, the
    /// commands waiting in the preferences that name their author, and the synced paths marked as
    /// waiting for Allow there.
    case file(
        previous: Data?,
        written: Data,
        pendingBefore: PendingWorkspaceCommands?,
        pendingWritten: PendingWorkspaceCommands?,
        pendingSyncBefore: [String],
        pendingSyncWritten: [String]
    )
}

/// An agent's save of a project's workspace settings, for Undo.
struct AgentWorkspaceSettingsChange: Sendable, Hashable {
    let id: UUID
    /// Root of the project.
    let project: URL
    let undo: WorkspaceSettingsUndo
}

extension AppStore {
    /// How many agent saves Undo can still revert.
    static let workspaceUndoLimit = 20

    /// The workspace settings notices shown in `window`, oldest first.
    package func workspaceNotices(in window: WindowModel) -> [WorkspaceNotice] {
        workspaceNotices.filter { $0.windowID == window.id }
    }

    /// Removes a workspace settings notice: closed, faded or acted on.
    ///
    /// Its Undo is kept until newer saves push it out.
    package func dismissWorkspaceNotice(id: UUID) {
        guard workspaceNotices.contains(where: { $0.id == id }) else { return }
        workspaceNotices.removeAll { $0.id == id }
    }

    /// Undo on a notice of an agent's save: puts the settings back as they were before it, unless they
    /// changed since; a failure gets a follow-up.
    package func undoWorkspaceSettings(_ notice: WorkspaceNotice) async {
        dismissWorkspaceNotice(id: notice.id)
        guard case .agentSaved(let change) = notice.kind else { return }
        do {
            try await revertWorkspaceSettings(change)
        } catch {
            Self.workspaceNoticeLog.error(
                "Workspace settings undo failed: \(String(describing: error), privacy: .private)"
            )
            let changed: Bool
            if case WorkspaceFilesError.changedMeanwhile = error { changed = true } else { changed = false }
            showWorkspaceNotice(
                WorkspaceNotice(
                    windowID: notice.windowID,
                    project: notice.project,
                    agent: notice.agent,
                    kind: .undoFailed,
                    title: changed
                        ? "Couldn’t undo: it changed since"
                        : "Couldn’t undo: \(WorkspaceConfig.relativePath) could not be written",
                    detail: "look at it again"
                )
            )
        }
    }

    /// Shows `notice` in its window; an older notice of an agent's save in the same project goes, as
    /// its Undo would find the settings changed since, and so does its "aren’t set up": the save set it up.
    func showWorkspaceNotice(_ notice: WorkspaceNotice) {
        if case .agentSaved = notice.kind {
            workspaceNotices.removeAll { old in
                switch old.kind {
                case .agentSaved, .notSetUp: PathKey.normalized(old.project) == PathKey.normalized(notice.project)
                case .undoFailed: false
                }
            }
        }
        workspaceNotices.append(notice)
    }

    /// Takes away the "aren’t set up" notice of the project `entry` is about once `entry` sets it up:
    /// Done in Workspace settings, Nothing to set up, or an agent's save on this Mac.
    func dropNotSetUpNotice(of entry: ProjectPreferences) {
        let key = PathKey.normalized(entry.root)
        let isNotice = { (notice: WorkspaceNotice) in
            guard case .notSetUp = notice.kind else { return false }
            return PathKey.normalized(notice.project) == key
        }
        // Reads the disk: only while such a notice is up.
        guard workspaceNotices.contains(where: isNotice),
            ProjectWorkspaceSettings.isSetUp(project: entry.root, preferences: entry, agents: services.agents)
        else { return }
        workspaceNotices.removeAll(where: isNotice)
    }

    /// Shows "Workspaces of … aren’t set up" after `agent` made workspaces in `project` never set up.
    ///
    /// Once per project while Drakkar runs: answered, closed or faded, it does not come back until a
    /// restart, while the project is still not set up.
    ///
    /// - Parameters:
    ///   - project: The project the workspaces were made in, or a project of a folder of several repositories
    ///     they took.
    ///   - shown: The project whose window shows the notice, the folder of `project`; `nil` for `project`.
    ///   - agent: The agent that made them.
    ///   - made: The names of the new workspaces, such as `login-form`.
    ///   - notCopied: What they did not get.
    func showNotSetUp(
        _ project: ProjectStore,
        in shown: ProjectStore? = nil,
        agent: AgentKind,
        made: [String],
        notCopied: [NotCopiedEntry]
    ) {
        guard let window = window(of: shown ?? project),
            notSetUpNoticed.insert(PathKey.normalized(project.project.root)).inserted
        else { return }
        showWorkspaceNotice(
            WorkspaceNotice(
                windowID: window.id,
                project: project.project.root,
                agent: agent,
                kind: .notSetUp(notCopied: notCopied),
                title: "Workspaces of \(project.project.name) aren’t set up",
                detail: "\(Self.listed(made)) \(made.count == 1 ? "was" : "were") made without setup."
            )
        )
    }

    /// `login-form`, `login-form and checkout`, `login-form, checkout and search`.
    private static func listed(_ names: [String]) -> String {
        guard let last = names.last, names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }

    /// Keeps an agent's save of the workspace settings of the project at `root` for a later Undo.
    ///
    /// - Returns: The change's id, for the notice.
    func rememberWorkspaceSettings(_ undo: WorkspaceSettingsUndo, in root: URL) -> UUID {
        let change = AgentWorkspaceSettingsChange(id: UUID(), project: root, undo: undo)
        workspaceSettingsChanges.append(change)
        if workspaceSettingsChanges.count > Self.workspaceUndoLimit {
            workspaceSettingsChanges.removeFirst(workspaceSettingsChanges.count - Self.workspaceUndoLimit)
        }
        return change.id
    }

    /// Puts back what the change `id` replaced; a change already undone or pushed out does nothing.
    ///
    /// - Throws: `WorkspaceFilesError.changedMeanwhile` when the settings are no longer as the agent
    ///   left them; other `WorkspaceFilesError`s when the file cannot be written.
    func revertWorkspaceSettings(_ id: UUID) async throws {
        guard let change = workspaceSettingsChanges.first(where: { $0.id == id }) else { return }
        let root = change.project
        switch change.undo {
        case .preferences(let previous, let written):
            var entry = preferences(for: root)
            // The user's Ignore on this Mac takes a mark off meanwhile: not a change Undo refuses over.
            var now = WorkspaceSettingsFields(entry)
            now.pendingSyncPaths = written.pendingSyncPaths
            guard now == written else { throw WorkspaceFilesError.changedMeanwhile }
            let marks = Self.syncMarksUndone(
                entry.pendingSyncPaths,
                before: previous.pendingSyncPaths,
                written: written.pendingSyncPaths
            )
            previous.apply(to: &entry)
            entry.pendingSyncPaths = marks
            remember(entry)
        case .file(let previous, let written, let pendingBefore, let pendingWritten, let syncBefore, let syncWritten):
            try await WorkspaceFiles.restoreConfig(previous, in: root, expecting: written)
            // Read after the await: the user may have allowed the commands or the paths meanwhile, which stays.
            let kept = preferences(for: root)
            var entry = kept
            if entry.pendingCommands == pendingWritten { entry.pendingCommands = pendingBefore }
            entry.pendingSyncPaths = Self.syncMarksUndone(
                entry.pendingSyncPaths,
                before: syncBefore,
                written: syncWritten
            )
            if entry != kept { remember(entry) }
        }
        workspaceSettingsChanges.removeAll { $0.id == id }
        if let project = project(at: root) {
            project.setupCommand = preferences(for: root).setupCommand
            project.workspaceConfigRevision += 1
        }
    }

    /// The marks of synced paths waiting for Allow after Undo of an agent's save: those before it while the
    /// marks are still as the save left them, else the marks now, which the user's Allow or Ignore changed.
    private static func syncMarksUndone(_ marks: [String], before: [String], written: [String]) -> [String] {
        marks == written ? before : marks
    }

    private static let workspaceNoticeLog = Logger(subsystem: "dev.drakkar", category: "worktree")
}
