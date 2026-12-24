import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The bottom bar of the Scratch window, about its tab in front: the server with its round trip and the folder, then
/// what the agent reported of its model and context as the project window's bar shows it, or the shell's name.
final class ScratchStatusBar: Surface {
    struct Content {
        var folder: String
        var server: ScratchTabServer?
        var machines: MachinesModel?
        /// What the agent reported and the parts the user ticked; `nil` for a shell and before the first report.
        var usage: (report: AgentUsage, parts: StatusBarParts)?
        var shell: String?
    }

    private let server = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let roundTrip = RoundTripWatch()
    private let folder = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let trailing = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private var content: Content?

    init() {
        super.init(background: Theme.Color.surfaceTitlebar)
        dividers = [.top]
        roundTrip.onChange = { [weak self] in self?.needsLayout = true }
        [server, roundTrip.label, folder, trailing].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ content: Content) {
        self.content = content
        server.stringValue = content.server?.name ?? ""
        server.isHidden = content.server == nil
        roundTrip.follow(content.server?.name, in: content.machines, link: content.server?.link)
        folder.toolTip = content.folder
        trailing.toolTip = content.usage.flatMap { UsageText.toolTip($0.report) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let content else { return }
        typealias Dims = SidebarMetrics
        let height = bounds.height
        let gap = Dims.statusGap - Dims.labelSlack
        let font = DesignTokens.Text.monoSmall.nsFont
        func measure(_ text: String) -> CGFloat {
            ceil((text as NSString).size(withAttributes: [.font: font]).width) + Dims.labelSlack
        }
        let leading = [server, roundTrip.label].filter { !$0.isHidden }
        let leadingWidth = leading.reduce(0) { $0 + $1.fittingWidth + gap }
        var right = bounds.width - Dims.statusPadding + Dims.labelSlack / 2
        let shortest = StatusBarFit.shortenings(of: content.folder).last ?? content.folder
        let text = trailingText(of: content, font: font) { pieces in
            UsageBarFit.fit(
                available: bounds.width - Dims.statusPadding * 2,
                left: leadingWidth + measure(shortest),
                details: 0
            ) { fold in measure(pieces(fold).map(\.text).joined()) + gap }.fold
        }
        trailing.isHidden = text.length == 0
        if trailing.attributedStringValue != text { trailing.attributedStringValue = text }
        if !trailing.isHidden {
            let width = trailing.fittingWidth
            place(trailing, x: right - width, height: height, width: width)
            right -= width + gap
        }
        var x = Dims.statusPadding
        for label in leading {
            let width = label.fittingWidth
            place(label, x: x, height: height, width: width)
            x += width + gap
        }
        let shown = StatusBarFit.shown(content.folder, width: right - x, measure: measure)
        if folder.stringValue != shown { folder.stringValue = shown }
        folder.isHidden = shown.isEmpty
        place(folder, x: x, height: height, width: folder.fittingWidth)
    }

    private func trailingText(
        of content: Content,
        font: NSFont,
        fold: ((UsageFold) -> [UsagePiece]) -> UsageFold
    ) -> NSAttributedString {
        guard let usage = content.usage else {
            return UsageText.attributed([UsagePiece(content.shell ?? "")], font: font)
        }
        let pieces = { (fold: UsageFold) in UsageText.pieces(usage.report, parts: usage.parts, fold: fold) }
        return UsageText.attributed(pieces(fold(pieces)), font: font)
    }
}
