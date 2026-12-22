import DrakkarModel
import Foundation

@MainActor
package protocol ProjectRowApp: AnyObject {
    var rowWindows: any ProjectRowWindows { get }
    var rowProjects: any ProjectRowProjects { get }
    var rowMachines: any ProjectRowMachines { get }
    var rowGroups: any ProjectRowGroups { get }
    var rowTrash: any ProjectRowTrash { get }
    var activities: ActivityCenter { get }
    func busyPlaces(in project: ProjectStore) -> [BusyPlace]
}

extension AppStore: ProjectRowApp {
    package var rowWindows: any ProjectRowWindows { appWindows }
    package var rowProjects: any ProjectRowProjects { knownProjects }
    package var rowMachines: any ProjectRowMachines { machines }
    package var rowGroups: any ProjectRowGroups { workspaceGroups }
    package var rowTrash: any ProjectRowTrash { projectTrash }
}

@MainActor
package protocol ProjectRowWindows: AnyObject {
    func project(at root: URL) -> ProjectStore?
    func closeProject(_ project: ProjectStore)
}

extension AppWindows: ProjectRowWindows {}

@MainActor
package protocol ProjectRowProjects: AnyObject {
    var groupNames: [String] { get }
    func knownProject(at root: URL) -> Project?
    func serverOnlyHost(ofProjectAt root: URL) -> HostID?
    func moveKnownProject(_ root: URL, toGroup group: String?)
    @discardableResult
    func removeKnownProject(_ root: URL, noticeIn window: NoticeWindow?) -> RemovedProject?
}

extension KnownProjects: ProjectRowProjects {}

@MainActor
package protocol ProjectRowMachines: AnyObject {
    func serverName(of id: HostID) -> String?
    func shownPath(_ path: URL, on host: HostID?) -> String
}

extension MachineStore: ProjectRowMachines {}

@MainActor
package protocol ProjectRowGroups: AnyObject {
    func workspaceGroups(of root: URL) -> [WorkspaceGroup]
}

extension AppWorkspaceGroups: ProjectRowGroups {}

@MainActor
package protocol ProjectRowTrash: AnyObject {
    func projectTrashFacts(of root: URL) async -> ProjectTrashFacts?
    func countSizes(of facts: ProjectTrashFacts) async -> ProjectTrashFacts
    @discardableResult
    func moveProjectToTrash(_ facts: ProjectTrashFacts, noticeIn window: NoticeWindow?) -> RemovedProject?
}

extension ProjectTrash: ProjectRowTrash {}
