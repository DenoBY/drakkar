import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import Foundation

@MainActor
protocol FilesProject: FilesPlace, FileSendProject {
    var mainName: String { get }
    func workspace(at path: URL) -> WorkspaceModel?
    func workspace(of tab: TabModel) -> WorkspaceModel
    var isPlaceLive: Bool { get }
    var excludedFolders: ExcludedFolders { get }
    var workspaceGroups: [WorkspaceGroup] { get }
    func nestedWorktrees(in copy: URL) -> [String]
    var filesView: any FilesView { get }
    var filesTabs: any FilesTabs { get }
    var settingsApp: (any ProjectSettingsApp)? { get }
    var filesPlaces: [any FilesPlace] { get }
    func askSelected(_ code: AskCode?, in copy: URL)
    func conflictMerge(
        _ path: String,
        of operation: GitOperation,
        in copy: URL
    ) async throws(ConflictMergeFailure) -> ConflictMerge
    @discardableResult
    func applyConflictMerge(_ merge: ConflictMerge, text: String) async -> String?
}

extension ProjectStore: FilesProject {
    var isPlaceLive: Bool { places.isLive }
    var filesView: any FilesView { viewState }
    var filesTabs: any FilesTabs { tabState }
    var settingsApp: (any ProjectSettingsApp)? { app?.settingsApp }
    var filesPlaces: [any FilesPlace] { placeGroup }
}

@MainActor
protocol FilesPlace: FileSendPlace {
    var model: ProjectModel { get }
    var place: ProjectPlace { get }
    var filesMachines: (any FilesMachines)? { get }
}

extension ProjectStore: FilesPlace {
    var filesMachines: (any FilesMachines)? { app?.machinesApp.machines }
}

@MainActor
protocol FilesMachines: AnyObject {
    var thisMac: Machine { get }
    var reached: [String: ServerReach] { get }
    func serverName(of id: HostID) -> String?
}

extension MachineStore: FilesMachines {}

@MainActor
protocol FilesView: AnyObject {
    var mode: WorkMode { get }
    var isInboxOpen: Bool { get }
    func show(_ mode: WorkMode)
    var panels: TabPanels { get set }
    var isFilesPanelShown: Bool { get }
    func showFilesPanel()
}

extension ProjectViewState: FilesView {}

@MainActor
protocol FilesTabs: AnyObject {
    func addFileTab(id: UUID, copy: URL, title: String, after: UUID?)
    func removeFileTab(id: UUID)
    func activate(_ tab: TabModel)
}

extension ProjectTabs: FilesTabs {}
