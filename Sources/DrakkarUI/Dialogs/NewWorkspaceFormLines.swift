import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

final class BranchProblemLine: FlippedView {
    private let dot = StatusDotView(.error, diameter: NewWorkspaceMetrics.errorDot)
    private let text = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.statusError)
    private let useFree = RichLink()

    /// Creates the line; `onUseFree` takes the free name it offers.
    init(onUseFree: @escaping () -> Void) {
        super.init(frame: .zero)
        useFree.onPress = onUseFree
        [dot, text, useFree].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ problem: BranchNameProblem?, freeBranch: String?) {
        isHidden = problem == nil
        useFree.isHidden = freeBranch == nil
        if let problem { text.attributedStringValue = Self.text(problem) }
        if let freeBranch { useFree.show([("Use ", false), (freeBranch, true)]) }
        needsLayout = true
    }

    private static func text(_ problem: BranchNameProblem) -> NSAttributedString {
        let color = Theme.Color.statusError.nsColor
        let parts: [(String, Bool)] =
            switch problem {
            case .taken(let branch): [("Taken: branch ", false), (branch, true), (" exists", false)]
            case .takenIn(let branch, let repository):
                [("Taken in \(repository): branch ", false), (branch, true), (" exists", false)]
            case .noLetters, .invalid: [(problem.message, false)]
            }
        let text = NSMutableAttributedString()
        for (part, mono) in parts {
            let font = mono ? DesignTokens.Text.monoSmall.nsFont : DesignTokens.Text.small.nsFont
            text.append(NSAttributedString(string: part, attributes: [.font: font, .foregroundColor: color]))
        }
        return text
    }

    override func layout() {
        super.layout()
        typealias Dims = NewWorkspaceMetrics
        dot.frame = NSRect(x: 0, y: Dims.errorDotTop, width: Dims.errorDot, height: Dims.errorDot)
        let textWidth = min(text.fittingWidth, bounds.width - Dims.errorTextOffset)
        text.frame = NSRect(x: Dims.errorTextOffset, y: 0, width: textWidth, height: Dims.line)
        let linkX = Dims.errorTextOffset + textWidth + Dims.errorLinkGap
        let linkWidth = max(0, min(useFree.fittingWidth, bounds.width - linkX))
        useFree.frame = NSRect(x: linkX, y: 0, width: linkWidth, height: Dims.line)
    }
}

/// The box of a base branch only on another machine: what to do, with Push and Use origin/….
final class BaseElsewhereBox: Surface {
    private let title = TextLabel("", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    private let text = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps()
    private let push = ChromeButton("", style: .link)
    private let useOrigin = ChromeButton("", style: .link)

    init(onPush: @escaping () -> Void, onUseOrigin: @escaping () -> Void) {
        super.init(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.md)
        [push, useOrigin].forEach { $0.textFont = DesignTokens.Text.small.nsFont }
        push.onPress = onPush
        useOrigin.onPress = onUseOrigin
        [title, text, push, useOrigin].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ elsewhere: NewWorkspaceForm.BaseElsewhere?, base: String) {
        isHidden = elsewhere == nil
        guard let elsewhere else { return }
        title.stringValue = "\(base) is only on \(elsewhere.machine)"
        text.stringValue =
            "\(elsewhere.chosen) gets code through git only. "
            + "Push the branch from \(elsewhere.machine), then \(elsewhere.chosen) fetches it."
        push.title = "Push \(base) on \(elsewhere.machine)…"
        useOrigin.title = "Use origin/\(base)"
        useOrigin.isEnabled = elsewhere.originRef != nil
        needsLayout = true
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        typealias Dims = NewWorkspaceMetrics
        return Dims.elsewherePadding * 2 + DesignTokens.Text.bodyStrong.lineHeight + Dims.elsewhereGap
            + text.fittingHeight(width: width - Dims.elsewherePadding * 2) + Dims.elsewhereGap + Dims.settingsLine
    }

    override func layout() {
        super.layout()
        typealias Dims = NewWorkspaceMetrics
        let padding = Dims.elsewherePadding
        let inner = bounds.width - padding * 2
        var y = padding
        let titleHeight = DesignTokens.Text.bodyStrong.lineHeight
        title.frame = NSRect(x: padding, y: y, width: inner, height: titleHeight)
        y += titleHeight + Dims.elsewhereGap
        let textHeight = text.fittingHeight(width: inner)
        text.frame = NSRect(x: padding, y: y, width: inner, height: textHeight)
        y += textHeight + Dims.elsewhereGap
        let pushWidth = push.intrinsicContentSize.width
        push.frame = NSRect(x: padding, y: y, width: pushWidth, height: Dims.settingsLine)
        useOrigin.frame = NSRect(
            x: padding + pushWidth + Dims.elsewhereLinkGap,
            y: y,
            width: useOrigin.intrinsicContentSize.width,
            height: Dims.settingsLine
        )
    }
}

final class WorkspaceSettingsLine: FlippedView {
    private let icon = IconView(.gear, size: NewWorkspaceMetrics.settingsIcon, color: Theme.Color.textMuted)
    private let text = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let link = ChromeButton("Workspace settings…", style: .link)
    private let source = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let warningIcon = IconView(
        .warning,
        size: NewWorkspaceMetrics.settingsIcon,
        color: Theme.Color.statusWaiting
    )
    private let warning = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.statusWaiting)
    private let ask = ChromeButton("", style: .link)
    private let hide = ChromeButton("Don't show again for this project", style: .link)
    private var showsWarning = false

    init(onOpen: @escaping () -> Void, onAskAgent: @escaping () -> Void, onHideWarning: @escaping () -> Void) {
        super.init(frame: .zero)
        source.alignment = .right
        warning.attributedStringValue = Self.warningLine
        [link, ask, hide].forEach { $0.textFont = DesignTokens.Text.small.nsFont }
        link.onPress = onOpen
        ask.onPress = onAskAgent
        hide.onPress = onHideWarning
        [icon, text, link, source, warningIcon, warning, ask, hide].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private static let warningLine: NSAttributedString = {
        let color = Theme.Color.statusWaiting.nsColor
        let text = NSMutableAttributedString()
        for (part, mono) in [
            (".env", true), (" is copied as is — this workspace will use the same database as main.", false),
        ] {
            let font = mono ? DesignTokens.Text.monoSmall.nsFont : DesignTokens.Text.small.nsFont
            text.append(NSAttributedString(string: part, attributes: [.font: font, .foregroundColor: color]))
        }
        return text
    }()

    /// Shows whose settings the link opens, `project` or a server's name, and where their setup is stored;
    /// the warning offers to ask `agent`.
    func show(owner: String, source: String, warns: Bool, agent: AgentKind) {
        text.stringValue = "Setup, teardown, copy: \(owner)"
        self.source.stringValue = source
        ask.title = "Ask \(agent.displayName) to set up"
        showsWarning = warns
        [warningIcon, warning, ask, hide].forEach { $0.isHidden = !warns }
        needsLayout = true
    }

    var height: CGFloat {
        typealias Dims = NewWorkspaceMetrics
        guard showsWarning else { return Dims.settingsLine }
        return Dims.settingsLine * 3 + Dims.warningGap + Dims.previewLineGap
    }

    override func layout() {
        super.layout()
        typealias Dims = NewWorkspaceMetrics
        let line = Dims.settingsLine
        let iconSize = Dims.settingsIcon
        icon.frame = NSRect(x: 0, y: (line - iconSize) / 2, width: iconSize, height: iconSize)
        let textX = iconSize + Dims.settingsGap
        let textWidth = text.fittingWidth
        text.frame = NSRect(x: textX, y: 0, width: textWidth, height: line)
        let linkX = textX + textWidth + Dims.wordGap
        let linkWidth = link.intrinsicContentSize.width
        link.frame = NSRect(x: linkX, y: 0, width: linkWidth, height: line)
        let sourceX = linkX + linkWidth + Dims.settingsGap
        source.frame = NSRect(x: sourceX, y: 1, width: max(0, bounds.width - sourceX), height: Dims.line)
        var y = line + Dims.warningGap
        warningIcon.frame = NSRect(x: 0, y: y + DesignTokens.Space.s2, width: iconSize, height: iconSize)
        warning.frame = NSRect(x: textX, y: y, width: max(0, bounds.width - textX), height: line)
        y += line + Dims.previewLineGap
        let askWidth = ask.intrinsicContentSize.width
        ask.frame = NSRect(x: textX, y: y, width: askWidth, height: line)
        let hideX = textX + askWidth + Dims.warningLinkGap
        hide.frame = NSRect(x: hideX, y: y, width: hide.intrinsicContentSize.width, height: line)
    }
}

/// What the workspace gets, `⎇ feature/x  ▭ ~/.drakkar/worktrees/…`: the folder wraps under the branch when both do
/// not fit.
final class WorkspacePreviewLine: FlippedView {
    private let branch = IconCaption(icon: .branch, color: Theme.Color.statusRemote)
    private let folder = IconCaption(icon: .folder, color: Theme.Color.textMuted)

    init() {
        super.init(frame: .zero)
        [branch, folder].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(branch: String, folder: String?) {
        self.branch.text = branch
        self.folder.text = folder ?? ""
        self.folder.isHidden = folder == nil
        needsLayout = true
    }

    func height(forWidth width: CGFloat) -> CGFloat { frames(width: width).folder.maxY }

    override func layout() {
        super.layout()
        (branch.frame, folder.frame) = frames(width: bounds.width)
    }

    private func frames(width: CGFloat) -> (branch: NSRect, folder: NSRect) {
        typealias Dims = NewWorkspaceMetrics
        let branchFrame = NSRect(x: 0, y: 0, width: min(branch.fittingWidth, width), height: Dims.line)
        guard !folder.isHidden else { return (branchFrame, NSRect(x: 0, y: 0, width: 0, height: Dims.line)) }
        let folderWidth = folder.fittingWidth
        var origin = NSPoint(x: branchFrame.maxX + Dims.previewGap, y: 0)
        if origin.x + folderWidth > width { origin = NSPoint(x: 0, y: Dims.line + Dims.previewLineGap) }
        let size = NSSize(width: min(folderWidth, width - origin.x), height: Dims.line)
        return (branchFrame, NSRect(origin: origin, size: size))
    }
}
