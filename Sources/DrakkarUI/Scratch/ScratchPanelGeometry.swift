import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the Scratch panel and what it shows.
enum ScratchPanelMetrics {
    /// How far the resize strips reach past the panel's edge, and as far inside it.
    static let gripOverhang: CGFloat = 3
    /// The corner strips, square.
    static let gripCorner: CGFloat = 12
    /// The edge strips stop this far from the corners.
    static let gripInset: CGFloat = 8
    /// How far the mouse travels before a press on the header counts as a drag.
    static let dragThreshold: CGFloat = 3
    static let headerHeight = Scale.length(28)
    static let headerLeft = Scale.length(12)
    static let headerRight = Scale.length(2)
    /// More room before the status than the header's usual gap.
    static let statusExtraGap = Scale.length(4)
    static let headerButtonHeight = Scale.length(24)
    static let headerButtonPadding = Scale.length(8)
    static let headerButtonGap = Scale.length(4)
    static let historyTitleWidth = Scale.length(200)
    static let historyMinWidth = Scale.length(60)
    static let historyChevron: CGFloat = 10
    static let newIcon: CGFloat = 12
    static let hideIcon: CGFloat = 14
    static let menuWidth = Scale.length(340)
    /// The message that stands in for the terminal.
    static let messageInsetX = Scale.length(28)
    static let messageInsetY = Scale.length(24)
    static let messageGap = Scale.length(10)
    static let messageActionsExtraGap = Scale.length(4)
    static let messageNoteWidth = Scale.length(480)
    static let messageBoxInsetX = Scale.length(12)
    static let messageBoxInsetY = Scale.length(10)
    static let primaryPadding = Scale.length(12)
    static let actionGap = Scale.length(12)
    /// The caret of the empty terminal before the program starts.
    static let caretX: CGFloat = 18
    static let caretY: CGFloat = 16
    static let caretSize = NSSize(width: 8, height: 16)
    /// The agent's row in a confirmation.
    static let agentRowHeight = DesignTokens.Size.controlSm
    static var messageBoxFont: NSFont { DesignTokens.Text.monoSmall.resized(to: Scale.font(12)) }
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

extension NSRect {
    /// This rect as it is saved.
    var scratchPanelFrame: ScratchPanelFrame {
        ScratchPanelFrame(x: minX, y: minY, width: width, height: height)
    }

    /// The rect of a saved frame.
    init(_ frame: ScratchPanelFrame) {
        self.init(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
    }
}

/// When a session of the Scratch history was last written, as its menu row shows it.
enum ScratchHistoryTime {
    /// `now`, `5m`, `2h` today, `Yesterday`, then `Oct 28`, with the year when it is not this year; `now` for a
    /// session without a transcript yet.
    static func when(_ date: Date?, now: Date, calendar: Calendar) -> String {
        guard let date else { return "now" }
        let seconds = Int(now.timeIntervalSince(date))
        switch SessionDates.day(of: date, now: now, calendar: calendar) {
        case .today:
            if seconds < 60 { return "now" }
            return seconds < 3600 ? "\(seconds / 60)m" : "\(seconds / 3600)h"
        case .yesterday:
            return "Yesterday"
        case .thisWeek, .earlier:
            let parts = calendar.dateComponents([.day, .month, .year], from: date)
            let text = "\(months[((parts.month ?? 1) - 1) % 12]) \(parts.day ?? 1)"
            return parts.year == calendar.component(.year, from: now) ? text : "\(text) \(parts.year ?? 0)"
        }
    }

    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
}
