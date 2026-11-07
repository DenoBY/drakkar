import DrakkarCore
import Foundation

/// The context meter of a sidebar row: how full the fullest agent of the row is, from 50%.
package struct ContextMeter: Sendable, Hashable {
    /// Share of the context window in use, 50–100.
    package var percent: Int
    /// `.warning` (yellow) or `.critical` (coral); never `.normal`.
    package var level: ContextLevel

    /// The meter for `percent`, `nil` under 50%, where the row shows none.
    package init?(percent: Int) {
        let level = ContextLevel(percent: percent)
        guard level != .normal else { return nil }
        self.percent = percent
        self.level = level
    }

    /// The meter of the fullest of `panes`, `nil` when none is at 50%.
    init?(panes: [PaneModel]) {
        guard let fullest = panes.compactMap(\.contextPercent).max() else { return nil }
        self.init(percent: fullest)
    }
}

extension AppStore {
    /// Keeps what the agent of the pane `agentID` reported for the status line and returns Drakkar's
    /// line for it.
    ///
    /// The line is rendered whatever the mode: the proxy prints it only in the Drakkar mode. A pane
    /// Drakkar does not know still gets its line.
    ///
    /// - Parameters:
    ///   - status: What the agent reported for the status line.
    ///   - agentID: The pane the proxy runs in, `nil` when it named none.
    /// - Returns: The line with ANSI colours.
    package func statusLine(_ status: AgentUsage, fromAgent agentID: String?) -> String {
        if status.hasLimits { lastLimits = status }
        if let agentID, let pane = place(ofAgent: agentID)?.pane, pane.kind.isAgent, pane.usage != status {
            pane.usage = status
        }
        return StatusLineRenderer.render(status, segments: settings.statusLineSegments)
    }

    /// When the usage limit the agent in `pane` runs into now starts over, by its last status-line update with
    /// limits, else any agent's; `nil` when that does not tell.
    func limitReset(of pane: PaneModel) -> Date? {
        let usage = pane.usage.flatMap { $0.hasLimits ? $0 : nil } ?? lastLimits
        return usage?.limitReset(now: now())
    }

    /// The command of the user's own status line in an agent's settings, `nil` when there is none.
    package func ownStatusLine(of kind: AgentKind) async -> String? {
        await services.adapters[kind]?.ownStatusLine()
    }
}

extension ProjectStore {
    /// The context meter of a workspace row: its fullest agent, from 50%.
    ///
    /// A workspace listed with a row per tab shows none: each tab's row has its own
    /// (``contextMeter(of:)``), so the meter says whose context it is.
    package func contextMeter(for workspace: WorkspaceModel) -> ContextMeter? {
        guard !listsTabRows(at: workspace.path) else { return nil }
        return ContextMeter(panes: tabs(for: workspace).flatMap(\.orderedPanes))
    }

    /// The context meter of the main checkout's row.
    package var mainContextMeter: ContextMeter? {
        contextMeter(for: main)
    }

    /// The context meter of a tab's row: its fullest pane, from 50%.
    package func contextMeter(of tab: TabModel) -> ContextMeter? {
        ContextMeter(panes: tab.orderedPanes)
    }
}
