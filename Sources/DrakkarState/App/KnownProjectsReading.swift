import DrakkarModel
import Foundation

@MainActor
protocol KnownProjectsReading: AnyObject {
    var all: [Project] { get }
    func knownProject(at root: URL) -> Project?
    func projectRoot(ofPlaceAt path: String, on host: HostID?) -> URL?
    func placePath(ofProjectAt root: URL, on host: HostID?) -> String?
}

extension KnownProjects: KnownProjectsReading {}

@MainActor
protocol KnownProjectsApp: AnyObject {
    var knownProjectsList: any KnownProjectsReading { get }
}

extension AppStore: KnownProjectsApp {
    var knownProjectsList: any KnownProjectsReading { knownProjects }
}
