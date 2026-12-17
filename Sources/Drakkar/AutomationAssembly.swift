import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import Foundation

/// Builds the automations' services of a data folder, for the app and its harnesses alike.
enum AutomationAssembly {
    /// The launchd job of the background program, and whether this process keeps it.
    struct Job {
        var agent: AutomationLaunchAgent
        /// The program the job starts.
        var program: String
        /// Runs the program.
        var processes: any ProcessRunner
        var ownsJob: Bool
        var isFromApp: Bool
        var usesStandardFolder: Bool
    }

    /// The services over `folder`, whose automations and Inbox this Mac's host serves.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's data folder.
    ///   - client: The client of this Mac's host.
    ///   - home: The user's home folder.
    ///   - connections: The folder's connections.
    ///   - job: The background program's job.
    ///   - openInBrowser: Opens a sign-in's page.
    /// - Returns: The services.
    static func services(
        folder: AppSupportFolder,
        thisMac client: HostClient,
        home: URL,
        connections: ConnectionServices,
        job: Job,
        openInBrowser: @escaping @Sendable (URL) async -> Bool = { _ in false }
    ) -> AutomationServices {
        AutomationServices(
            folder: folder,
            host: HostAutomations(client: client),
            inbox: HostInbox(client: client),
            connections: connections,
            background: AutomationBackgroundControl(
                agent: job.agent,
                ownsJob: job.ownsJob,
                processes: job.processes,
                program: job.program
            ),
            launchAgent: job.agent,
            isFromApp: job.isFromApp,
            usesStandardFolder: job.usesStandardFolder,
            agentChanges: AgentChangeLog(folder: folder),
            toldChanges: AutomationChangeLog(folder: folder),
            sessionFolder: AutomationSessionFolder(folder: folder),
            home: home,
            openInBrowser: openInBrowser
        )
    }
}
