import DrakkarModel
import DrakkarServices
import Foundation

/// A change of the flows an agent made at once, `<mark> <agent> created a group · Planning` with Show and Undo.
///
/// What waits for the user is an ``AgentRequestNotice``.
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
    /// The change Undo reverts, an ``AgentFlowChange`` id; `nil` offers no Undo.
    package let change: UUID?
    /// A follow-up saying an Undo failed; it offers only Show.
    package let isProblem: Bool
    /// The server of the agent that made the change; `nil` for an agent of this Mac.
    package var machine: String?

    package init(
        id: UUID = UUID(),
        windowID: UUID,
        agent: AgentKind,
        title: String,
        detail: String,
        flow: String,
        line: String? = nil,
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
        self.change = change
        self.isProblem = isProblem
    }
}

/// What Undo restores after a change from a flow tool, with what the agent left, so Undo never
/// overwrites a later change.
enum FlowUndo: Sendable, Hashable {
    /// A flow the tool created or duplicated, with the lines it had then; Undo deletes it.
    case createdFlow(String, lines: [FlowLine])
    /// The name `flow` had and the name the agent gave it.
    case renamedFlow(String, previous: String, written: String)
    /// Group `id` of `flow`: as it was (`nil` when the agent created it) and as the agent wrote it.
    /// Undo of a created group ungroups it, so lines moved into it since stay, out of any group.
    case group(flow: String, id: String, previous: FlowGroup?, written: FlowGroup)
}

/// A change an agent made through the flow tools: which agent, what Undo restores, and when.
struct AgentFlowChange: Sendable, Hashable {
    let id: UUID
    let agent: AgentKind
    let undo: FlowUndo
    /// When the agent made it, by the notice center's clock: Undo lasts ``FlowsStore/undoWindow`` from then.
    let madeAt: ContinuousClock.Instant
}

extension FlowsStore {
    /// How long Undo of an agent's change lasts, as Undo of every notice.
    static let undoWindow = Notice.actionWindow

    private var now: ContinuousClock.Instant {
        app?.noticeCenter.now ?? .now
    }

    /// The notice in the center that shows the flow notice `id`.
    private func centerNotice(showing id: UUID) -> Notice? {
        app?.noticeCenter.firstNotice { content in
            if case .flow(let notices) = content { notices.contains { $0.id == id } } else { false }
        }
    }

    /// Reverts the change of `notice`, unless it was changed since; a failure gets a follow-up.
    ///
    /// A notice that joined several changes reverts them all, the latest first.
    package func undo(_ notice: FlowNotice) async {
        let shown = centerNotice(showing: notice.id)
        let joined: [FlowNotice] =
            if case .flow(let notices)? = shown?.content { notices } else { [notice] }
        if let shown { app?.noticeCenter.acted(on: shown.id, undone: true) }
        for change in joined.reversed().compactMap(\.change) {
            do {
                try await revert(change)
            } catch {
                showProblem(error, action: "undo", about: notice, from: shown?.source ?? .app)
                return
            }
        }
    }

    /// True while Undo can still revert the change `id`.
    func canRevert(_ id: UUID) -> Bool {
        agentChanges.contains { $0.id == id && now < $0.madeAt + Self.undoWindow }
    }

    /// Keeps the change `agent` made for a later Undo, for ``undoWindow``.
    ///
    /// - Returns: The change's id, for the notice.
    func remember(_ undo: FlowUndo, by agent: AgentKind) -> UUID {
        let now = now
        agentChanges.removeAll { $0.madeAt + Self.undoWindow <= now }
        let change = AgentFlowChange(id: UUID(), agent: agent, undo: undo, madeAt: now)
        agentChanges.append(change)
        return change.id
    }

    /// - Parameters:
    ///   - notice: What the agent changed.
    ///   - source: The agent's tab.
    func show(_ notice: FlowNotice, from source: NoticeSource) {
        app?.noticeCenter.post(.flow([notice]), category: .projectChanged, from: source, in: .project(notice.windowID))
    }

    /// Puts back what the change `id` replaced; a change already undone or past its Undo does nothing.
    ///
    /// - Throws: `FlowStoreError.changedSince` when what the agent left was changed after it, so
    ///   Undo would overwrite someone else's change; other `FlowStoreError`s from the store.
    func revert(_ id: UUID) async throws(FlowStoreError) {
        guard canRevert(id), let index = agentChanges.firstIndex(where: { $0.id == id }) else { return }
        let undo = agentChanges[index].undo
        try checkUnchanged(undo)
        agentChanges.remove(at: index)
        switch undo {
        case .createdFlow(let flow, _):
            guard self.flow(flow) != nil else { return }
            try await deleteFlow(flow)
        case .renamedFlow(let flow, let previous, _):
            try await renameFlow(flow, to: previous)
        case .group(let flow, let id, let previous, _):
            if let previous {
                // The user's Undo: a group the agent turned off works again with the Allows it had.
                try await saveGroup(previous, in: flow)
            } else if self.flow(flow)?.group(id) != nil {
                try await deleteGroup(id, in: flow, keepLines: true)
            }
        }
    }

    /// Throws when the flow is no longer as the agent left it.
    private func checkUnchanged(_ undo: FlowUndo) throws(FlowStoreError) {
        switch undo {
        case .createdFlow(let flow, let lines):
            guard let current = self.flow(flow) else { return }
            guard current.lines == lines else { throw .changedSince(flow: flow, line: nil) }
        case .renamedFlow(let flow, _, let written):
            guard self.flow(flow)?.name == written else { throw .changedSince(flow: flow, line: nil) }
        case .group(let flow, let id, let previous, let written):
            let current = self.flow(flow)?.group(id)
            // A created group already removed leaves nothing to undo.
            if previous == nil, current == nil { return }
            guard current == written else { throw .changedSince(flow: flow, line: nil) }
        }
    }

    /// Follows `notice` with `Couldn't <action>: …` and Show.
    private func showProblem(_ error: any Error, action: String, about notice: FlowNotice, from source: NoticeSource) {
        Self.noticeLog.error("Flow notice \(action) failed", error: error)
        let title: String
        if case FlowStoreError.changedSince = error {
            title = "Couldn’t \(action): it changed since"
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
            ),
            from: source
        )
    }

    private static let noticeLog = DrakkarLog(.flows)
}
