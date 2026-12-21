import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

// MARK: - File tabs

/// How a file's tab in the project's strip names its file: the copy after the name and the tooltip.
enum FileTabLook {
    /// The copy and machine of a file, `main · dev-1`: the tooltip has them, the edits are saved there.
    static func place(of document: EditorDocument, in store: FilesStore) -> String {
        [store.name(of: document.copy), store.serverName].compactMap(\.self).joined(separator: " · ")
    }

    /// The text after the file's name: its place, or nothing for a file of this Mac's main checkout, whose branch the
    /// title bar names already.
    static func copyName(of document: EditorDocument, in store: FilesStore) -> String {
        store.serverName != nil || document.copy != store.project?.main.path ? place(of: document, in: store) : ""
    }

    /// The tooltip of a file's tab: its place and path, and for unsaved edits when they get saved.
    ///
    /// Whatever stops the save, the tab says only that the edits are not saved: the bar over the file and the status
    /// bar say why.
    static func toolTip(of document: EditorDocument, in store: FilesStore) -> String {
        let place = "\(self.place(of: document, in: store)) · \(document.path)"
        guard document.isDirty else { return place }
        return place + "\nNot saved yet: it saves by itself after a pause in typing, or now with ⌘S"
    }
}

// MARK: - Banner

/// Calls `tick` every 5 seconds while it runs, so that "10 s ago" in a bar stays true.
final class AgeClock {
    private let tick: () -> Void
    private var task: Task<Void, Never>?

    init(_ tick: @escaping () -> Void) {
        self.tick = tick
    }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                self.tick()
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}

/// The yellow bar when the agent changed the file under unsaved edits: three ways out.
package final class ConflictBanner: Surface {
    var onShowDifference: (() -> Void)?
    var onTakeTheirs: (() -> Void)?
    var onKeepMine: (() -> Void)?
    var onClose: (() -> Void)?
    /// False where Merge… cannot open: Show difference stays out of the bar.
    var offersDifference = true
    /// True where the editor is narrow, as in Settings: the message wraps and the bar grows with it, by
    /// ``fittingHeight(width:)``; Files keeps one line cut at the buttons.
    var wrapsMessage = false {
        didSet { if wrapsMessage { _ = message.wraps() } }
    }
    private let star = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.accent)
    private let message = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textPrimary)
    private let show = ChromeButton("Show difference", style: .secondary)
    private let take = ChromeButton("Take \(AgentKind.defaultAgent.name)'s", style: .secondary)
    private let keep = ChromeButton("Keep mine", style: .secondary)
    private let close = ChromeButton("Close tab", style: .secondary)
    private var conflict: ExternalChange?
    private lazy var clock = AgeClock { [weak self] in self?.updateMessage() }

    init() {
        super.init(background: Theme.Color.promptFill)
        dividers = [.bottom]
        dividerColor = Theme.Color.promptBorder
        close.toolTip = "Close the tab without writing your edits"
        for button in [show, take, keep, close] {
            button.textFont = DesignTokens.Text.small.nsFont
            button.textColor = Theme.Color.textPrimary
        }
        show.onPress = { [weak self] in self?.onShowDifference?() }
        take.onPress = { [weak self] in self?.onTakeTheirs?() }
        keep.onPress = { [weak self] in self?.onKeepMine?() }
        close.onPress = { [weak self] in self?.onClose?() }
        [star, message, show, take, keep, close].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var isHidden: Bool {
        didSet { if isHidden { clock.stop() } }
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { clock.stop() }
    }

    func show(_ conflict: ExternalChange) {
        self.conflict = conflict
        let gone = conflict.kind.isGone
        show.isHidden = gone || !offersDifference
        take.isHidden = gone
        close.isHidden = !gone
        keep.isHidden = !conflict.canKeepMine
        take.title = conflict.agent.map { "Take \($0.name)'s" } ?? "Take the disk version"
        star.isHidden = conflict.agent == nil
        if let agent = conflict.agent {
            star.showMark(of: agent)
        }
        updateMessage()
        clock.start()
        needsLayout = true
    }

    /// The first sentence: who changed the file and when.
    static func sentence(conflict: ExternalChange?, now: Date = .now) -> String {
        guard let conflict else { return "" }
        let ago = age(of: conflict.date, now: now)
        switch conflict.kind {
        case .changed:
            if let agent = conflict.agent {
                return "\(agent.name) changed this file \(ago), while you were editing it."
            }
            return "This file changed on disk \(ago), while you were editing it."
        case .deleted:
            if let agent = conflict.agent {
                return "\(agent.name) deleted or moved this file \(ago). Your text is only in this tab."
            }
            return "This file was deleted or moved \(ago). Your text is only in this tab."
        case .unreadable(let reason):
            return "\(reason) now (\(ago)). Your text is only in this tab."
        }
    }

    static func age(of date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "\(max(1, seconds / 5 * 5)) s ago" }
        if seconds < 3600 { return "\(seconds / 60) min ago" }
        return "\(seconds / 3600) h ago"
    }

    private func updateMessage() {
        let ending = conflict?.kind.isGone == true ? "" : " Choose which version to keep."
        let text = Self.sentence(conflict: conflict) + ending
        guard message.stringValue != text else { return }
        message.stringValue = text
        // "55 s ago" turning "1 min ago" can take another line.
        if wrapsMessage { superview?.needsLayout = true }
    }

    /// The bar's height at `width`: the Files bar's, or more for a message that wraps onto more lines.
    func fittingHeight(width: CGFloat) -> CGFloat {
        typealias Dims = FilesMetrics
        guard wrapsMessage else { return Dims.bannerHeight }
        let span = messageSpan(width: width)
        let text = message.fittingHeight(width: span.width)
        return max(Dims.bannerHeight, text + DesignTokens.Space.s4 * 2)
    }

    /// Where the message starts and how wide it may be at the bar's `width`, between the mark and the buttons.
    private func messageSpan(width: CGFloat) -> (x: CGFloat, width: CGFloat) {
        typealias Dims = FilesMetrics
        var right = width - Dims.barPadding
        for button in [close, keep, take, show] where !button.isHidden {
            right -= button.intrinsicContentSize.width + Dims.barGap
        }
        var x = Dims.barPadding
        if !star.isHidden { x += star.fittingWidth + Dims.barGap - DesignTokens.Space.s4 }
        return (x, max(0, right - x))
    }

    override package func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let height = bounds.height
        var right = bounds.width - Dims.barPadding
        for button in [close, keep, take, show] where !button.isHidden {
            placeBannerButton(button, right: &right)
        }
        if !star.isHidden {
            place(star, x: Dims.barPadding, height: height, width: star.fittingWidth)
        }
        let span = messageSpan(width: bounds.width)
        guard wrapsMessage else {
            place(message, x: span.x, height: height, width: span.width)
            return
        }
        let textHeight = min(height, message.fittingHeight(width: span.width))
        message.frame = NSRect(
            x: span.x,
            y: ((height - textHeight) / 2).rounded(),
            width: span.width,
            height: textHeight
        )
    }
}

/// The red bar when a save failed: the reason and Try again; ⌘S does the same.
///
/// Autosave makes saving invisible, so a failure must not be: the text exists only in the tab.
package final class SaveFailedBanner: Surface {
    var onTryAgain: (() -> Void)?
    private let icon = PathIconView(
        Icon.alert.pathData,
        size: FilesMetrics.bannerIcon,
        color: Theme.Color.statusError,
        lineWidth: FilesMetrics.bannerIconStroke
    )
    private let message = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textPrimary)
    private let keys = KeyHintLine([KeyHint("⌘S", "try again")])
    private let tryAgain = ChromeButton("Try again", style: .secondary)

    init() {
        super.init(background: Theme.Color.statusErrorFill)
        dividers = [.bottom]
        dividerColor = Theme.Color.statusError
        tryAgain.toolTip = "Try again (⌘S)"
        tryAgain.textFont = DesignTokens.Text.small.nsFont
        tryAgain.textColor = Theme.Color.textPrimary
        tryAgain.onPress = { [weak self] in self?.onTryAgain?() }
        [icon, message, keys, tryAgain].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(name: String, reason: String) {
        message.stringValue = Self.sentence(name: name, reason: reason)
        message.toolTip = message.stringValue
        needsLayout = true
    }

    /// Builds the banner's text.
    ///
    /// `Couldn’t save conn.py: permission denied. Your edits are only in this tab.`
    static func sentence(name: String, reason: String) -> String {
        let trimmed = reason.trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        return "Couldn’t save \(name): \(trimmed). Your edits are only in this tab."
    }

    override package func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let height = bounds.height
        var right = bounds.width - Dims.barPadding
        placeBannerButton(tryAgain, right: &right)
        let iconSize = Dims.bannerIcon
        icon.frame = NSRect(x: Dims.barPadding, y: (height - iconSize) / 2, width: iconSize, height: iconSize)
        let x = icon.frame.maxX + Dims.barGap - DesignTokens.Space.s2
        // The key hint line gives way when the message would not fit whole: the tooltip still has the key.
        let keysWidth = keys.fittingWidth
        keys.isHidden = right - keysWidth - Dims.barGap - x < message.fittingWidth
        if !keys.isHidden {
            place(keys, x: right - keysWidth, height: height, width: keysWidth)
            right -= keysWidth + Dims.barGap
        }
        place(message, x: x, height: height, width: max(0, right - x))
    }
}

/// The yellow bar that asks once per project whether its language servers may start: a server can
/// run the repository's code.
final class ServerPermissionBar: Surface {
    var onStart: (() -> Void)?
    var onNotNow: (() -> Void)?
    private let icon = PathIconView(
        Icon.warning.pathData,
        size: FilesMetrics.bannerIcon,
        color: Theme.Color.statusWaiting
    )
    private let message = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textPrimary).wraps(lines: 2)
    private let start = ChromeButton("Start", style: .secondary)
    private let notNow = ChromeButton("Not now", style: .secondary)

    init() {
        super.init(background: Theme.Color.promptFill)
        dividers = [.bottom]
        dividerColor = Theme.Color.promptBorder
        start.toolTip = "Start the language servers in every copy of this project, now and after a relaunch"
        notNow.toolTip = "Keep them off until Drakkar starts again; a click on “off” in the status bar starts them"
        for button in [start, notNow] {
            button.textFont = DesignTokens.Text.small.nsFont
            button.textColor = Theme.Color.textPrimary
        }
        start.onPress = { [weak self] in self?.onStart?() }
        notNow.onPress = { [weak self] in self?.onNotNow?() }
        [icon, message, start, notNow].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(project: String) {
        message.stringValue = Self.sentence(project: project)
        message.toolTip = message.stringValue
        needsLayout = true
    }

    /// Builds the question.
    static func sentence(project: String) -> String {
        "Language servers can run code from \(project): build scripts, plugins named in its config. "
            + "Start them for this project?"
    }

    override package func layout() {
        super.layout()
        typealias Dims = FilesMetrics
        let height = bounds.height
        var right = bounds.width - Dims.barPadding
        for button in [notNow, start] {
            placeBannerButton(button, right: &right)
        }
        let iconSize = Dims.bannerIcon
        icon.frame = NSRect(x: Dims.barPadding, y: (height - iconSize) / 2, width: iconSize, height: iconSize)
        let x = icon.frame.maxX + Dims.barGap
        let width = max(0, right - x)
        // The question wraps onto a second line in a narrow window, centred like a one-line message.
        let textHeight = min(height, message.fittingHeight(width: width))
        message.frame = NSRect(x: x, y: ((height - textHeight) / 2).rounded(), width: width, height: textHeight)
    }
}

extension Surface {
    /// Puts a banner's button against `right`, centred in the bar, and moves `right` past it and the gap.
    fileprivate func placeBannerButton(_ button: NSView, right: inout CGFloat) {
        typealias Dims = FilesMetrics
        let width = button.intrinsicContentSize.width
        button.frame = NSRect(
            x: right - width,
            y: (bounds.height - Dims.bannerButtonHeight) / 2,
            width: width,
            height: Dims.bannerButtonHeight
        )
        right -= width + Dims.barGap
    }
}

// MARK: - Delete

/// Delete… from the tree: a small confirmation; the file goes to the macOS Trash.
enum TrashDialog {
    static func make(_ request: DeleteRequest, absolutePath: String, answer: @escaping (Bool) -> Void) -> DialogView {
        let name = (request.path as NSString).lastPathComponent
        let first = TextLabel(
            "It goes to the macOS Trash; you can put it back from there.",
            style: DesignTokens.Text.body,
            color: Theme.Color.textBody
        ).wraps()
        let path = TextLabel(absolutePath, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        path.lineBreakMode = .byTruncatingMiddle
        var parts: [NSView] = [first, path]
        if request.isFolder, request.fileCount > 0 {
            let files = "The \(plural(request.fileCount, "file")) inside " + (request.fileCount == 1 ? "goes" : "go")
            parts.append(TextLabel("\(files) with it.", style: DesignTokens.Text.small, color: Theme.Color.textBody))
        }
        if request.closesTabs {
            parts.append(TextLabel("Its tab closes too.", style: DesignTokens.Text.small, color: Theme.Color.textMuted))
        }
        let cancel = ChromeButton("Cancel", style: .plain)
        let trash = ChromeButton("Move to Trash", style: .destructive)
        let dialog = DialogView(
            title: "Delete \(name)?",
            width: FilesMetrics.deleteDialogWidth,
            body: TextDialogBody(parts, spacing: DesignTokens.Space.s6),
            hint: [.confirm("move to Trash"), .cancel],
            buttons: [cancel, trash]
        )
        dialog.requiresCommandForDefault = true
        cancel.onPress = { answer(false) }
        trash.onPress = { answer(true) }
        dialog.onCancel = { answer(false) }
        dialog.onDefault = { answer(true) }
        return dialog
    }
}
