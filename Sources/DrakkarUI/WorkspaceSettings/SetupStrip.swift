import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the setup strips of `Errors.dc.html` (block 3): `min-height: 44px`, `padding: 7px 12px 7px
/// 16px`, `gap: 10px`, a 14-point warning sign or an 8-point dot, buttons 28 tall, × in 22.
private enum SetupStripMetrics {
    static let height: CGFloat = 44
    static let leading: CGFloat = 16
    static let trailing: CGFloat = 12
    static let gap: CGFloat = 10
    static let sign: CGFloat = 14
    static let buttonHeight: CGFloat = 28
    static let closeWidth: CGFloat = 22
    static let closeIcon: CGFloat = 12
    /// Labels carry a little slack on the right; the gaps take it back.
    static let slack: CGFloat = 2
}

/// What the strip's buttons do; the pane fills it.
struct SetupStripActions {
    var runSkipped: () -> Void
    var runAgain: () -> Void
    var startAnyway: () -> Void
    var editSettings: () -> Void
    var showOutput: (SetupFailure) -> Void
    var dismiss: () -> Void
}

/// The strip under a workspace's first pane after its setup was skipped or failed.
final class SetupStrip: Surface {
    static let height = SetupStripMetrics.height

    var actions: SetupStripActions?
    private let sign = IconView(.warning, size: SetupStripMetrics.sign, color: Theme.Color.statusWaiting)
    private let dot = StatusDotView(.error, diameter: Metrics.dotLarge)
    private let title = TextLabel("", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    private let meta = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let detail = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let runSkipped = ChromeButton("Run setup now", style: .secondary)
    private let close = ChromeButton(icon: .close, style: .toolbar)
    private let showOutput = ChromeButton("Show output", style: .plain)
    private let edit = ChromeButton("Edit settings…", style: .plain)
    private let startAnyway = ChromeButton("Start claude anyway", style: .secondary)
    private let runAgain = ChromeButton("Run again", style: .primary)
    private var status: WorkspaceSetupStatus?

    init() {
        super.init(background: Theme.Color.surfaceChrome)
        dividers = [.top]
        runSkipped.toolTip = "Runs the setup in this workspace now, under the running claude"
        close.toolTip = "Hide"
        showOutput.toolTip = "The end of what the setup printed"
        edit.toolTip = "Workspace settings of the project"
        startAnyway.toolTip = "Starts claude in the folder as it is"
        runAgain.toolTip = "Runs the same commands again; claude starts when they pass"
        runSkipped.onPress = { [weak self] in self?.actions?.runSkipped() }
        close.onPress = { [weak self] in self?.actions?.dismiss() }
        showOutput.onPress = { [weak self] in
            guard let self, case .failed(let failure) = self.status else { return }
            self.actions?.showOutput(failure)
        }
        edit.onPress = { [weak self] in self?.actions?.editSettings() }
        startAnyway.onPress = { [weak self] in self?.actions?.startAnyway() }
        runAgain.onPress = { [weak self] in self?.actions?.runAgain() }
        [sign, dot, title, meta, detail, runSkipped, close, showOutput, edit, startAnyway, runAgain].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ status: WorkspaceSetupStatus) {
        self.status = status
        switch status {
        case .skipped(let skipped):
            title.stringValue = "Setup skipped"
            meta.stringValue = WorkspaceConfig.relativePath
            detail.stringValue = skipped.isRunning ? "running…" : "\(skipped.summary) did not run."
            runSkipped.isEnabled = !skipped.isRunning
        case .failed(let failure):
            title.stringValue = "Setup failed"
            let time = failure.date.formatted(date: .omitted, time: .shortened)
            meta.stringValue = failure.code.map { "(code \($0)) · \(time)" } ?? "(did not start) · \(time)"
            detail.stringValue =
                failure.isRunning
                ? "running again…" : failure.agentRuns ? "claude runs without it." : "claude was not started."
            startAnyway.isHidden = failure.agentRuns
            [runAgain, startAnyway, showOutput].forEach { $0.isEnabled = !failure.isRunning }
        }
        let skipped = if case .skipped = status { true } else { false }
        sign.isHidden = !skipped
        runSkipped.isHidden = !skipped
        close.isHidden = !skipped
        dot.isHidden = skipped
        [showOutput, edit, runAgain].forEach { $0.isHidden = skipped }
        if skipped { startAnyway.isHidden = true }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        var x = SetupStripMetrics.leading
        let mark: NSView = sign.isHidden ? dot : sign
        let markSize = mark === sign ? SetupStripMetrics.sign : Metrics.dotLarge
        mark.frame = NSRect(x: x, y: (height - markSize) / 2, width: markSize, height: markSize)
        x += markSize + SetupStripMetrics.gap
        var right = bounds.width - SetupStripMetrics.trailing
        if !close.isHidden {
            let size = SetupStripMetrics.closeWidth
            close.frame = NSRect(x: right - size, y: (height - size) / 2, width: size, height: size)
            right -= size + SetupStripMetrics.gap
        }
        for button in [runAgain, startAnyway, runSkipped, edit, showOutput] where !button.isHidden {
            let width = button.intrinsicContentSize.width
            let buttonHeight = SetupStripMetrics.buttonHeight
            button.frame = NSRect(x: right - width, y: (height - buttonHeight) / 2, width: width, height: buttonHeight)
            right -= width + SetupStripMetrics.gap
        }
        for label in [title, meta, detail] {
            let width = min(label.fittingWidth, max(0, right - x))
            place(label, x: x, height: height, width: width)
            label.isHidden = width < label.fittingWidth && label !== title
            x += width + SetupStripMetrics.gap - SetupStripMetrics.slack
        }
    }
}
