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

/// The first run: the mark, Open folder and the folders the agents worked in; without an agent, installing one first.
package final class FirstRunView: FlippedView {
    var onOpenFolder: (() -> Void)?
    /// Open folder on a server: the picker of the server named first; `nil` keeps Open folder on this Mac alone.
    var onOpenOnServer: ((String?) -> RemoteFolderModel?)?
    /// The servers Open folder offers besides this Mac.
    var machines: MachinesModel?
    /// Asks where the program of an agent is.
    var onChooseAgent: ((AgentKind) -> Void)?
    private let welcome: WelcomeStore
    private let scroll = ChromeScrollView()
    private let content = FlippedView()
    private let mark = MarkView()
    private let openButton = WelcomeOpenButton(title: "Open folder…", shortcut: nil)
    /// Open folder while the first step is another.
    private let laterOpenButton = ChromeButton("Open folder…", icon: .folder, style: .secondary)
    private let installHeading = TextLabel(
        "Install an agent to start",
        style: DesignTokens.Text.heading,
        color: Theme.Color.textPrimary
    )
    private let installNote = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textMuted)
    private var installRows: [InstallRow] = []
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
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = content
        addSubview(scroll)
        openButton.onPress = { [weak self] in self?.openFolder() }
        laterOpenButton.onPress = { [weak self] in self?.openFolder() }
        [mark, installHeading, installNote, openButton, laterOpenButton, heading, headingNote, nothingFound]
            .forEach(content.addSubview)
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
        let button = shownOpenButton
        PopupMenu(entries, width: WelcomeMetrics.menuWidth).show(
            in: window,
            anchor: button.convert(button.bounds, to: nil),
            placement: .belowTrailing,
            onClose: nil
        )
    }

    private var shownOpenButton: NSView { openButton.isHidden ? laterOpenButton : openButton }

    /// Heads the folders: of one agent with where it keeps its sessions, of several with their names.
    private func nameFound(of agents: [AgentKind]) {
        let names = agents.map(\.productName)
        guard agents.count == 1, let name = names.first else {
            heading.stringValue = "Found in your sessions"
            headingNote.attributedStringValue = Self.note([("\(names.sentenceList) — open one to start", false)])
            nothingFound.stringValue = "No projects found in your sessions yet."
            return
        }
        heading.stringValue = "Found in \(name)"
        nothingFound.stringValue = "No \(name) projects found yet."
        let folder = agents[0].definition?.profile.program?.sessionsFolder ?? ""
        headingNote.attributedStringValue = Self.note([
            ("From ", false), (folder, true), (" — open one to start", false),
        ])
    }

    private static func note(_ parts: [(text: String, isMono: Bool)]) -> NSAttributedString {
        let note = NSMutableAttributedString()
        for part in parts {
            let style = part.isMono ? DesignTokens.Text.monoSmall : DesignTokens.Text.small
            note.append(
                NSAttributedString(
                    string: part.text,
                    attributes: [.font: style.nsFont, .foregroundColor: Theme.Color.textMuted.nsColor]
                )
            )
        }
        return note
    }

    private func render() {
        let agents = welcome.firstRunAgents
        let missing = agents == .missing
        let showsChevron = onOpenOnServer != nil && machines?.hasServers == true
        openButton.showsChevron = showsChevron
        laterOpenButton.trailingIcon = showsChevron ? .chevronDown : nil
        openButton.isHidden = missing
        laterOpenButton.isHidden = !missing
        installHeading.isHidden = !missing
        installNote.isHidden = !missing
        showInstall(missing ? AgentKind.offered : [])
        var installed: [AgentKind] = []
        if case .installed(let kinds) = agents { installed = kinds }
        nameFound(of: installed)
        let found = welcome.firstRunFound
        rows.forEach { $0.removeFromSuperview() }
        rows = found.map { project in
            let row = FoundRow(
                project,
                path: welcome.displayPath(of: project.folder),
                namesAgents: installed.count > 1
            )
            row.onClick = { [weak self] _ in self?.open(project.folder) }
            row.onOpen = { [weak self] in self?.open(project.folder) }
            content.addSubview(row)
            return row
        }
        heading.isHidden = found.isEmpty
        headingNote.isHidden = found.isEmpty
        nothingFound.isHidden = !found.isEmpty || !welcome.hasScanned || installed.isEmpty
        needsLayout = true
    }

    private func showInstall(_ agents: [AgentKind]) {
        let names = agents.map(\.productName).sentenceList
        installNote.stringValue = "Drakkar runs \(names)." + (agents.count > 1 ? " One is enough." : "")
        installRows.forEach { $0.removeFromSuperview() }
        installRows = agents.map { kind in
            let row = InstallRow(kind, wrongPath: welcome.wrongPath(of: kind))
            row.onChoose = { [weak self] in self?.onChooseAgent?(kind) }
            content.addSubview(row)
            return row
        }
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
        if !installRows.isEmpty {
            y += Dims.installGap
            for (label, style) in [(installHeading, DesignTokens.Text.heading), (installNote, DesignTokens.Text.body)] {
                let labelWidth = min(inner, label.fittingWidth)
                content.place(
                    label,
                    x: left + (inner - labelWidth) / 2,
                    top: y,
                    height: style.lineHeight,
                    width: labelWidth
                )
                y += style.lineHeight + Dims.installNoteGap
            }
            y += Dims.installListGap
            for row in installRows {
                row.frame = NSRect(x: left, y: y, width: inner, height: Dims.foundRowHeight)
                y += Dims.foundRowHeight
            }
        }
        y += Dims.buttonGap
        let button = shownOpenButton
        let buttonWidth = button.intrinsicContentSize.width
        button.frame = NSRect(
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

/// An agent to install: its mark, name and maker, then How to install and Choose… for one that is there already.
private final class InstallRow: Surface {
    var onChoose: (() -> Void)?
    private let mark: TextLabel
    private let name: TextLabel
    private let note: TextLabel
    private let install = ChromeButton("How to install", style: .link)
    private let choose = ChromeButton("Choose…", style: .link)

    /// `wrongPath` is the path the user chose, where no program is.
    init(_ kind: AgentKind, wrongPath: String?) {
        mark = TextLabel(mark: kind, font: DesignTokens.Text.heading.nsFont)
        name = TextLabel(kind.productName, style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
        note = TextLabel(
            wrongPath == nil ? kind.definition.map { "by \($0.maker)" } ?? "" : "not found at the path you chose",
            style: DesignTokens.Text.small,
            color: wrongPath == nil ? Theme.Color.textMuted : Theme.Color.statusError
        )
        super.init()
        dividers = [.top]
        dividerColor = Theme.Color.surfaceTitlebar
        note.toolTip = wrongPath
        install.isHidden = kind.installGuide == nil
        install.onPress = {
            if let guide = kind.installGuide { NSWorkspace.shared.open(guide) }
        }
        choose.toolTip = "Already installed? Show where it is"
        choose.onPress = { [weak self] in self?.onChoose?() }
        for link in [install, choose] { link.textFont = DesignTokens.Text.small.nsFont }
        [mark, name, note, install, choose].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let gap = DesignTokens.Space.s12
        var right = bounds.width - WelcomeMetrics.rowPadding
        for link in [choose, install] where !link.isHidden {
            let width = link.intrinsicContentSize.width
            link.frame = NSRect(x: right - width, y: 0, width: width, height: bounds.height)
            right -= width + DesignTokens.Space.s16
        }
        var x = WelcomeMetrics.rowPadding
        for label in [mark, name] {
            let width = label.fittingWidth
            place(label, x: x, height: bounds.height, width: width)
            x += width + gap
        }
        place(note, x: x, height: bounds.height, width: max(0, min(note.fittingWidth, right - x)))
    }
}

/// A folder the agents worked in: the whole row opens it; Open shows on hover.
private final class FoundRow: WelcomeHoverRow {
    var onOpen: (() -> Void)?
    private let icon = IconView(.folder, size: WelcomeMetrics.navIcon, color: Theme.Color.textMuted)
    private let name: TextLabel
    private let path: TextLabel
    /// The sessions: one count, or one of each agent behind its mark.
    private let counts: [TextLabel]
    private let when: TextLabel
    private let open = ChromeButton("Open", style: .secondary)

    init(_ project: AgentProject, path: String, namesAgents: Bool) {
        name = TextLabel(
            project.folder.lastPathComponent,
            style: DesignTokens.Text.bodyStrong,
            color: Theme.Color.textPrimary
        )
        self.path = TextLabel(path, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
        counts =
            namesAgents
            ? project.work.map(Self.count(of:))
            : [
                TextLabel(
                    plural(project.sessions, "session"),
                    style: DesignTokens.Text.small,
                    color: Theme.Color.textMuted
                )
            ]
        when = TextLabel(
            ShortAge.text(since: project.lastActivity),
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted
        )
        when.alignment = .right
        super.init(cornerRadius: DesignTokens.Radius.sm)
        dividers = [.top]
        dividerColor = Theme.Color.surfaceTitlebar
        toolTip = path
        open.textFont = DesignTokens.Text.small.nsFont
        open.isHidden = true
        open.onPress = { [weak self] in self?.onOpen?() }
        ([icon, name, self.path, when, open] + counts).forEach(addSubview)
    }

    /// `✻ 12`, the mark in the agent's colour.
    private static func count(of work: AgentProject.Work) -> TextLabel {
        let font = DesignTokens.Text.small.nsFont
        let text = NSMutableAttributedString(attributedString: AgentMark.string(of: work.agent, font: font))
        text.append(
            NSAttributedString(
                string: " \(work.sessions)",
                attributes: [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
            )
        )
        let label = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textMuted)
        label.attributedStringValue = text
        label.toolTip = "\(work.agent.displayName): \(plural(work.sessions, "session"))"
        return label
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
        for count in counts.reversed() {
            let width = count.fittingWidth
            place(count, x: right - width, height: bounds.height, width: width)
            right -= width + gap
        }
        let x = padding + side + gap
        let textWidth = max(0, right - x)
        let nameHeight = DesignTokens.Text.body.lineHeight
        let pathHeight = DesignTokens.Text.monoSmall.lineHeight
        let top = (bounds.height - nameHeight - pathHeight) / 2
        name.frame = NSRect(x: x, y: top, width: textWidth, height: nameHeight)
        path.frame = NSRect(x: x, y: top + nameHeight, width: textWidth, height: pathHeight)
    }
}
