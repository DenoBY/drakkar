import CoreGraphics
import Observation

/// The menu of a row, at the pointer.
struct ConnectionContextMenu: Equatable {
    /// The row it is the menu of.
    enum Target: Equatable {
        case connection(String)
        case folder(String)
    }

    var target: Target
    var point: CGPoint
}

/// What the pointer does on Settings › Connections besides ``ConnectionsPageState``: the menu it opened and the row it
/// drags in the list.
@Observable
final class ConnectionsPagePointer {
    /// The row whose menu is open.
    var contextMenu: ConnectionContextMenu?
    /// The row or folder being dragged in the list, and where a drop would put it.
    var drag: ConnectionDrag?
    /// Where the rows of the list lie in the page, by row id, for the drag to find its gaps.
    @ObservationIgnored var rowFrames: [String: CGRect] = [:]
    /// Where the list lies in the page.
    @ObservationIgnored var listFrame: CGRect = .zero
    /// True from an Esc during a drag until the button goes up: the drag stays cancelled until then.
    @ObservationIgnored var isDragCancelled = false
    @ObservationIgnored let dragEscape = ConnectionDragEscape()

    /// Forgets a drag as the button goes up or the page goes: the next press starts afresh.
    func endDrag() {
        drag = nil
        isDragCancelled = false
        dragEscape.stop()
    }

    /// Stops a drag where it is, as Esc does: nothing moves, and the rest of the drag does nothing.
    func cancelDrag() {
        drag = nil
        isDragCancelled = true
        dragEscape.stop()
    }
}
