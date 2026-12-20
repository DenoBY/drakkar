import DrakkarModel
import DrakkarProtocol
import Foundation
import Observation

/// What the workspace settings of a project take from the app: the project's saved preferences.
@MainActor
protocol WorkspaceSettingsApp: AnyObject {
    func preferences(for root: URL) -> ProjectPreferences
    func remember(_ entry: ProjectPreferences)
}

extension AppStore: WorkspaceSettingsApp {}

/// What the workspace settings of a project need from the project.
@MainActor
protocol WorkspaceSettingsStateDelegate: AnyObject {
    var isPlainRoot: Bool { get }
    var placeClient: HostClient? { get }
    var notice: ProjectNotice? { get set }
    /// Tells the project's machines that the lines every machine keeps the same changed.
    func sharedCopyListChanged()
    /// See ``WorkspaceSetups/promoteSharedDatabaseStrips()``.
    func promoteSharedDatabaseStrips()
    /// See ``WorkspaceSetups/settleSetupQuestions()``.
    func settleSetupQuestions() async
    /// See ``WorkspaceSetups/settleSetupQuestionsSoon()``.
    func settleSetupQuestionsSoon()
    /// See ``WorkspaceSetups/approveSetup(asking:)``.
    func approveSetup(asking commands: WorkspaceCommands) async
}

extension ProjectStore: WorkspaceSettingsStateDelegate {
    func sharedCopyListChanged() {
        app?.sharedFiles.settingsChanged(of: self)
    }

    func promoteSharedDatabaseStrips() {
        setups.promoteSharedDatabaseStrips()
    }

    func settleSetupQuestions() async {
        await setups.settleSetupQuestions()
    }

    func settleSetupQuestionsSoon() {
        setups.settleSetupQuestionsSoon()
    }

    func approveSetup(asking commands: WorkspaceCommands) async {
        await setups.approveSetup(asking: commands)
    }
}

extension ProjectStore {
    /// See ``WorkspaceSettingsState/workspaceFileSharing()``.
    package func workspaceFileSharing() async -> WorkspaceFileSharing {
        await settings.workspaceFileSharing()
    }

    /// See ``WorkspaceSettingsState/drakkarFolder()``.
    package func drakkarFolder() async -> DrakkarFolderFiles {
        await settings.drakkarFolder()
    }

    /// See ``WorkspaceSettingsState/keepDrakkarFolderOutOfGit()``.
    @discardableResult
    package func keepDrakkarFolderOutOfGit() async -> DrakkarFolderFiles {
        await settings.keepDrakkarFolderOutOfGit()
    }
}

/// The workspace settings of a project as its machine last told them: the files that hold them, the settings they
/// and the project's preferences make, and the count of their changes open Workspace settings reload on.
@MainActor
@Observable
package final class WorkspaceSettingsState {
    static let log = DrakkarLog(.workspaces)

    /// Counts changes of the files that hold workspace settings; open Workspace settings reload on it.
    package internal(set) var revision = 0
    /// The files of the project's workspace settings as its machine last told them (``reload()``): what
    /// ``snapshot()`` reads.
    package internal(set) var files = WorkspaceSettingsFiles()
    /// How many reads of ``files`` began, and the latest one taken: an older read that ends last does not replace a
    /// newer one.
    @ObservationIgnored private var reads = (began: 0, taken: 0)
    /// How many Workspace settings sheets of the project are open.
    ///
    /// The UI counts them as they show and close. An agent's save shows no notice while one is: the
    /// sheet shows the change itself.
    @ObservationIgnored package var openCount = 0
    /// The project whose settings these are.
    @ObservationIgnored weak var delegate: (any WorkspaceSettingsStateDelegate)?
    /// The project's copies, tabs and services.
    let model: ProjectModel
    @ObservationIgnored weak let app: (any WorkspaceSettingsApp)?

    init(model: ProjectModel, app: (any WorkspaceSettingsApp)?) {
        self.model = model
        self.app = app
    }

    /// The project's main checkout.
    var root: URL { model.project.root }

    /// The services the files are read through, over the client the project's machine is reached through now.
    var services: StoreServices { model.services }

    /// The project's saved preferences; the defaults for a store without an app.
    var preferences: ProjectPreferences {
        app?.preferences(for: root) ?? ProjectPreferences(root: root)
    }

    /// Changes what is kept about the project, starting from the saved entry.
    func updatePreferences(_ change: (inout ProjectPreferences) -> Void) {
        guard let app else { return }
        var entry = app.preferences(for: root)
        change(&entry)
        app.remember(entry)
    }

    /// See ``ProjectStore/isPlainRoot``.
    var isPlainRoot: Bool { delegate?.isPlainRoot ?? false }

    private var agents: AgentRegistry {
        services.agents
    }

    /// Reads the files of the project's workspace settings again from its machine; open Workspace settings reload
    /// when they changed.
    ///
    /// - Returns: False when the machine could not be asked: what was read before stays.
    @discardableResult
    package func reload() async -> Bool {
        do {
            _ = try await readFiles()
            return true
        } catch {
            Self.log.error("Reading the workspace settings failed", error: error)
            return false
        }
    }

    /// Reads the files of the project's workspace settings from its machine as they are now, and keeps them as
    /// ``files``.
    ///
    /// - Returns: The files read.
    /// - Throws: When the machine cannot be asked.
    func readFiles() async throws -> WorkspaceSettingsFiles {
        reads.began += 1
        let read = reads.began
        let files = try await services.workspaceSettings.files(of: root, copyListFiles: services.agents.copyListFiles)
        // Re-check after await: a read that began later may have ended first.
        guard read > reads.taken else { return files }
        reads.taken = read
        if files != self.files {
            self.files = files
            revision += 1
        }
        return files
    }

    /// Writes the project's `.drakkar/workspace/workspace.json` on its machine, then reads its settings files again.
    ///
    /// - Returns: The bytes written, `nil` when the file was deleted.
    /// - Throws: `WorkspaceFilesError`, or the machine's error.
    @discardableResult
    func writeConfig(_ write: WorkspaceConfigWrite) async throws -> Data? {
        let written = try await services.workspaceSettings.write(write, in: root)
        await reload()
        return written
    }

    /// The project's settings as its files, last read, and `preferences` make them.
    func read(preferences: ProjectPreferences) -> ProjectWorkspaceSettings {
        ProjectWorkspaceSettings.read(files, preferences: preferences, agents: agents)
    }

    /// Reads the project's setup, full setup, teardown and copy list from the repository's file, else from Drakkar,
    /// as the files were last read (``reload()``).
    package func snapshot() -> WorkspaceSettingsSnapshot {
        let preferences = self.preferences
        let settings = read(preferences: preferences)
        let approvable = settings.commandSource.approvable
        var snapshot = WorkspaceSettingsSnapshot(
            source: .drakkar,
            setup: settings.setup,
            teardown: settings.teardown,
            fullSetup: settings.fullSetup,
            copy: settings.copy,
            sync: settings.sync,
            removedPresets: settings.removedPresets,
            copyFromRepository: settings.copyFromRepository,
            repositoryCommands: nil,
            isApproved: approvable.map(preferences.approvedCommands.contains) ?? true,
            isSkipped: approvable.map(preferences.skippedCommands.contains) ?? false,
            approvable: approvable,
            origin: settings.commandSource.origin
        )
        snapshot.presets = settings.presets
        snapshot.shared = settings.shared
        snapshot.pendingShared = settings.pendingShared
        snapshot.ownList = settings.own
        snapshot.copyListFile = settings.copyListFile
        snapshot.copyListFiles = agents.copyListFiles
        let marked = snapshot.copyList.rows(marked: preferences.pendingLines)
        snapshot.pendingSync = marked.filter { $0.mode == .sync }.map(\.path)
        snapshot.pendingCopy = marked.filter { $0.mode == .copy }.map(\.path)
        snapshot.pending = settings.awaiting
        if case .repository(let commands) = settings.commandSource {
            snapshot.source = .repoFile
            snapshot.repositoryCommands = commands
        }
        if let approvable, !snapshot.waitsForNewText, !snapshot.isApproved, !snapshot.isSkipped {
            snapshot.changedScripts = approvable.changedFiles(since: preferences.approvedCommands)
        }
        return snapshot
    }

    /// The files of `.drakkar/workspace/` that changed since the user last approved commands of this project.
    func changedFiles(of commands: WorkspaceCommands) -> [String] {
        commands.changedFiles(since: preferences.approvedCommands)
    }

    /// True when `commands`, as a question showed them, are the texts that need approval now, whatever the scripts.
    ///
    /// Run on a replaced text must not approve it: an agent saving that text again would then pass without Allow.
    /// One about scripts that changed since does approve what it showed: the next question names what changed.
    func holdsTexts(of commands: WorkspaceCommands) -> Bool {
        guard let current = snapshot().approvable else { return false }
        return current.setup == commands.setup && current.teardown == commands.teardown
            && current.fullSetup == commands.fullSetup
    }

    /// True when the project's workspaces are set up, so New workspace makes one without asking first.
    package var isSetUp: Bool {
        ProjectWorkspaceSettings.isSetUp(files, preferences: preferences)
    }

    /// True when a new workspace would copy a `.env` that points at main's database and nothing
    /// sets up its own: no setup, a `.env` file (`.env`, `.env.local`, …) on the copy list with a
    /// database key in it, not dismissed.
    package var sharedDatabaseWarning: Bool {
        let settings = snapshot()
        // The machine reads the root's `.env` files with the workspace settings, again when one of them changes.
        return SharedDatabaseWarning.applies(
            hasSetup: settings.setup != nil,
            copy: settings.copy,
            databaseEnvFiles: files.databaseEnvFiles,
            dismissed: preferences.hideSharedDatabaseWarning
        )
    }
}
