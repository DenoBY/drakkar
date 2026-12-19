import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import SwiftUI

/// Sizes of dragging a row or a folder in the list of Settings › Connections.
///
/// A folder's header takes a row in its middle, its top and bottom 6 being the gaps above and below it; empty space
/// 12 under the last row is the end of the list; a gap lights within 26 of the pointer, and two within 8 of each
/// other are told apart by the pointer's side of the header's name.
enum ConnectionDragMetrics {
    static let headerEdge: CGFloat = DesignTokens.Space.s6
    static let endReach: CGFloat = DesignTokens.Space.s12
    static let gapReach = Scale.length(26)
    static let tieReach: CGFloat = DesignTokens.Space.s8
    /// How far above the list the pointer still counts as over it.
    static let topSlack: CGFloat = DesignTokens.Space.s8
    /// The gap of an empty open folder, under its header.
    static let emptyFolderGap: CGFloat = DesignTokens.Space.s2
    /// The marker's bar: 2 tall, thinner than the tab strip's, in the same ring.
    static let markerWidth: CGFloat = 2
}

/// A row or a folder being dragged in the list, and where a drop would put it.
struct ConnectionDrag: Equatable {
    var item: ConnectionListItem
    /// The pointer, in the page.
    var point: CGPoint
    var target: ConnectionDropTarget?
    /// Why a drop where the pointer is can't move the connection, such as a folder with one of its name; the target
    /// is `nil` then.
    var refusal: String?
}

/// A row of the list as a drag sees it: what it is and where it lies in the page.
struct ConnectionDragRow: Equatable {
    enum Kind: Equatable {
        case folder(String, isExpanded: Bool)
        case connection(String, folder: String?)
    }

    var kind: Kind
    var frame: CGRect

    var item: ConnectionListItem {
        switch kind {
        case .folder(let name, _): .folder(name)
        case .connection(let name, _): .connection(name)
        }
    }

    var isTopLevel: Bool {
        guard case .connection(_, let folder) = kind else { return true }
        return folder == nil
    }
}

/// A gap between rows a drop can land in.
struct ConnectionDropGap: Equatable {
    var place: ConnectionListPlace
    /// Where the marker stands, in the page.
    var y: CGFloat
    /// 0 at the top level, 1 in a folder, where the marker starts a level in.
    var level: Int
    /// Its place among the gaps of its level, the first before the first row.
    var index: Int
    /// The gap under everything, which empty space under the list also takes.
    var isEnd = false
}

/// Where a drop would put what is dragged.
enum ConnectionDropTarget: Equatable {
    /// The end of this folder, dropped on its header.
    case folder(String)
    case gap(ConnectionDropGap)

    var place: ConnectionListPlace {
        switch self {
        case .folder(let name): ConnectionListPlace(folder: name)
        case .gap(let gap): gap.place
        }
    }
}

/// Where a drag over the list of Settings › Connections lands, and what its copy says.
enum ConnectionsDrop {
    /// Returns the gaps `item` can be dropped in; the gaps either side of the item itself are left out, as a drop
    /// there changes nothing.
    ///
    /// The connections outside folders stand above the folders, so a connection drops between them, after the last
    /// of them, or inside open folders, and a folder drops between folders or at the end.
    ///
    /// - Parameters:
    ///   - rows: The rows top to bottom as they lie in the page.
    ///   - item: What is dragged.
    /// - Returns: The gaps.
    static func gaps(of rows: [ConnectionDragRow], dragging item: ConnectionListItem) -> [ConnectionDropGap] {
        guard let last = rows.last else { return [] }
        func between(_ index: Int) -> CGFloat {
            index == 0 ? rows[0].frame.minY - 0.5 : (rows[index - 1].frame.maxY + rows[index].frame.minY) / 2
        }
        let isConnection = item.isConnection
        var gaps: [ConnectionDropGap] = []
        var own: (folder: String?, index: Int)?
        let top = rows.indices.filter { rows[$0].isTopLevel && rows[$0].item.isConnection == isConnection }
        for (index, row) in top.enumerated() {
            if rows[row].item == item { own = (nil, index) }
            gaps.append(
                ConnectionDropGap(
                    place: ConnectionListPlace(before: rows[row].item),
                    y: between(row),
                    level: 0,
                    index: index
                )
            )
        }
        let firstFolder = rows.firstIndex { !$0.item.isConnection }
        if isConnection, let firstFolder {
            // After the last connection outside folders, which is before the first folder.
            gaps.append(
                ConnectionDropGap(
                    place: ConnectionListPlace(before: rows[firstFolder].item),
                    y: between(firstFolder),
                    level: 0,
                    index: top.count
                )
            )
        } else {
            gaps.append(
                ConnectionDropGap(
                    place: ConnectionListPlace(),
                    y: last.frame.maxY + 0.5,
                    level: 0,
                    index: top.count,
                    isEnd: true
                )
            )
        }
        guard isConnection else { return gaps.filter { !isBeside(own, $0) } }
        for (head, header) in rows.enumerated() {
            guard case .folder(let folder, isExpanded: true) = header.kind else { continue }
            let inside = rows.indices.dropFirst(head + 1).prefix { rows[$0].kind.isIn(folder) }
            for (index, row) in inside.enumerated() {
                if rows[row].item == item { own = (folder, index) }
                gaps.append(
                    ConnectionDropGap(
                        place: ConnectionListPlace(folder: folder, before: rows[row].item),
                        y: between(row),
                        level: 1,
                        index: index
                    )
                )
            }
            let tail = inside.last.map { rows[$0].frame.maxY + 0.5 }
            gaps.append(
                ConnectionDropGap(
                    place: ConnectionListPlace(folder: folder),
                    y: tail ?? header.frame.maxY + ConnectionDragMetrics.emptyFolderGap,
                    level: 1,
                    index: inside.count
                )
            )
        }
        return gaps.filter { !isBeside(own, $0) }
    }

    private static func isBeside(_ own: (folder: String?, index: Int)?, _ gap: ConnectionDropGap) -> Bool {
        guard let own else { return false }
        return gap.place.folder == own.folder && (gap.index == own.index || gap.index == own.index + 1)
    }

    /// Returns where `item` would land if dropped at `point`, `nil` where a drop changes nothing.
    ///
    /// A connection over the middle of another folder's header goes to the end of that folder; otherwise the
    /// nearest gap takes it, and of two gaps at one height under a folder's last row, the pointer left of the
    /// header's name picks the top level, right of it the folder.
    ///
    /// - Parameters:
    ///   - point: The pointer, in the page.
    ///   - item: What is dragged.
    ///   - rows: The rows top to bottom as they lie in the page.
    ///   - list: The list's visible frame in the page.
    ///   - nameX: Where the header's name starts, in the page.
    /// - Returns: The target.
    static func target(
        at point: CGPoint,
        dragging item: ConnectionListItem,
        rows: [ConnectionDragRow],
        list: CGRect,
        nameX: CGFloat
    ) -> ConnectionDropTarget? {
        guard point.x >= list.minX, point.x <= list.maxX, point.y >= list.minY - ConnectionDragMetrics.topSlack,
            point.y <= list.maxY
        else { return nil }
        if case .connection = item {
            let own = rows.first { $0.item == item }?.kind.folder
            for row in rows {
                guard case .folder(let folder, _) = row.kind, folder != own,
                    point.y >= row.frame.minY + ConnectionDragMetrics.headerEdge,
                    point.y <= row.frame.maxY - ConnectionDragMetrics.headerEdge
                else { continue }
                return .folder(folder)
            }
        }
        let gaps = gaps(of: rows, dragging: item)
        if let last = rows.last, point.y > last.frame.maxY + ConnectionDragMetrics.endReach {
            return gaps.first(where: \.isEnd).map(ConnectionDropTarget.gap)
        }
        let near = gaps.map { (gap: $0, distance: abs(point.y - $0.y)) }
            .filter { $0.distance < ConnectionDragMetrics.gapReach }
            .sorted { $0.distance < $1.distance }
        guard let nearest = near.first else { return nil }
        let tied = near.filter { $0.distance - nearest.distance < ConnectionDragMetrics.tieReach }
        if tied.count > 1, let pick = tied.first(where: { ($0.gap.level == 1) == (point.x >= nameX) }) {
            return .gap(pick.gap)
        }
        return .gap(nearest.gap)
    }

    /// Returns what the copy under the pointer says a drop would do.
    ///
    /// - Parameters:
    ///   - item: What is dragged.
    ///   - folder: The folder a dragged connection is in, `nil` for none.
    ///   - target: Where it would land, `nil` where a drop changes nothing.
    /// - Returns: The hint.
    static func hint(for item: ConnectionListItem, from folder: String?, target: ConnectionDropTarget?) -> String {
        guard let target else {
            if case .folder = item { return "Drop between rows or folders" }
            return "Drop between rows or on a folder"
        }
        if case .folder = item { return "Move here" }
        let to = target.place.folder
        if to == folder { return "Move here" }
        if let to { return "Move to \(to)" }
        return "Remove from \(folder ?? "")"
    }
}

extension ConnectionDragRow.Kind {
    /// The folder a connection's row is in.
    fileprivate var folder: String? {
        guard case .connection(_, let folder) = self else { return nil }
        return folder
    }

    fileprivate func isIn(_ folder: String) -> Bool {
        guard case .connection = self else { return false }
        return self.folder == folder
    }
}

/// What a row of the list does as it is pressed and dragged.
struct ConnectionDragHandlers {
    /// The pointer moved with the button down, in the page.
    var move: (ConnectionListItem, CGPoint) -> Void
    /// The button went up after a drag, in the page.
    var drop: (ConnectionListItem, CGPoint) -> Void
}

extension View {
    /// Makes a row a drag source: a press that moves less than the threshold is a click, a longer one drags `item`;
    /// `tip` shows on hover, as the area lies over the row.
    func connectionDragSource(
        _ item: ConnectionListItem,
        handlers: ConnectionDragHandlers,
        tip: String? = nil,
        click: @escaping () -> Void
    ) -> some View {
        overlay {
            GeometryReader { geometry in
                ConnectionDragArea(
                    item: item,
                    origin: geometry.frame(in: .named(SettingsConnectionsPage.space)).origin,
                    handlers: handlers,
                    tip: tip,
                    click: click
                )
            }
        }
    }
}

/// The press, drag and release of a row, in AppKit: the button's events go straight to the view that took the press,
/// so a drag follows the pointer past the row.
private struct ConnectionDragArea: NSViewRepresentable {
    var item: ConnectionListItem
    /// The row's top left in the page.
    var origin: CGPoint
    var handlers: ConnectionDragHandlers
    var tip: String?
    var click: () -> Void

    func makeNSView(context: Context) -> ConnectionDragView {
        ConnectionDragView()
    }

    func updateNSView(_ view: ConnectionDragView, context: Context) {
        view.item = item
        view.origin = origin
        view.handlers = handlers
        view.click = click
        if view.toolTip != tip { view.toolTip = tip }
    }
}

/// The view of ``ConnectionDragArea``.
private final class ConnectionDragView: NSView {
    var item: ConnectionListItem?
    var origin: CGPoint = .zero
    var handlers: ConnectionDragHandlers?
    var click: (() -> Void)?
    private var start: NSPoint?
    private var isDragging = false

    override var isFlipped: Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    /// Where `event` is in the page.
    private func point(of event: NSEvent) -> CGPoint {
        let local = convert(event.locationInWindow, from: nil)
        return CGPoint(x: origin.x + local.x, y: origin.y + local.y)
    }

    override func mouseDown(with event: NSEvent) {
        start = event.locationInWindow
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start, let item, let handlers else { return }
        let moved = hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y)
        guard isDragging || moved >= PaneDragMetrics.threshold else { return }
        isDragging = true
        handlers.move(item, point(of: event))
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            start = nil
            isDragging = false
        }
        guard start != nil else { return }
        if isDragging, let item, let handlers {
            handlers.drop(item, point(of: event))
        } else {
            click?()
        }
    }
}

/// The orange bar in the gap a drop goes to, as the tab strip's for a pane but 2 tall, in a 2-point ring of the list.
struct ConnectionDropMarker: View {
    /// The bar's frame in the page, without its ring.
    var frame: CGRect

    var body: some View {
        let ring = PaneDragMetrics.markerRing
        Capsule()
            .fill(Theme.Color.accent.color)
            .frame(width: max(0, frame.width), height: ConnectionDragMetrics.markerWidth)
            .padding(ring)
            .background(Capsule().fill(Theme.Color.surfaceSidebar.color))
            .offset(x: frame.minX - ring, y: frame.midY - ConnectionDragMetrics.markerWidth / 2 - ring)
            .allowsHitTesting(false)
    }
}

/// The copy of a dragged row or folder under the pointer, with what a drop would do, as a pane header's copy.
struct ConnectionDragGhost<Label: View>: View {
    var hint: String
    /// True when the hint says why the drop can't be made.
    var isRefusal = false
    @ViewBuilder var label: Label
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        HStack(spacing: PaneDragMetrics.ghostGap) {
            label
            Rectangle()
                .fill(PaneDragMetrics.ghostBorder.color)
                .frame(width: 1, height: PaneDragMetrics.ruleHeight)
            Text(hint)
                .font(fonts.small)
                .foregroundStyle((isRefusal ? Theme.Color.statusError : Theme.Color.statusWaiting).color)
                .lineLimit(1)
        }
        .padding(.horizontal, PaneDragMetrics.ghostPadding)
        .frame(height: PaneDragMetrics.ghostHeight)
        .background {
            RoundedRectangle(cornerRadius: PaneDragMetrics.ghostRadius).fill(PaneDragMetrics.ghostFill.color)
        }
        .overlay {
            RoundedRectangle(cornerRadius: PaneDragMetrics.ghostRadius).strokeBorder(PaneDragMetrics.ghostBorder.color)
        }
        .opacity(PaneDragMetrics.ghostAlpha)
        .fixedSize()
        .allowsHitTesting(false)
    }
}

/// Cancels a drag of the list on Esc while it lasts.
///
/// The key counts in any window, not only the key one: the button is held down in this one, so an Esc meanwhile is
/// meant for the drag.
@MainActor
final class ConnectionDragEscape {
    private var monitor: Any?
    private static let escape: UInt16 = 53

    func start(_ cancel: @escaping () -> Void) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == Self.escape else { return event }
            cancel()
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    isolated deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}
