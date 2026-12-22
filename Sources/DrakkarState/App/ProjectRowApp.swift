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

extension ProjectRowApp {
    /// Tells whether the project at `root` can go to the Trash now, or be deleted on its server.
    ///
    /// - Parameters:
    ///   - root: The project's folder.
    ///   - server: The server's name for a project that lives only there.
    ///   - machines: The machine list, which knows whether the server answers.
    /// - Returns: Why it cannot; `nil` when it can.
    package func removalRefusal(ofProjectAt root: URL, onlyOn server: String?, machines: MachinesModel?) -> String? {
        if let server, machines?.machine(named: server)?.health.isReachable != true {
            return "\(server) is offline"
        }
        if let open = rowWindows.project(at: root), !open.setups.running.isEmpty || !open.setups.runningFull.isEmpty {
            return "Its setup is running; try again once it ends"
        }
        // The user's own work on it that can still be stopped, such as Add to or a Move of its workspace: the purge
        // would pull the folder from under it.
        let name = rowProjects.knownProject(at: root)?.name
        if let name,
            let running = activities.activities.first(where: {
                $0.place == name && $0.starter == .user && $0.cancel != nil
            })
        {
            return "\(running.title) runs; try again once it ends"
        }
        if !rowGroups.workspaceGroups(of: root).isEmpty {
            return "Delete its workspaces of several repositories first"
        }
        return nil
    }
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
