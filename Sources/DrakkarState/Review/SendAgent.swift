import DrakkarModel

/// A running agent Review's notes can go to, as Send and its menu name it.
package struct SendAgent {
    package let pane: PaneModel
    /// The agent's title as the window names it: `tests`, `New session 2`.
    package let label: String

    /// ``label`` cut to 20 characters, for Send's title.
    package var shortLabel: String {
        ProjectStore.shortened(label)
    }
}
