import Foundation

/// The terminals of this Mac's panes, which the window owns.
package protocol PaneTerminals: AnyObject {
    /// Returns the process session of the terminal of the pane `id`; `nil` without a running terminal.
    func processSession(ofPane id: UUID) -> Int32?
}
