import DrakkarModel
import Foundation

/// A part of Drakkar that keeps agents' requests and gives them the user's answer.
@MainActor
protocol AgentRequestPlace: AnyObject {
    associatedtype Subject

    /// Whether the request `id` about `subject` still waits.
    func waits(_ id: UUID, about subject: Subject) -> Bool
    /// Makes the change of the request `id`, only as the agent asked for it.
    func allow(_ id: UUID, about subject: Subject) async throws
    /// Forgets the request `id`; what it would change stays as it is.
    func decline(_ id: UUID, about subject: Subject) async throws
}

/// The request an answer was for is gone, or another took its place.
package struct AgentRequestGone: Error, UserFacingError {
    package let sentence = "It changed since it was shown."
}

extension AppStore {
    package func waits(_ notice: AgentRequestNotice) -> Bool {
        switch notice.subject {
        case .flowLine(let line): flows.waits(notice.id, about: line)
        case .workspaceCommands(let project): appNotices.waits(notice.id, about: project)
        case .connection(let name): connections.waits(notice.id, about: name)
        case .automation(let id): automations.waits(notice.id, about: id)
        }
    }

    /// Gives the request of `notice` the user's Allow; a failure gets a follow-up.
    package func allow(_ notice: AgentRequestNotice) async {
        await answer(notice, "allow") {
            switch notice.subject {
            case .flowLine(let line): try await flows.allow(notice.id, about: line)
            case .workspaceCommands(let project): try await appNotices.allow(notice.id, about: project)
            case .connection(let name): try await connections.allow(notice.id, about: name)
            case .automation(let id): try await automations.allow(notice.id, about: id)
            }
        }
    }

    /// Declines the request of `notice`; a failure gets a follow-up.
    package func decline(_ notice: AgentRequestNotice) async {
        await answer(notice, "decline") {
            switch notice.subject {
            case .flowLine(let line): try await flows.decline(notice.id, about: line)
            case .workspaceCommands(let project): try await appNotices.decline(notice.id, about: project)
            case .connection(let name): try await connections.decline(notice.id, about: name)
            case .automation(let id): try await automations.decline(notice.id, about: id)
            }
        }
    }

    private func answer(_ notice: AgentRequestNotice, _ action: String, _ work: () async throws -> Void) async {
        let shown = noticeCenter.firstNotice { $0 == .agentRequest(notice) }
        let window = shown.flatMap { noticeCenter.window(of: $0.id) }
        if let shown { noticeCenter.acted(on: shown.id) }
        do {
            try await work()
        } catch {
            DrakkarLog(.app).error("An agent's request was not answered", error: error, context: action)
            let isStale =
                if case FlowStoreError.changedSince = error { true } else { error is AgentRequestGone }
            noticeCenter.post(
                .agentRequest(notice.problem(action, isStale: isStale, error: error)),
                category: .projectChanged,
                from: shown?.source ?? .app,
                in: window ?? appNoticeWindow
            )
        }
    }
}

/// Where an agent asked from, for its request's notice and box.
struct AgentRequestOrigin {
    /// `drakkar · main`, or `Scratch · Regex for dates`.
    var place: String
    var window: NoticeWindow?
    var source: NoticeSource
    /// The agent's server; `nil` for this Mac.
    var machine: String?

    /// `Claude in drakkar · main`, or `Claude on dev-1`.
    func words(of agent: AgentKind) -> String {
        machine == nil
            ? (place.isEmpty ? agent.displayName : "\(agent.displayName) in \(place)")
            : "\(agent.displayName) on \(place)"
    }
}

@MainActor
protocol AgentRequestOriginApp: NoticePostingApp, ToolCallersApp {
    var scratch: ScratchStore { get }
    func noticeWindow(for project: ProjectStore) -> NoticeWindow?
}

extension AppStore: AgentRequestOriginApp {}

extension AgentRequestOriginApp {
    /// Where the agent `agent` of the pane `agentID` asks from: the window of its tab for one of a project of this Mac,
    /// the front window for an agent of Scratch and for one of the server `machine`.
    func requestOrigin(of agent: AgentKind, agentID: String?, machine: String?) -> AgentRequestOrigin {
        if let machine {
            return AgentRequestOrigin(place: machine, window: appNoticeWindow, source: .app, machine: machine)
        }
        let caller = agentID.flatMap(toolCaller(ofAgent:))
        let place = caller.map(requestPlace(of:)) ?? ""
        switch caller {
        case .project(let pane)?:
            return AgentRequestOrigin(
                place: place,
                window: noticeWindow(for: pane.project),
                source: pane.project.noticeSource(of: pane.tab, agent: agent)
            )
        case .scratch(let pane)?:
            return AgentRequestOrigin(place: place, window: appNoticeWindow, source: scratch.noticeSource(of: pane))
        case nil:
            return AgentRequestOrigin(place: place, window: appNoticeWindow, source: .app)
        }
    }

    func requestPlace(of caller: AgentToolCaller) -> String {
        let pane: AppStore.AgentPlace
        switch caller {
        case .project(let place): pane = place
        case .scratch(let pane): return scratch.tab(of: pane).map(scratch.noticeTitle(of:)) ?? ScratchStore.name
        }
        // The workspace (its branch's name), not the tab: a tab may be titled "flow: Mine".
        let workspace = pane.project.workspace(of: pane.tab)
        return "\(pane.project.project.name) · \(workspace.isMain ? pane.project.mainName : workspace.name)"
    }
}
