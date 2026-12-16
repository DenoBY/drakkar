import Foundation

/// What the close dialog asks about.
package struct CloseRequest: Sendable, Hashable {
    /// Busy tabs being closed.
    package var tabIDs: [UUID]
    /// Set when one pane of a split is closed rather than a tab; it cannot keep running alone.
    package var paneID: UUID?
    /// The missing copy whose tabs close for Forget; its agents cannot keep running without a row.
    package var forgetting: URL?
}

/// The user's answer in the close dialog.
package enum CloseAnswer: Sendable, Hashable {
    /// Close the tab; the agent goes on and the sidebar keeps its row.
    case keepRunning
    /// Stop the agent and close.
    case stop
    case cancel
}
