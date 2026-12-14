import AppKit
import DrakkarCore

/// Sizes of the Scratch window and what it shows.
package enum ScratchWindowMetrics {
    /// The first of the window's buttons, from the window's edge.
    package static let lightsInset: CGFloat = 8
    /// The agent's mark, from the window's edge: past the three buttons and the gap after them.
    static let headerLeft = lightsInset + AppChromeMetrics.trafficLight + Metrics.trafficLightSpacing * 2 + 14
    package static let headerHeight: CGFloat = DesignTokens.Space.s28
    static let headerRight: CGFloat = DesignTokens.Space.s6
    /// More room before the status than the header's usual gap.
    static let statusExtraGap: CGFloat = DesignTokens.Space.s4
    static let headerButtonHeight: CGFloat = DesignTokens.Space.s24
    static let headerButtonPadding: CGFloat = DesignTokens.Space.s8
    static let headerButtonGap: CGFloat = DesignTokens.Space.s4
    static let historyTitleWidth = Scale.length(200)
    static let historyMinWidth = Scale.length(60)
    static let historyChevron: CGFloat = 10
    static let newIcon: CGFloat = 12
    static let menuWidth = Scale.length(340)
    /// The caret of the empty terminal before the program starts.
    static let caretX: CGFloat = 18
    static let caretY: CGFloat = 16
    static let caretSize = NSSize(width: 8, height: 16)
}

/// Where the Scratch window opens: where the user left it, unless no screen can reach it any more.
enum ScratchWindowFrame {
    static let defaultSize = NSSize(width: 760, height: 520)
    static let minimumSize = NSSize(width: 460, height: 240)
    /// How much of the window's top strip a screen must show for the user to be able to drag it back.
    private static let reachableGrip = NSSize(width: 120, height: 14)

    /// The frame to open the window at.
    ///
    /// A frame whose top strip no screen shows, such as on a monitor that is gone, comes back to the middle of
    /// `preferred`, at its size; one larger than the screen it is on shrinks to fit and moves inside it. A frame the
    /// user can reach stays as it is, partly off the screen too.
    ///
    /// - Parameters:
    ///   - saved: Where the user left the window; `nil` until they moved it.
    ///   - screens: The visible frames of the screens there are.
    ///   - preferred: The visible frame of the screen to open on when the saved frame gives none; the first of
    ///     `screens` without it.
    /// - Returns: The window's frame, never below the minimum size.
    static func opening(saved: NSRect?, screens: [NSRect], preferred: NSRect? = nil) -> NSRect {
        let home = preferred ?? screens.first
        guard let saved else { return centered(size: defaultSize, on: home) }
        let frame = NSRect(origin: saved.origin, size: atLeastMinimum(saved.size))
        guard let screen = screenReaching(frame, among: screens) else { return centered(size: frame.size, on: home) }
        guard frame.width > screen.width || frame.height > screen.height else { return frame }
        return inside(frame, screen)
    }

    private static func atLeastMinimum(_ size: NSSize) -> NSSize {
        NSSize(width: max(size.width, minimumSize.width), height: max(size.height, minimumSize.height))
    }

    /// The screen that shows most of the top strip of `frame`, when it shows enough to drag it by.
    private static func screenReaching(_ frame: NSRect, among screens: [NSRect]) -> NSRect? {
        let strip = NSRect(
            x: frame.minX,
            y: frame.maxY - reachableGrip.height,
            width: frame.width,
            height: reachableGrip.height
        )
        return
            screens
            .map { (screen: $0, shown: strip.intersection($0)) }
            .filter { !$0.shown.isNull && $0.shown.width >= reachableGrip.width && $0.shown.height > 0 }
            .max { $0.shown.width < $1.shown.width }?
            .screen
    }

    /// A window of `size` in the middle of `screen`, as much of it as fits above the minimum size.
    private static func centered(size: NSSize, on screen: NSRect?) -> NSRect {
        guard let screen else { return NSRect(origin: .zero, size: size) }
        let width = fitted(size.width, in: screen.width, minimum: minimumSize.width)
        let height = fitted(size.height, in: screen.height, minimum: minimumSize.height)
        return NSRect(
            x: (screen.midX - width / 2).rounded(),
            y: (screen.midY - height / 2).rounded(),
            width: width,
            height: height
        )
    }

    /// `frame` shrunk to `screen` when it is larger, and moved inside it.
    private static func inside(_ frame: NSRect, _ screen: NSRect) -> NSRect {
        let width = fitted(frame.width, in: screen.width, minimum: minimumSize.width)
        let height = fitted(frame.height, in: screen.height, minimum: minimumSize.height)
        return NSRect(
            x: min(max(frame.minX, screen.minX), screen.maxX - width),
            y: min(max(frame.minY, screen.minY), screen.maxY - height),
            width: width,
            height: height
        )
    }

    private static func fitted(_ length: CGFloat, in room: CGFloat, minimum: CGFloat) -> CGFloat {
        max(min(length, room), minimum)
    }
}

extension NSRect {
    /// This rect as it is saved.
    var savedFrame: ScratchWindowSavedFrame {
        ScratchWindowSavedFrame(x: minX, y: minY, width: width, height: height)
    }

    /// The rect of a saved frame.
    init(_ frame: ScratchWindowSavedFrame) {
        self.init(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
    }
}
