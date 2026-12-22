import AppKit
import DrakkarCore
import DrakkarState

/// A machine's problem once above the list of its things: a grey dot for an offline machine, a red one for an
/// expired sign-in, a spinner while the user's Reconnect runs; the sentence, the muted lines of why and when, and the
/// link under it.
final class MachineBannerView: Surface {
    var onAction: (() -> Void)?
    private let dot = StatusDotView(.quiet, diameter: Metrics.dotLarge)
    private let spinner = SpinnerView(
        diameter: SpinnerMetrics.diameter,
        line: SpinnerMetrics.line,
        arc: Theme.Color.statusWorking
    )
    private let text = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody).wraps()
    private let detail = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let link = ChromeButton("", style: .link)
    private(set) var banner: MachineProblem?
    /// Ticks the countdown to the next attempt once a second while there is one.
    private var countdown: Timer?

    init() {
        super.init(
            background: Theme.Color.surfaceChrome,
            border: Theme.Color.borderDivider,
            cornerRadius: DesignTokens.Radius.sm
        )
        link.onPress = { [weak self] in self?.onAction?() }
        [dot, spinner, text, detail, link].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ banner: MachineProblem, text words: String? = nil) {
        self.banner = banner
        let reconnecting = banner.kind == .reconnecting
        dot.style = banner.kind == .signInExpired ? .error : .quiet
        dot.isHidden = reconnecting
        spinner.isHidden = !reconnecting
        spinner.isSpinning = reconnecting
        text.stringValue = words ?? banner.text
        link.title = banner.action ?? ""
        link.isHidden = banner.action == nil
        showDetail()
        countdown?.invalidate()
        countdown = nil
        if banner.kind == .offline, banner.retry?.attempt == nil, banner.retry?.nextAt != nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.showDetail() }
            }
            RunLoop.main.add(timer, forMode: .common)
            countdown = timer
        }
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Out of the window the countdown has no one to tell.
        if window == nil {
            countdown?.invalidate()
            countdown = nil
        }
    }

    private func showDetail() {
        let lines = banner?.detail(now: Date()) ?? []
        detail.stringValue = lines.joined(separator: "\n")
        detail.isHidden = lines.isEmpty
    }

    private var textX: CGFloat { MachineMetrics.bannerPadding.width + Metrics.dotLarge + DesignTokens.Space.s8 }

    /// Its height at `width`: the sentence wrapped, the muted lines, the link's line under them.
    func height(forWidth width: CGFloat) -> CGFloat {
        let textWidth = max(0, width - textX - MachineMetrics.bannerPadding.width)
        let detailHeight = detail.isHidden ? 0 : detail.fittingHeight(width: textWidth)
        let linkHeight = link.isHidden ? 0 : DesignTokens.Text.small.lineHeight
        return MachineMetrics.bannerPadding.height * 2 + text.fittingHeight(width: textWidth) + detailHeight
            + linkHeight
    }

    override func layout() {
        super.layout()
        typealias Dims = MachineMetrics
        let padding = Dims.bannerPadding
        let line = DesignTokens.Text.small.lineHeight
        dot.frame = NSRect(
            x: padding.width,
            y: padding.height + (line - Metrics.dotLarge) / 2,
            width: Metrics.dotLarge,
            height: Metrics.dotLarge
        )
        // The spinner stands where the dot does, centred on its column.
        let side = SpinnerMetrics.diameter
        spinner.frame = NSRect(
            x: padding.width + (Metrics.dotLarge - side) / 2,
            y: padding.height + (line - side) / 2,
            width: side,
            height: side
        )
        let width = max(0, bounds.width - textX - padding.width)
        let textHeight = text.fittingHeight(width: width)
        text.frame = NSRect(x: textX, y: padding.height, width: width, height: textHeight)
        let detailHeight = detail.isHidden ? 0 : detail.fittingHeight(width: width)
        detail.frame = NSRect(x: textX, y: padding.height + textHeight, width: width, height: detailHeight)
        let linkWidth = link.intrinsicContentSize.width
        link.frame = NSRect(
            x: textX,
            y: padding.height + textHeight + detailHeight,
            width: min(linkWidth, width),
            height: line
        )
    }
}
