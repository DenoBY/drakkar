import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the setup strips: `min-height: 44px`, `padding: 7px 12px 7px 16px`, `gap: 10px`, a
/// 14-point warning sign or an 8-point dot, buttons 28 tall, × in 22.
private enum SetupStripMetrics {
    static let height: CGFloat = DesignTokens.Size.s44
    static let leading: CGFloat = DesignTokens.Space.s16
    static let trailing: CGFloat = DesignTokens.Space.s12
    static let gap: CGFloat = DesignTokens.Space.s10
    static let sign: CGFloat = 14
    static let buttonHeight: CGFloat = DesignTokens.Size.s28
    static let closeWidth: CGFloat = 22
    /// Labels carry a little slack on the right; the gaps take it back.
    static let slack: CGFloat = 2
}

/// What the strip's buttons do; the pane fills it.
struct SetupStripActions {
    var runSkipped: () -> Void
    var runAgain: () -> Void
    var startAnyway: () -> Void
    var editSettings: () -> Void
    /// Shows what the setup or the full setup printed.
    var showOutput: (SetupFailure, PendingWorkspaceCommands.Command) -> Void
    var dismiss: () -> Void
    var askAgent: () -> Void
    /// Ask the agent to fix on the Setup failed strip.
    var askToFix: () -> Void
    var dontShowAgain: () -> Void
}

/// The strip under a workspace's first pane after its setup was skipped, failed or stopped, after its
/// full setup failed or was stopped, or while `.env` points at main's database.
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
    private let startAnyway = ChromeButton("", style: .secondary)
    private let runAgain = ChromeButton("Run again", style: .primary)
    private let askAgent = ChromeButton("", style: .link)
    private let askToFix = ChromeButton("", style: .secondary)
    private let dontShow = ChromeButton("Don't show again", style: .link)
    private var status: WorkspaceSetupStatus?

    init() {
        super.init(background: Theme.Color.surfaceChrome)
        dividers = [.top]
        close.toolTip = "Hide"
        runSkipped.onPress = { [weak self] in self?.actions?.runSkipped() }
        close.onPress = { [weak self] in self?.actions?.dismiss() }
        showOutput.onPress = { [weak self] in
            guard let self, let status = self.status, let failure = Self.failure(in: status) else { return }
            self.actions?.showOutput(failure, Self.command(of: status))
        }
        edit.onPress = { [weak self] in self?.actions?.editSettings() }
        startAnyway.onPress = { [weak self] in self?.actions?.startAnyway() }
        runAgain.onPress = { [weak self] in self?.actions?.runAgain() }
        askAgent.onPress = { [weak self] in self?.actions?.askAgent() }
        askToFix.accentsAgentMark = true
        askToFix.onPress = { [weak self] in self?.actions?.askToFix() }
        dontShow.onPress = { [weak self] in self?.actions?.dontShowAgain() }
        [
            sign, dot, title, meta, detail, runSkipped, close, askToFix, showOutput, edit, startAnyway, runAgain,
            askAgent, dontShow,
        ]
        .forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `status`; the Ask buttons name `mainAgent`, which they start, and the rest the agent of the setup.
    func show(_ status: WorkspaceSetupStatus, mainAgent: AgentKind) {
        self.status = status
        askAgent.title = "Ask \(mainAgent.displayName) to set up"
        askToFix.title = "Ask \(mainAgent.mark) \(mainAgent.displayName) to fix"
        let isWarning = status == .sharedDatabase
        title.use(isWarning ? DesignTokens.Text.small : DesignTokens.Text.bodyStrong)
        title.color = isWarning ? Theme.Color.textBody : Theme.Color.textPrimary
        askToFix.isHidden = true
        switch status {
        case .sharedDatabase:
            title.stringValue = ".env is copied as is — this workspace uses the same database as main."
            meta.stringValue = ""
            detail.stringValue = ""
        case .setupReady(let ready):
            title.stringValue = "Setup ready"
            meta.stringValue = WorkspaceConfig.relativePath
            detail.stringValue = ready.isRunning ? "running…" : ""
            runSkipped.isEnabled = !ready.isRunning
        case .skipped(let skipped):
            title.stringValue = "Setup skipped"
            meta.stringValue = WorkspaceConfig.relativePath
            detail.stringValue = skipped.isRunning ? "running…" : "\(skipped.summary) did not run."
            runSkipped.isEnabled = !skipped.isRunning
        case .failed(let failure):
            showSetup(failure, stopped: false)
        case .stopped(let failure):
            showSetup(failure, stopped: true)
        case .fullSetupFailed(let failure), .fullSetupStopped(let failure):
            let time = failure.date.formatted(date: .omitted, time: .shortened)
            if case .fullSetupStopped = status {
                title.stringValue = "Full setup stopped"
                meta.stringValue = time
            } else {
                title.stringValue = "Full setup failed"
                meta.stringValue = failure.code.map { "(code \($0)) · \(time)" } ?? "(did not start) · \(time)"
            }
            detail.stringValue = failure.isRunning ? "running again…" : "the workspace stays light."
            startAnyway.isHidden = true
            [runAgain, showOutput].forEach { $0.isEnabled = !failure.isRunning }
        }
        let skipped = Self.failure(in: status) == nil
        // A stop is the user's own doing, not an error: the warning sign, as after a skip.
        let isFailed =
            switch status {
            case .failed, .fullSetupFailed: true
            default: false
            }
        sign.isHidden = isFailed
        runSkipped.isHidden = !skipped || isWarning
        close.isHidden = !skipped
        dot.isHidden = !isFailed
        [askAgent, dontShow].forEach { $0.isHidden = !isWarning }
        [showOutput, edit, runAgain].forEach { $0.isHidden = skipped }
        if skipped { startAnyway.isHidden = true }
        needsLayout = true
    }

    /// Fills the Setup failed strip, or Setup stopped with `stopped`; a workspace of several repositories
    /// names the projects that failed: `api, web · (code 1) · 15:04`.
    private func showSetup(_ failure: SetupFailure, stopped: Bool) {
        let time = failure.date.formatted(date: .omitted, time: .shortened)
        let projects = failure.projects.isEmpty ? [] : [failure.projects.joined(separator: ", ")]
        title.stringValue = stopped ? "Setup stopped" : "Setup failed"
        // Several projects that ended differently name no single code.
        let code = failure.code.map { "(code \($0))" } ?? (failure.projects.count > 1 ? nil : "(did not start)")
        meta.stringValue = (projects + (stopped ? [time] : [code, time].compactMap(\.self))).joined(separator: " · ")
        detail.stringValue =
            failure.isRunning
            ? "running again…"
            : failure.agentRuns
                ? "\(failure.agent.displayName) runs without it." : "\(failure.agent.displayName) was not started."
        startAnyway.title = "Start \(failure.agent.displayName) anyway"
        startAnyway.isHidden = failure.agentRuns
        askToFix.isHidden = stopped
        [runAgain, startAnyway, showOutput, askToFix].forEach { $0.isEnabled = !failure.isRunning }
    }

    /// The run a Setup or Full setup failed or stopped strip shows, `nil` for the other strips.
    private static func failure(in status: WorkspaceSetupStatus) -> SetupFailure? {
        switch status {
        case .failed(let failure), .stopped(let failure), .fullSetupFailed(let failure), .fullSetupStopped(let failure):
            failure
        default: nil
        }
    }

    /// The command a strip is about: the full setup on the Full setup strips, the setup on the others.
    private static func command(of status: WorkspaceSetupStatus) -> PendingWorkspaceCommands.Command {
        switch status {
        case .fullSetupFailed, .fullSetupStopped: .fullSetup
        default: .setup
        }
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
        for button in [dontShow, askAgent, runAgain, startAnyway, runSkipped, edit, showOutput, askToFix]
        where !button.isHidden {
            let width = button.intrinsicContentSize.width
            let buttonHeight = SetupStripMetrics.buttonHeight
            button.frame = NSRect(x: right - width, y: (height - buttonHeight) / 2, width: width, height: buttonHeight)
            right -= width + SetupStripMetrics.gap
        }
        for label in [title, meta, detail] {
            let width = min(label.fittingWidth, max(0, right - x))
            place(label, x: x, height: height, width: width)
            label.isHidden = label.stringValue.isEmpty || (width < label.fittingWidth && label !== title)
            x += width + SetupStripMetrics.gap - SetupStripMetrics.slack
        }
    }
}
