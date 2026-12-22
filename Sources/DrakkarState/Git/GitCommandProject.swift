import DrakkarModel
import DrakkarServices
import Foundation

/// What a git command of a project needs of it: where it runs, what runs it, and the reading after it.
@MainActor
package protocol GitCommandProject: AnyObject {
    var project: Project { get }
    var gitClient: any GitClient { get }
    func refreshGit() async
}

/// What a git window of a project needs of it besides its commands: the name its title ends with.
@MainActor
package protocol GitWindowProject: GitCommandProject {
    var repositoryName: String? { get }
}

extension ProjectStore: GitWindowProject {
    package var gitClient: any GitClient { services.git }
    package var gitFetcher: RepositoryFetcher { services.fetcher }
}

/// A project whose git work shows in the corner of the status bar.
@MainActor
package protocol GitActivityProject: AnyObject {
    var project: Project { get }
    var windowApp: (any ProjectWindowApp)? { get }
    /// The machine the project's git runs on; `nil` once the app is gone.
    var activityMachine: ActivityMachine? { get }
}

extension ProjectStore: GitActivityProject {
    package var activityMachine: ActivityMachine? { windowApp?.activitiesApp.activityMachine(of: self) }
}
