import DrakkarCore
import DrakkarServices
import Foundation
import os

/// A change an agent made to a flow through Drakkar's tools, shown in the window of the agent's
/// tab: `✻ claude added a check · swift test` with Allow, Show and Undo.
package struct FlowNotice: Identifiable, Sendable, Hashable {
    package let id: UUID
    /// The window of the calling agent's tab.
    package let windowID: UUID
    /// The agent that made the change; the notice shows its mark.
    package let agent: AgentKind
    package let title: String
    /// `claude in drakkar · main`, with the flow and `waits for you` first for a line waiting for Allow.
    package let detail: String
    /// The flow Show opens, by slug.
    package let flow: String
    /// The line Show opens.
    package let line: String?
    /// True when the line waits for the user's Allow: the notice offers Allow.
    package let awaitsAllow: Bool
    /// The change Undo reverts, an ``AgentFlowChange`` id.
    package let change: UUID

    package init(
        id: UUID = UUID(),
        windowID: UUID,
        agent: AgentKind,
        title: String,
        detail: String,
        flow: String,
        line: String? = nil,
        awaitsAllow: Bool = false,
        change: UUID
    ) {
        self.id = id
        self.windowID = windowID
        self.agent = agent
        self.title = title
        self.detail = detail
        self.flow = flow
        self.line = line
        self.awaitsAllow = awaitsAllow
        self.change = change
    }
}

/// What Undo restores after a change from a flow tool.
enum FlowUndo: Sendable, Hashable {
    /// Line `id` of `flow` as it was: `nil` when it did not exist.
    case line(flow: String, id: String, previous: FlowLine?)
    /// A flow the tool created or duplicated; Undo deletes it.
    case createdFlow(String)
    /// The name `flow` had.
    case renamedFlow(String, previous: String)
    /// The default flow before.
    case defaultFlow(previous: String)
    /// The flow the project at `root` named before, `nil` for the default.
    case projectFlow(root: URL, previous: String?)
}

/// A change an agent made through the flow tools: which agent, and what Undo restores.
struct AgentFlowChange: Sendable, Hashable {
    let id: UUID
    let agent: AgentKind
    let undo: FlowUndo
}

extension FlowsStore {
    /// How many agent changes Undo can still revert.
    static let undoLimit = 20

    /// The notices shown in `window`, oldest first.
    package func notices(in window: WindowModel) -> [FlowNotice] {
        notices.filter { $0.windowID == window.id }
    }

    /// Removes a notice: closed, faded or acted on.
    ///
    /// Its Undo is kept until newer changes push it out.
    package func dismissNotice(id: UUID) {
        guard notices.contains(where: { $0.id == id }) else { return }
        notices.removeAll { $0.id == id }
    }

    /// Allows the line of `notice` to run as it is now: the user's Allow.
    package func allow(_ notice: FlowNotice) async {
        dismissNotice(id: notice.id)
        guard let line = notice.line else { return }
        do {
            try await approveLine(line, in: notice.flow)
        } catch {
            Self.noticeLog.error("Allow failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// Reverts the change of `notice`.
    package func undo(_ notice: FlowNotice) async {
        dismissNotice(id: notice.id)
        do {
            try await revert(notice.change)
        } catch {
            Self.noticeLog.error("Undo failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// Keeps the change `agent` made for a later Undo.
    ///
    /// - Returns: The change's id, for the notice.
    func remember(_ undo: FlowUndo, by agent: AgentKind) -> UUID {
        let change = AgentFlowChange(id: UUID(), agent: agent, undo: undo)
        agentChanges.append(change)
        if agentChanges.count > Self.undoLimit {
            agentChanges.removeFirst(agentChanges.count - Self.undoLimit)
        }
        return change.id
    }

    /// Shows `notice` in its window.
    func show(_ notice: FlowNotice) {
        notices.append(notice)
    }

    /// Puts back what the change `id` replaced; a change already undone or pushed out does nothing.
    ///
    /// - Throws: `FlowStoreError`.
    func revert(_ id: UUID) async throws(FlowStoreError) {
        guard let index = agentChanges.firstIndex(where: { $0.id == id }) else { return }
        switch agentChanges.remove(at: index).undo {
        case .line(let flow, let id, let previous):
            if let previous {
                try await saveLine(previous, in: flow, approvedByUser: false)
            } else if self.flow(flow)?.line(id) != nil {
                try await deleteLine(id, in: flow)
            }
        case .createdFlow(let flow):
            guard self.flow(flow) != nil else { return }
            try await deleteFlow(flow)
        case .renamedFlow(let flow, let previous):
            try await renameFlow(flow, to: previous)
        case .defaultFlow(let previous):
            await setDefaultFlow(previous)
        case .projectFlow(let root, let previous):
            setFlow(previous, forProject: root)
        }
    }

    private static let noticeLog = Logger(subsystem: "dev.drakkar", category: "flows")
}
