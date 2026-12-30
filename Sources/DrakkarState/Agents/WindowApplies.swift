import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import Foundation

@MainActor
protocol WindowAppliesApp: AnyObject {
    var appWindows: AppWindows { get }
    var knownProjects: KnownProjects { get }
    var scratch: ScratchStore { get }
    var inbox: InboxStore { get }
    var inboxPanes: InboxPanes { get }
    var agentPrograms: AgentPrograms { get }
    var devices: DevicesStore { get }
    func place(ofAgent agentID: String) -> AppStore.AgentPlace?
}

extension AppStore: WindowAppliesApp {}

@MainActor
final class WindowApplies {
    typealias Outcome = WorkspaceToolApplied.Outcome

    private let client: HostClient
    private weak var app: (any WindowAppliesApp)?
    private var taken: Set<UUID> = []

    static let log = DrakkarLog(.agents)

    init(client: HostClient, app: any WindowAppliesApp) {
        self.client = client
        self.app = app
    }

    func start() -> Task<Void, Never> {
        let deliveries = client.follow([.agentStarts], afterLag: .whereItStopped)
        return Task {
            for await delivery in deliveries { take(delivery) }
        }
    }

    private func take(_ delivery: EventDelivery) {
        guard case .event(let event) = delivery, case .windowApply(let asked) = event.body,
            asked.client == client.connectionID.uuidString, taken.insert(asked.apply.id).inserted
        else { return }
        Task {
            guard let outcome = await outcome(of: asked.apply) else { return }
            await report(WorkspaceToolApplied(id: asked.apply.id, outcome: outcome))
        }
    }

    private func report(_ applied: WorkspaceToolApplied) async {
        do {
            _ = try await client.call(.agentApplied, applied)
        } catch {
            Self.log.error("This Mac's host did not take what came of its ask", error: error)
        }
    }

    private func outcome(of apply: WorkspaceToolApply) async -> Outcome? {
        guard let app else { return nil }
        switch apply {
        case .beginAgent(let begin): return await self.begin(begin, in: app)
        case .closeChat(let close): return .chatClosed(closeChat(of: close.agentID, in: app))
        case .tellDelete(let tell): return await toldDelete(tell, in: app)
        case .actOnSetup(let act):
            let project = app.appWindows.project(at: act.project)
            return .setupActedOn(project?.act(act.action, onSetupAt: act.workspace, by: act.device) ?? false)
        case .runSetup, .addProject, .createTrial, .createChildren: return nil
        }
    }

    private func closeChat(of agentID: String, in app: any WindowAppliesApp) -> Bool {
        if let tab = app.scratch.tabs.first(where: { $0.pane?.agentID == agentID }) {
            app.scratch.close(tab)
            return true
        }
        if let pane = app.inboxPanes.allPanes.first(where: { $0.agentID == agentID }),
            let item = app.inboxPanes.item(of: pane)
        {
            app.inboxPanes.end(ofItem: item)
            return true
        }
        guard let place = app.place(ofAgent: agentID) else { return false }
        if place.tab.orderedPanes.count == 1 {
            place.project.tabState.close(place.tab, answer: .stop)
        } else {
            place.project.tabState.removePane(place.pane, from: place.tab)
        }
        return true
    }
}
