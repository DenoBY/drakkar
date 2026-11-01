import DrakkarCore
import DrakkarState
import Foundation

/// An agent's state notice in a window's stack, as scenarios check it.
struct ScenarioAgentNotice {
    let id: UUID
    let tabID: UUID?
    let kind: AgentStateNotice.Kind
    /// The body of its macOS banner: `Finished`, what the agent asks.
    let body: String
}

/// The notices of the windows' stacks by kind, as scenarios check them.
extension AppStore {
    /// The agent state notices in the windows' stacks, newest first.
    var notices: [ScenarioAgentNotice] {
        noticeCenter.stacks.values.joined()
            .sorted { $0.updatedAt > $1.updatedAt }
            .compactMap { notice in
                guard case .agent(let state) = notice.content else { return nil }
                return ScenarioAgentNotice(id: notice.id, tabID: notice.source.tab, kind: state.kind, body: state.body)
            }
    }

    /// The workspace settings notices in the windows' stacks.
    var workspaceNotices: [WorkspaceNotice] {
        noticeCenter.stacks.values.joined().compactMap { notice in
            if case .workspace(let shown) = notice.content { shown } else { nil }
        }
    }

    /// The newest hook server notice in a window's stack.
    var hookNotice: HookServerNotice.Kind? {
        noticeCenter.stacks.values.joined().compactMap { notice in
            if case .hookServer(let kind) = notice.content { kind } else { nil }
        }.last
    }
}
