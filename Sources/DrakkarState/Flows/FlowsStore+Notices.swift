import DrakkarCore
import DrakkarServices
import Foundation
import os

/// A change an agent made to a flow through Drakkar's tools, shown in the window of the agent's
/// tab: `<mark> <agent> added a check · swift test` with Allow, Show and Undo; or a follow-up saying an
/// Allow or Undo of one could not be done.
package struct FlowNotice: Identifiable, Sendable, Hashable {
    package let id: UUID
    /// The window of the calling agent's tab.
    package let windowID: UUID
    /// The agent that made the change; the notice shows its mark.
    package let agent: AgentKind
    package let title: String
    /// `<agent> in drakkar · main`; `look at it again` on a follow-up.
    package let detail: String
    /// The flow Show opens, by slug.
    package let flow: String
    /// The line Show opens.
    package let line: String?
    /// The line as the notice shows it, for Allow: Allow approves only this text. `nil` once the
    /// line was saved again, and for changes that wait for nothing.
    package internal(set) var allowing: FlowLine?
    /// The change Undo reverts, an ``AgentFlowChange`` id; `nil` offers no Undo.
    package let change: UUID?
    /// A follow-up saying an Allow or Undo failed; it offers only Show.
    package let isProblem: Bool

    /// True when the notice offers Allow.
    package var awaitsAllow: Bool { allowing != nil }

    package init(
        id: UUID = UUID(),
        windowID: UUID,
        agent: AgentKind,
        title: String,
        detail: String,
        flow: String,
        line: String? = nil,
        allowing: FlowLine? = nil,
        change: UUID? = nil,
        isProblem: Bool = false
    ) {
        self.id = id
        self.windowID = windowID
        self.agent = agent
        self.title = title
        self.detail = detail
        self.flow = flow
        self.line = line
        self.allowing = allowing
        self.change = change
        self.isProblem = isProblem
    }
}

/// What Undo restores after a change from a flow tool, with what the agent left, so Undo never
/// overwrites a later change.
enum FlowUndo: Sendable, Hashable {
    /// Line `id` of `flow`: as it was (`nil` when it did not exist) and as the agent wrote it (`nil`
    /// when it deleted it).
    case line(flow: String, id: String, previous: FlowLine?, written: FlowLine?)
    /// A flow the tool created or duplicated, with the lines it had then; Undo deletes it.
    case createdFlow(String, lines: [FlowLine])
    /// The name `flow` had and the name the agent gave it.
    case renamedFlow(String, previous: String, written: String)
    /// Set `id` of `flow`: as it was (`nil` when the agent created it) and as the agent wrote it.
    /// Undo of a created set ungroups it, so lines moved into it since stay, out of any set.
    case set(flow: String, id: String, previous: FlowSet?, written: FlowSet)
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

    /// Allows the line of `notice` to run, only as the notice showed it; a failure gets a follow-up.
    package func allow(_ notice: FlowNotice) async {
        dismissNotice(id: notice.id)
        guard let line = notice.line, let shown = notice.allowing else { return }
        do {
            try await approveLine(line, in: notice.flow, as: shown)
        } catch {
            showProblem(error, action: "allow", about: notice)
        }
    }

    /// Reverts the change of `notice`, unless it was changed since; a failure gets a follow-up.
    package func undo(_ notice: FlowNotice) async {
        dismissNotice(id: notice.id)
        guard let change = notice.change else { return }
        do {
            try await revert(change)
        } catch {
            showProblem(error, action: "undo", about: notice)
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

    /// Shows `notice` in its window; older notices about the same line no longer offer Allow, as
    /// they show a text the line no longer has.
    func show(_ notice: FlowNotice) {
        if let line = notice.line, !notice.isProblem {
            for index in notices.indices where notices[index].flow == notice.flow && notices[index].line == line {
                notices[index].allowing = nil
            }
        }
        notices.append(notice)
    }

    /// Puts back what the change `id` replaced; a change already undone or pushed out does nothing.
    ///
    /// - Throws: `FlowStoreError.changedSince` when what the agent left was changed after it, so
    ///   Undo would overwrite someone else's change; other `FlowStoreError`s from the store.
    func revert(_ id: UUID) async throws(FlowStoreError) {
        guard let index = agentChanges.firstIndex(where: { $0.id == id }) else { return }
        let undo = agentChanges[index].undo
        try checkUnchanged(undo)
        agentChanges.remove(at: index)
        switch undo {
        case .line(let flow, let id, let previous, _):
            if let previous {
                try await saveLine(previous, in: flow, approvedByUser: false)
            } else if self.flow(flow)?.line(id) != nil {
                try await deleteLine(id, in: flow)
            }
        case .createdFlow(let flow, _):
            guard self.flow(flow) != nil else { return }
            try await deleteFlow(flow)
        case .renamedFlow(let flow, let previous, _):
            try await renameFlow(flow, to: previous)
        case .set(let flow, let id, let previous, _):
            if let previous {
                // The user's Undo: a set the agent turned off works again with the Allows it had.
                try await saveSet(previous, in: flow)
            } else if self.flow(flow)?.set(id) != nil {
                try await deleteSet(id, in: flow, keepLines: true)
            }
        }
    }

    /// Throws when the flow is no longer as the agent left it.
    private func checkUnchanged(_ undo: FlowUndo) throws(FlowStoreError) {
        switch undo {
        case .line(let flow, let id, _, let written):
            guard self.flow(flow)?.line(id) == written else { throw .changedSince(flow: flow, line: id) }
        case .createdFlow(let flow, let lines):
            guard let current = self.flow(flow) else { return }
            guard current.lines == lines else { throw .changedSince(flow: flow, line: nil) }
        case .renamedFlow(let flow, _, let written):
            guard self.flow(flow)?.name == written else { throw .changedSince(flow: flow, line: nil) }
        case .set(let flow, let id, let previous, let written):
            let current = self.flow(flow)?.set(id)
            // A created set already removed leaves nothing to undo.
            if previous == nil, current == nil { return }
            guard current == written else { throw .changedSince(flow: flow, line: nil) }
        }
    }

    /// Follows `notice` with `Couldn't <action>: …` and Show.
    private func showProblem(_ error: any Error, action: String, about notice: FlowNotice) {
        Self.noticeLog.error(
            "Flow notice \(action, privacy: .public) failed: \(String(describing: error), privacy: .private)"
        )
        let title: String
        if case FlowStoreError.changedSince = error {
            title = "Couldn’t \(action): it changed since" + (action == "allow" ? " it was shown" : "")
        } else {
            title = FlowsPage.problem(error, action: action, line: notice.line ?? "", flowsFolder: nil).text
        }
        show(
            FlowNotice(
                windowID: notice.windowID,
                agent: notice.agent,
                title: title,
                detail: "look at it again",
                flow: notice.flow,
                line: notice.line,
                isProblem: true
            )
        )
    }

    private static let noticeLog = Logger(subsystem: "dev.drakkar", category: "flows")
}
