import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// How long ago something happened, in the short form of Welcome: `now`, `5m`, `2h`, `3d`, `1w`.
enum ShortAge {
    static func text(since date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        let minute = 60.0
        let hour = 60 * minute
        let day = 24 * hour
        switch seconds {
        case ..<minute: return "now"
        case ..<hour: return "\(Int(seconds / minute))m"
        case ..<day: return "\(Int(seconds / hour))h"
        case ..<(7 * day): return "\(Int(seconds / day))d"
        case ..<(30 * day): return "\(Int(seconds / (7 * day)))w"
        case ..<(365 * day): return "\(Int(seconds / (30 * day)))mo"
        default: return "\(Int(seconds / (365 * day)))y"
        }
    }
}

/// The first run: the mark, Open folder, folders the agent worked in and a warning without its program.
package final class FirstRunView: FlippedView {
    var onOpenFolder: (() -> Void)?
    /// Open folder on a server: the picker of the server named first; `nil` keeps Open folder on this Mac alone.
    var onOpenOnServer: ((String?) -> RemoteFolderModel?)?
    /// The servers Open folder offers besides this Mac.
    var machines: MachinesModel?
    var onChooseAgent: (() -> Void)?
    private let welcome: WelcomeStore
    private let scroll = ChromeScrollView()
    private let content = FlippedView()
    private let mark = MarkView()
    private let warning: AgentWarning
    private let openButton = WelcomeOpenButton(title: "Open folder…", shortcut: nil)
    private let heading = TextLabel(
        "",
        style: DesignTokens.Text.heading,
        color: Theme.Color.textPrimary
    )
    private let headingNote = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
    private let nothingFound = TextLabel(
        "",
        style: DesignTokens.Text.small,
        color: Theme.Color.textMuted
    )
    private var rows: [FoundRow] = []
    private var loop: ObservationLoop?

    init(welcome: WelcomeStore) {
        self.welcome = welcome
        let product = welcome.agent.productName
        warning = AgentWarning(agent: welcome.agent)
        super.init(frame: .zero)
        heading.stringValue = "Found in \(product)"
        nothingFound.stringValue = "No \(product) projects found yet."
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = content
        addSubview(scroll)
        let note = NSMutableAttributedString(
            string: "From ",
            attributes: [.font: DesignTokens.Text.small.nsFont, .foregroundColor: Theme.Color.textMuted.nsColor]
        )
        note.append(
            NSAttributedString(
                string: welcome.sessionsFolder,
                attributes: [
                    .font: DesignTokens.Text.monoSmall.nsFont, .foregroundColor: Theme.Color.textMuted.nsColor,
                ]
            )
        )
        note.append(
            NSAttributedString(
                string: " — open one to start",
                attributes: [.font: DesignTokens.Text.small.nsFont, .foregroundColor: Theme.Color.textMuted.nsColor]
            )
        )
        headingNote.attributedStringValue = note
        openButton.onPress = { [weak self] in self?.openFolder() }
        warning.onChoose = { [weak self] in self?.onChooseAgent?() }
        [mark, warning, openButton, heading, headingNote, nothingFound].forEach(content.addSubview)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Open folder: the Finder's panel on this Mac alone; with servers, a menu of this Mac and the servers, as on the
    /// list.
    private func openFolder() {
        guard let onOpenOnServer, let machines, machines.hasServers, let window else {
            onOpenFolder?()
            return
        }
        let entries = WelcomeOpenMenu.entries(
            servers: machines.servers,
            onThisMac: { [weak self] in self?.onOpenFolder?() },
            onServer: { [weak self] name in
                guard let window = self?.window, let picker = onOpenOnServer(name) else { return }
                MachineSheets.present(picker, over: window)
            }
        )
        PopupMenu(entries, width: WelcomeMetrics.menuWidth).show(
            in: window,
            anchor: openButton.convert(openButton.bounds, to: nil),
            placement: .belowTrailing,
            onClose: nil
        )
    }

    private func render() {
        openButton.showsChevron = onOpenOnServer != nil && machines?.hasServers == true
        warning.isHidden = !welcome.agentMissing
        warning.show(chosenIsWrong: welcome.chosenAgentIsWrong)
        let found = welcome.firstRunFound
        rows.forEach { $0.removeFromSuperview() }
        rows = found.map { project in
            let row = FoundRow(
                name: project.folder.lastPathComponent,
                path: welcome.displayPath(of: project.folder),
                sessions: project.sessions,
                when: ShortAge.text(since: project.lastActivity)
            )
            row.onClick = { [weak self] _ in self?.open(project.folder) }
            row.onOpen = { [weak self] in self?.open(project.folder) }
            content.addSubview(row)
            return row
        }
        heading.isHidden = found.isEmpty
        headingNote.isHidden = found.isEmpty
        nothingFound.isHidden = !found.isEmpty || !welcome.hasScanned
        needsLayout = true
    }

    private func open(_ folder: URL) {
        Task { await welcome.open(folder) }
    }

    override package func layout() {
        super.layout()
        typealias Dims = WelcomeMetrics
        scroll.frame = bounds
        let width = min(Dims.firstRunWidth, bounds.width)
        let inner = width - Dims.firstRunPadding.width * 2
        let left = (bounds.width - width) / 2 + Dims.firstRunPadding.width
        var y: CGFloat = 0
        mark.frame = NSRect(
            x: left + (inner - Dims.firstRunMark.width) / 2,
            y: y,
            width: Dims.firstRunMark.width,
            height: Dims.firstRunMark.height
        )
        y += Dims.firstRunMark.height
        if !warning.isHidden {
            y += Dims.warningGap
            let warningWidth = min(inner, warning.width)
            warning.frame = NSRect(
                x: left + (inner - warningWidth) / 2,
                y: y,
                width: warningWidth,
                height: Dims.warningHeight
            )
            y += Dims.warningHeight
        }
        y += Dims.buttonGap
        let buttonWidth = openButton.intrinsicContentSize.width
        openButton.frame = NSRect(
            x: left + (inner - buttonWidth) / 2,
            y: y,
            width: buttonWidth,
            height: Dims.primaryHeight
        )
        y += Dims.primaryHeight
        if !rows.isEmpty {
            y += Dims.foundGap
            let headingWidth = heading.fittingWidth
            let headingHeight = Dims.foundHeadingHeight - DesignTokens.Space.s8
            heading.frame = NSRect(x: left + Dims.rowPadding, y: y, width: headingWidth, height: headingHeight)
            let noteX = heading.frame.maxX + DesignTokens.Space.s10
            content.place(headingNote, x: noteX, top: y + 1, height: headingHeight, width: max(0, left + inner - noteX))
            content.place(heading, x: left + Dims.rowPadding, top: y, height: headingHeight, width: headingWidth)
            y += Dims.foundHeadingHeight
            for row in rows {
                row.frame = NSRect(x: left, y: y, width: inner, height: Dims.foundRowHeight)
                y += Dims.foundRowHeight
            }
        } else if !nothingFound.isHidden {
            y += Dims.foundGap
            let noteWidth = nothingFound.fittingWidth
            content.place(
                nothingFound,
                x: left + (inner - noteWidth) / 2,
                top: y,
                height: DesignTokens.Text.small.lineHeight,
                width: noteWidth
            )
            y += DesignTokens.Text.small.lineHeight
        }
        // The column sits in the middle of the area and scrolls once it is taller.
        let total = y + Dims.firstRunPadding.height * 2
        let height = max(bounds.height, total)
        let shift = (height - y) / 2
        for view in content.subviews { view.frame.origin.y += shift }
        content.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
    }
}

/// `claude not found in your PATH · How to install · Choose…` over the Open folder button; after
/// Choose… picked something that is not a program, `claude not found at the path you chose`.
private final class AgentWarning: Surface {
    var onChoose: (() -> Void)?
    private let dot = StatusDotView(.waiting, diameter: Metrics.dotMedium)
    private let message = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textPrimary)
    private let agent: AgentKind
    private let install = ChromeButton("How to install", style: .link)
    private let choose = ChromeButton("Choose…", style: .link)

    init(agent: AgentKind) {
        self.agent = agent
        super.init(
            background: Theme.Color.promptFill,
            border: Theme.Color.promptBorder,
            cornerRadius: DesignTokens.Radius.sm
        )
        show(chosenIsWrong: false)
        install.textFont = DesignTokens.Text.small.nsFont
        choose.textFont = DesignTokens.Text.small.nsFont
        install.onPress = {
            if let guide = agent.installGuide { NSWorkspace.shared.open(guide) }
        }
        choose.onPress = { [weak self] in self?.onChoose?() }
        [dot, message, install, choose].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Says where the program was not found: on `PATH`, or at the path the user chose.
    func show(chosenIsWrong: Bool) {
        let text = NSMutableAttributedString(
            string: agent.name,
            attributes: [
                .font: DesignTokens.Text.monoSmall.resized(to: DesignTokens.Text.small.size),
                .foregroundColor: Theme.Color.textPrimary.nsColor,
            ]
        )
        text.append(
            NSAttributedString(
                string: chosenIsWrong ? " not found at the path you chose" : " not found in your PATH",
                attributes: [.font: DesignTokens.Text.small.nsFont, .foregroundColor: Theme.Color.textPrimary.nsColor]
            )
        )
        guard message.attributedStringValue != text else { return }
        message.attributedStringValue = text
        needsLayout = true
    }

    var width: CGFloat {
        let gap = WelcomeMetrics.warningGap2
        return WelcomeMetrics.warningPadding * 2 + Metrics.dotMedium + gap + message.fittingWidth + gap
            + WelcomeMetrics.warningSpacer + gap + install.intrinsicContentSize.width + gap
            + choose.intrinsicContentSize.width
    }

    override func layout() {
        super.layout()
        let gap = WelcomeMetrics.warningGap2
        var x = WelcomeMetrics.warningPadding
        let side = Metrics.dotMedium
        dot.frame = NSRect(x: x, y: (bounds.height - side) / 2, width: side, height: side)
        x += side + gap
        let messageWidth = message.fittingWidth
        place(message, x: x, height: bounds.height, width: messageWidth)
        x += messageWidth + gap + WelcomeMetrics.warningSpacer + gap
        for button in [install, choose] {
            let width = button.intrinsicContentSize.width
            button.frame = NSRect(x: x, y: 0, width: width, height: bounds.height)
            x += width + gap
        }
    }
}

/// A folder the agent worked in: the whole row opens it; Open shows on hover.
private final class FoundRow: WelcomeHoverRow {
    var onOpen: (() -> Void)?
    private let icon = IconView(.folder, size: WelcomeMetrics.navIcon, color: Theme.Color.textMuted)
    private let name: TextLabel
    private let path: TextLabel
    private let sessions: TextLabel
    private let when: TextLabel
    private let open = ChromeButton("Open", style: .secondary)

    init(name: String, path: String, sessions: Int, when: String) {
        self.name = TextLabel(name, style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
        self.path = TextLabel(path, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        self.sessions = TextLabel(
            sessions == 1 ? "1 session" : "\(sessions) sessions",
            style: DesignTokens.Text.small,
            color: Theme.Color.textMuted
        )
        self.when = TextLabel(when, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        self.when.alignment = .right
        super.init(cornerRadius: DesignTokens.Radius.sm)
        dividers = [.top]
        dividerColor = Theme.Color.surfaceTitlebar
        toolTip = path
        open.textFont = DesignTokens.Text.small.nsFont
        open.isHidden = true
        open.onPress = { [weak self] in self?.onOpen?() }
        [icon, self.name, self.path, self.sessions, self.when, open].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hoverChanged() {
        background = isHovered ? Theme.Color.surfaceSidebar : nil
        open.isHidden = !isHovered
    }

    override func layout() {
        super.layout()
        let padding = WelcomeMetrics.rowPadding
        let gap = DesignTokens.Space.s12
        let side = WelcomeMetrics.navIcon
        icon.frame = NSRect(x: padding, y: (bounds.height - side) / 2, width: side, height: side)
        let openWidth = open.intrinsicContentSize.width
        var right = bounds.width - padding
        open.frame = NSRect(
            x: right - openWidth,
            y: (bounds.height - WelcomeMetrics.rowButtonHeight) / 2,
            width: openWidth,
            height: WelcomeMetrics.rowButtonHeight
        )
        right -= openWidth + gap
        let whenWidth = max(WelcomeMetrics.whenWidth, when.fittingWidth)
        place(when, x: right - whenWidth, height: bounds.height, width: whenWidth)
        right -= whenWidth + gap
        let sessionsWidth = sessions.fittingWidth
        place(sessions, x: right - sessionsWidth, height: bounds.height, width: sessionsWidth)
        right -= sessionsWidth + gap
        let x = padding + side + gap
        let textWidth = max(0, right - x)
        let nameHeight = DesignTokens.Text.body.lineHeight
        let pathHeight = DesignTokens.Text.monoSmall.lineHeight
        let top = (bounds.height - nameHeight - pathHeight) / 2
        name.frame = NSRect(x: x, y: top, width: textWidth, height: nameHeight)
        path.frame = NSRect(x: x, y: top + nameHeight, width: textWidth, height: pathHeight)
    }
}
