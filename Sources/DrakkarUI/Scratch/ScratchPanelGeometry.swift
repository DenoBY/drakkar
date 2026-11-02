import AppKit

/// Sizes of the Scratch panel's resize strips.
enum ScratchPanelMetrics {
    /// How far the resize strips reach past the panel's edge, and as far inside it.
    static let gripOverhang: CGFloat = 3
    /// The corner strips, square.
    static let gripCorner: CGFloat = 12
    /// The edge strips stop this far from the corners.
    static let gripInset: CGFloat = 8
}

/// Where the Scratch panel may be in a window: under the title bar, right of the rail, above the status bar.
///
/// Frames are in the flipped coordinates of the window's content, y down.
struct ScratchPanelGeometry: Equatable {
    static let defaultWidth: CGFloat = 760
    /// The default height, as a share of the window's.
    static let defaultHeightShare: CGFloat = 0.72
    static let minimumSize = NSSize(width: 460, height: 240)
    /// Room the default width leaves on each side of the work area.
    static let defaultSideMargin: CGFloat = 16
    /// Room between the title bar and the panel in its default place.
    static let defaultTopGap: CGFloat = 8

    var windowSize: NSSize
    var titleBar: CGFloat
    var rail: CGFloat
    var statusBar: CGFloat

    /// The panel's place until the user moves it: at the top of the work area, in its centre.
    ///
    /// - Parameter workAreaLeft: Where the work area starts across the window; it ends at the window's edge.
    /// - Returns: The frame, inside the limits.
    func defaultFrame(workAreaLeft: CGFloat) -> NSRect {
        let areaWidth = windowSize.width - workAreaLeft
        let width = min(Self.defaultWidth, areaWidth - Self.defaultSideMargin * 2)
        return fit(
            NSRect(
                x: (workAreaLeft + (areaWidth - width) / 2).rounded(),
                y: titleBar + Self.defaultTopGap,
                width: width,
                height: (windowSize.height * Self.defaultHeightShare).rounded()
            )
        )
    }

    /// `frame` brought inside the limits: not below the minimum size, shifted before it is shrunk, shrunk only
    /// when the window has no more room.
    func fit(_ frame: NSRect) -> NSRect {
        let width = min(max(frame.width, Self.minimumSize.width), windowSize.width - rail)
        let height = min(max(frame.height, Self.minimumSize.height), windowSize.height - titleBar - statusBar)
        return NSRect(
            x: min(max(frame.minX, rail), windowSize.width - width),
            y: min(max(frame.minY, titleBar), windowSize.height - statusBar - height),
            width: width,
            height: height
        )
    }

    /// `frame` after a drag of the header by `offset`, right and down positive.
    func moved(_ frame: NSRect, by offset: NSSize) -> NSRect {
        fit(frame.offsetBy(dx: offset.width, dy: offset.height))
    }

    /// `frame` after a drag of `edges` by `offset`, right and down positive; the opposite edges stay.
    func resized(_ frame: NSRect, edges: DialogResizeZone.Edges, by offset: NSSize) -> NSRect {
        let minimum = Self.minimumSize
        var left = frame.minX
        var right = frame.maxX
        var top = frame.minY
        var bottom = frame.maxY
        if edges.contains(.left) { left = min(max(left + offset.width, rail), right - minimum.width) }
        if edges.contains(.right) { right = max(min(right + offset.width, windowSize.width), left + minimum.width) }
        if edges.contains(.top) { top = min(max(top + offset.height, titleBar), bottom - minimum.height) }
        if edges.contains(.bottom) {
            bottom = max(min(bottom + offset.height, windowSize.height - statusBar), top + minimum.height)
        }
        return NSRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}
