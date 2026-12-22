import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// A project tab: worst status dot, name, tab count, and × on the selected tab or under the mouse.
final class ProjectTabButton: Surface, NSDraggingSource {
    var onSelect: (() -> Void)?
    /// A press that selected the tab; the bar follows it to drag the tab.
    var onPress: ((NSEvent) -> Void)?
    /// The tab was dropped outside every Drakkar window, at a point on screen.
    var onDetach: ((NSPoint) -> Void)?
    /// The ×: closes the project in this window.
    var onClose: (() -> Void)?
    private(set) weak var project: ProjectStore?
    private let dot = StatusDotView(diameter: Metrics.dotLarge)
    private let name: TextLabel
    private let count: TextLabel
    private let close = ChromeButton(icon: .close, style: .tabClose)
    private let isSelected: Bool
    private var hovering = false {
        didSet { close.isHidden = !(isSelected || hovering) }
    }

    init(project: ProjectStore, isSelected: Bool) {
        self.project = project
        self.isSelected = isSelected
        name = TextLabel(
            project.project.name,
            font: isSelected ? DesignTokens.Text.bodyStrong.nsFont : DesignTokens.Text.body.nsFont,
            color: isSelected ? Theme.Color.textPrimary : Theme.Color.textBody
        )
        let tabCount = project.strip.tabs.count
        count = TextLabel(
            isSelected && tabCount > 1 ? "\(tabCount) tabs" : "",
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted
        )
        super.init(background: isSelected ? Theme.Color.surfaceChrome : nil)
        showsPointingHand = true
        dividers = [.right]
        let status = TitleBarView.status(of: project)
        // The project shown rings its news on the Workspaces item and the tab row instead.
        let unseen = isSelected ? nil : project.stripUnseenEvent
        dot.style = status.dotStyle
        dot.unseenRing = unseen?.dotStyle
        dot.toolTip = status.dotTip(unseen: unseen)
        toolTip = project.project.root.path(percentEncoded: false)
        close.iconSize = TitleBarMetrics.closeIcon
        close.toolTip = "Close project"
        close.onPress = { [weak self] in self?.onClose?() }
        close.isHidden = !isSelected
        [dot, name, count, close].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var fittingWidth: CGFloat {
        typealias Dims = TitleBarMetrics
        // The × keeps its room on every tab, so names do not move when it shows.
        var width =
            DesignTokens.Space.s16 + Metrics.dotLarge + DesignTokens.Space.s8 + name.fittingWidth + Dims.closeGap
            + Dims.closeButton + Dims.closeRightPadding
        if !count.stringValue.isEmpty { width += DesignTokens.Space.s8 + count.fittingWidth }
        return max(TitleBarMetrics.tabMinWidth, ceil(width))
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let dotSize = Metrics.dotLarge
        var x = DesignTokens.Space.s16
        dot.frame = NSRect(x: x, y: (height - dotSize) / 2, width: dotSize, height: dotSize)
        x += dotSize + DesignTokens.Space.s8
        typealias Dims = TitleBarMetrics
        let closeX = bounds.width - Dims.closeRightPadding - Dims.closeButton
        close.frame = NSRect(
            x: closeX,
            y: (height - Dims.closeButton) / 2,
            width: Dims.closeButton,
            height: Dims.closeButton
        )
        let countWidth = count.stringValue.isEmpty ? 0 : count.fittingWidth
        let countRoom = countWidth > 0 ? countWidth + DesignTokens.Space.s8 : 0
        let nameWidth = min(name.fittingWidth, max(0, closeX - Dims.closeGap - x - countRoom))
        place(name, x: x, height: height, width: nameWidth)
        if countWidth > 0 {
            place(count, x: x + nameWidth + DesignTokens.Space.s8, height: height, width: countWidth)
        }
    }

    override func updateTrackingAreas() {
        resetTrackingArea()
        super.updateTrackingAreas()
        hovering = isMouseInside
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
    }

    override func mouseDown(with event: NSEvent) {
        onSelect?()
        onPress?(event)
    }

    /// Starts dragging the tab between windows from the mouse move `event`, the tab's look under the mouse.
    func beginDraggingBetweenWindows(with event: NSEvent) {
        guard let project else { return }
        let item = NSPasteboardItem()
        item.setString(project.project.root.path(percentEncoded: false), forType: TitleBarView.projectTabType)
        let dragging = NSDraggingItem(pasteboardWriter: item)
        dragging.setDraggingFrame(bounds, contents: snapshot())
        beginDraggingSession(with: [dragging], event: event, source: self)
    }

    private func snapshot() -> NSImage {
        let image = NSImage(size: bounds.size)
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            image.addRepresentation(rep)
        }
        return image
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        guard operation == [] else { return }
        // Dropped on a window's content (not a title bar) counts as no move either.
        let overWindow = NSApp.windows.contains { $0.isVisible && $0.frame.contains(screenPoint) }
        if !overWindow { onDetach?(screenPoint) }
    }
}
