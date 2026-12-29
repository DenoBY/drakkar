import DrakkarModel
import DrakkarProtocol
import Foundation
import Observation

/// Tells this Mac's host the projects the window lists: which there are, their names and which are open, for the
/// clients that start work on this Mac from elsewhere (`projects.tell`).
@MainActor
final class ProjectsTelling {
    private let client: HostClient
    private let knownProjects: KnownProjects
    private let appWindows: AppWindows
    private let agentPrograms: AgentPrograms
    private let scratch: ScratchStore
    private let changed: AsyncStream<Void>.Continuation
    private let changes: AsyncStream<Void>

    private static let log = DrakkarLog(.system)

    init(
        client: HostClient,
        knownProjects: KnownProjects,
        appWindows: AppWindows,
        agentPrograms: AgentPrograms,
        scratch: ScratchStore
    ) {
        self.client = client
        self.knownProjects = knownProjects
        self.appWindows = appWindows
        self.agentPrograms = agentPrograms
        self.scratch = scratch
        (changes, changed) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    isolated deinit { changed.finish() }

    func start() -> Task<Void, Never> {
        watch()
        changed.yield()
        let (host, changes) = (HostProjects(client: client), changes)
        return Task { [weak self] in
            var told: WindowProjects?
            for await _ in changes {
                guard let projects = self?.projects else { return }
                guard projects != told else { continue }
                do throws(HostError) {
                    try await host.tell(projects)
                    told = projects
                } catch {
                    Self.log.error("This Mac's host did not take the projects", error: error)
                }
            }
        }
    }

    private var projects: WindowProjects {
        let open = Set(appWindows.projects.map { PathKey.normalized($0.project.root) })
        return WindowProjects(
            projects: knownProjects.all.lastOpenedFirst.filter { !$0.livesOnServers }.map { project in
                WindowProjects.Entry(
                    id: project.projectId,
                    name: project.name,
                    path: project.root,
                    lastOpened: project.lastOpened,
                    isOpen: open.contains(PathKey.normalized(project.root))
                )
            },
            agents: agentPrograms.installed,
            scratch: scratch.sessionsOfThisMac.map { kept in
                WindowProjects.ScratchSession(
                    session: AgentSession(agent: kept.agent, id: kept.id),
                    folder: kept.folder
                )
            }
        )
    }

    private func watch() {
        withObservationTracking {
            _ = projects
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.changed.yield()
                self?.watch()
            }
        }
    }
}
