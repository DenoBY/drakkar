import Foundation

@MainActor
package protocol ProjectRowApp: AnyObject {
    var appWindows: AppWindows { get }
    var knownProjects: KnownProjects { get }
    var machines: MachineStore { get }
    var activities: ActivityCenter { get }
    var workspaceGroups: AppWorkspaceGroups { get }
    var projectTrash: ProjectTrash { get }
    func busyPlaces(in project: ProjectStore) -> [BusyPlace]
}

extension AppStore: ProjectRowApp {}
