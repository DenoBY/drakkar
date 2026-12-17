import Foundation

/// A name being edited in place.
package enum RenameTarget: Sendable, Hashable {
    case workspace(URL)
    /// A tab, in its button in the strip.
    case tab(UUID)
    /// A tab, in its row in the sidebar.
    case tabRow(UUID)
}
