import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the Move to Trash dialog.
private enum TrashDialogMetrics {
    static let width = Scale.length(520)
    /// A line of WHAT GOES or WARNINGS: at least 24 tall, 3 above and below, a 14-point icon 8 from the text.
    static let rowMinHeight: CGFloat = DesignTokens.Space.s24
    static let rowPadding: CGFloat = DesignTokens.Space.s3
    static let icon: CGFloat = 14
    /// A caption's height, its text at the bottom.
    static let captionHeight = Scale.length(22)
}

/// Move to Trash… and Delete on <server>…: what goes, what stays and what would be lost, then Cancel and the
/// destructive action, ⌘↵ for it.
@MainActor
struct ProjectTrashDialog {
    let dialog: DialogView
    let cancel: ChromeButton
    let confirm: ChromeButton
    /// Asks again, as the user confirms, what refuses the action.
    let refusals: TrashRefusals
    private let body: TrashBody

    /// Builds the dialog; the caller wires the buttons and shows it.
    ///
    /// - Parameters:
    ///   - facts: What goes and what would be lost; the sizes may come later (``update(_:)``).
    ///   - programs: The command lines running in front of the project's shells.
    ///   - agent: The agent whose sessions stay, by name: `Claude`.
    ///   - sessionsFolder: Where they stay: `~/.claude/projects`.
    init(_ facts: ProjectTrashFacts, programs: [String], agent: String, sessionsFolder: String) {
        body = TrashBody(facts, programs: programs, agent: agent, sessionsFolder: sessionsFolder)
        let action = facts.server == nil ? "Move to Trash" : "Delete"
        cancel = ChromeButton("Cancel", style: .plain)
        confirm = ChromeButton(action, style: .destructive)
        dialog = DialogView(
            title: Self.title(facts),
            width: TrashDialogMetrics.width,
            body: body,
            hint: [.confirm(action.lowercased()), .cancel],
            buttons: [cancel, confirm]
        )
        dialog.requiresCommandForDefault = true
        refusals = TrashRefusals(body: body, confirm: confirm, dialog: dialog)
    }

    /// Shows the sizes once they are counted.
    func update(_ facts: ProjectTrashFacts) {
        body.update(facts)
        dialog.bodyDidResize()
    }

    /// `Move Primrose to the Trash?`, `… on this Mac?` while its place on a server stays, `Delete api on dev-1?`.
    static func title(_ facts: ProjectTrashFacts) -> String {
        if let server = facts.server { return "Delete \(facts.name) on \(server)?" }
        if facts.keptOn != nil { return "Move \(facts.name) to the Trash on this Mac?" }
        return "Move \(facts.name) to the Trash?"
    }

    /// The line under the title: what goes, how long Undo lasts, and what happens after.
    static func summary(_ facts: ProjectTrashFacts) -> String {
        if let server = facts.server {
            return "\(server) has no Trash. Undo brings it back for 2 minutes; then Drakkar erases it from \(server)’s "
                + "disk, and it can’t be recovered."
        }
        if facts.keptOn != nil {
            return "This Mac’s folder and what Drakkar made for it here go to the Trash. Undo brings it back for "
                + "2 minutes; then the files stay in the macOS Trash."
        }
        guard facts.hasData else { return "The folder goes to the Trash; Undo brings it back for 2 minutes." }
        let teardown = facts.hasTeardown && !facts.workspaces.isEmpty ? "the workspaces’ teardown runs and " : ""
        return "The folder and everything Drakkar made for it go to the Trash. Undo brings all of it back for "
            + "2 minutes; then \(teardown)the files stay in the macOS Trash."
    }

    /// `1.4 GB`; `counting…` before the count, `empty` for nothing.
    static func size(_ bytes: Int64?) -> String {
        guard let bytes else { return "counting…" }
        guard bytes > 0 else { return "empty" }
        return bytes.formatted(.byteCount(style: .file).locale(Locale(identifier: "en_US")))
    }
}

/// What refuses the dialog's action, asked again as the user confirms; it holds the dialog weakly, so the dialog's own
/// closures may keep it.
@MainActor
final class TrashRefusals {
    private weak var body: TrashBody?
    private weak var confirm: ChromeButton?
    private weak var dialog: DialogView?

    fileprivate init(body: TrashBody, confirm: ChromeButton, dialog: DialogView) {
        self.body = body
        self.confirm = confirm
        self.dialog = dialog
    }

    /// Asks `refusal` again as the user confirms.
    ///
    /// When it gives a reason, the action does not go: the reason shows in red under the summary and the action is
    /// grey, until `refusal` answers `nil` while the dialog shows.
    ///
    /// - Returns: True when the action may go on.
    func allows(_ refusal: @escaping () -> String?) -> Bool {
        // ⌘↵ reaches here while the action is grey.
        guard let body, confirm?.isEnabled == true else { return false }
        guard refusal() != nil else { return true }
        body.watch = ObservationLoop { [weak body, weak confirm, weak dialog] in
            let why = refusal()
            confirm?.isEnabled = why == nil
            guard let body, body.refusal != why else { return }
            body.show(refusal: why)
            dialog?.bodyDidResize()
            if why == nil { body.watch?.cancel() }
        }
        return false
    }
}

/// A line of the dialog: the icon, the text with mono parts, a line under it and the size at the right.
private struct TrashLine {
    var icon: Icon
    var text: [(String, Bool)]
    var detail: String?
    var size: String?
    var warns = false
    /// A line under it cut to the width, and what follows it uncut: `git: fatal: not a git repository…` and
    /// ` · 2 more`.
    var reason: (text: String, more: String)?
}

/// The dialog's body: the summary, WHAT GOES, what stays and WARNINGS.
private final class TrashBody: FlippedView, DialogBody {
    private let programs: [String]
    private let agent: String
    private let sessionsFolder: String
    private var parts: [Part] = []
    private var facts: ProjectTrashFacts
    /// Why the action was refused as the user confirmed, `nil` while it is not.
    private(set) var refusal: String?
    /// Follows the refusal until it ends.
    var watch: ObservationLoop? {
        didSet { oldValue?.cancel() }
    }

    /// A view of the body, how tall it is at a width, and the space above it.
    private struct Part {
        let view: NSView
        let height: (CGFloat) -> CGFloat
        let gap: CGFloat
    }

    init(_ facts: ProjectTrashFacts, programs: [String], agent: String, sessionsFolder: String) {
        self.programs = programs
        self.agent = agent
        self.sessionsFolder = sessionsFolder
        self.facts = facts
        super.init(frame: .zero)
        build(facts)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func update(_ facts: ProjectTrashFacts) {
        self.facts = facts
        build(facts)
        needsLayout = true
    }

    func show(refusal: String?) {
        self.refusal = refusal
        build(facts)
        needsLayout = true
    }

    private func build(_ facts: ProjectTrashFacts) {
        subviews.forEach { $0.removeFromSuperview() }
        parts = []
        let summary = TextLabel(
            ProjectTrashDialog.summary(facts),
            style: DesignTokens.Text.body,
            color: Theme.Color.textBody
        )
        .wraps()
        add(summary, gap: 0)
        if let refusal {
            add(
                TextLabel(refusal, style: DesignTokens.Text.small, color: Theme.Color.statusError).wraps(),
                gap: DesignTokens.Space.s8
            )
        }
        let goes = Self.goes(facts)
        let warnings = Self.warnings(facts, programs: programs)
        if goes.count > 1 || !warnings.isEmpty { add(Self.caption("WHAT GOES"), gap: DesignTokens.Space.s4) }
        for line in goes { add(LineView(line), gap: 0) }
        if let stays = Self.stays(facts, agent: agent, sessionsFolder: sessionsFolder) {
            add(
                TextLabel(stays, style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps(),
                gap: DesignTokens.Space.s8
            )
        }
        guard !warnings.isEmpty else { return }
        add(Self.caption("WARNINGS"), gap: DesignTokens.Space.s4)
        for line in warnings { add(LineView(line), gap: 0) }
    }

    private func add(_ view: NSView, gap: CGFloat) {
        addSubview(view)
        let height: (CGFloat) -> CGFloat =
            switch view {
            case let label as TextLabel: { label.fittingHeight(width: $0) }
            case let line as LineView: { line.height(forWidth: $0) }
            default: { _ in TrashDialogMetrics.captionHeight }
            }
        parts.append(Part(view: view, height: height, gap: parts.isEmpty ? 0 : gap))
    }

    private static func caption(_ title: String) -> NSView {
        let label = TextLabel(title, style: DesignTokens.Text.labelCaps, color: Theme.Color.textMuted)
        let holder = FlippedView()
        holder.addSubview(label)
        label.frame = NSRect(
            x: 0,
            y: TrashDialogMetrics.captionHeight - DesignTokens.Text.labelCaps.lineHeight,
            width: label.fittingWidth,
            height: DesignTokens.Text.labelCaps.lineHeight
        )
        return holder
    }

    /// The folder, the workspaces, the copies and Drakkar's data, as far as the project has them.
    private static func goes(_ facts: ProjectTrashFacts) -> [TrashLine] {
        let path = (facts.root.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
        let shown = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        var lines: [TrashLine]
        if let server = facts.server {
            lines = [
                TrashLine(
                    icon: .server,
                    text: [(shown, true), (" on \(server)", false)],
                    size: ProjectTrashDialog.size(facts.folderBytes)
                )
            ]
        } else {
            lines = [TrashLine(icon: .folder, text: [(shown, true)], size: ProjectTrashDialog.size(facts.folderBytes))]
        }
        let count = facts.workspaces.count
        if count > 0 {
            var name = count == 1 ? "1 workspace" : "\(count) workspaces"
            if let server = facts.server {
                name += " on \(server)"
            } else if facts.keptOn != nil {
                name += " on this Mac"
            }
            var detail: [String] = []
            if facts.server == nil, let folder = facts.workspacesFolder {
                detail.append("in " + Self.folderName(folder, of: facts))
            }
            if facts.hasTeardown {
                detail.append(count == 1 ? "teardown drops its database" : "teardown drops their databases")
            }
            lines.append(
                TrashLine(
                    icon: .branch,
                    text: [(name, false)],
                    detail: detail.isEmpty ? nil : detail.joined(separator: " · "),
                    size: ProjectTrashDialog.size(facts.workspaceBytes)
                )
            )
        }
        if !facts.copies.isEmpty {
            let copies = facts.copies.count == 1 ? "1 agent copy" : "\(facts.copies.count) agent copies"
            lines.append(
                TrashLine(icon: .branch, text: [(copies, false)], size: ProjectTrashDialog.size(facts.copyBytes))
            )
        }
        if facts.hasData {
            let data =
                facts.keptOn != nil
                ? "Drakkar’s tabs of this Mac’s copy"
                : "Drakkar’s tabs, Backlog, review notes and settings of the project"
            lines.append(TrashLine(icon: .database, text: [(data, false)]))
        }
        return lines
    }

    /// `~/.drakkar/worktrees/primrose-77c1e0a2`; a folder inside the project as `drakkar/.worktrees`.
    private static func folderName(_ folder: URL, of facts: ProjectTrashFacts) -> String {
        let path = folder.path(percentEncoded: false)
        let root = facts.root.path(percentEncoded: false)
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        let rootTrimmed = root.hasSuffix("/") ? String(root.dropLast()) : root
        if trimmed.hasPrefix(rootTrimmed + "/") {
            return facts.root.lastPathComponent + trimmed.dropFirst(rootTrimmed.count)
        }
        return (trimmed as NSString).abbreviatingWithTildeInPath
    }

    /// What stays of the project: the agent's sessions, or its place on a server.
    private static func stays(_ facts: ProjectTrashFacts, agent: String, sessionsFolder: String) -> String? {
        if let server = facts.keptOn {
            return
                "Its place on \(server) stays, with its workspaces and Backlog: \(facts.name) stays in the list as a "
                + "project on \(server)."
        }
        guard facts.hasData, !sessionsFolder.isEmpty else { return nil }
        if let server = facts.server { return "\(agent)’s sessions on \(server) stay in its \(sessionsFolder)." }
        return "\(agent)’s sessions stay in \(sessionsFolder)."
    }

    /// Only what would be lost: the open project, working agents, programs, uncommitted files, branches not on origin,
    /// and that some of it could not be read.
    private static func warnings(_ facts: ProjectTrashFacts, programs: [String]) -> [TrashLine] {
        var lines: [TrashLine] = []
        func warn(_ text: [(String, Bool)]) { lines.append(TrashLine(icon: .warning, text: text, warns: true)) }
        if facts.isOpen { warn([("\(facts.name) is open: it closes first", false)]) }
        for place in facts.working {
            warn([
                (
                    "\(place.agent.name) is \(place.status == .working ? "working" : "waiting") in \(place.name) — it stops",
                    false
                )
            ])
        }
        if !programs.isEmpty {
            var text: [(String, Bool)] = [
                (
                    programs.count == 1
                        ? "1 program runs in terminals: " : "\(programs.count) programs run in terminals: ", false
                )
            ]
            for (index, program) in programs.prefix(RunningPrograms.named).enumerated() {
                if index > 0 { text.append((", ", false)) }
                text.append((program, true))
            }
            if programs.count > RunningPrograms.named {
                text.append((" and \(programs.count - RunningPrograms.named) more", false))
            }
            warn(text)
        }
        for copy in facts.uncommitted {
            warn([("\(copy.copy): \(copy.files) uncommitted \(copy.files == 1 ? "file" : "files")", false)])
        }
        if !facts.unpushed.isEmpty {
            let shown = facts.unpushed.prefix(3).map { branch in
                guard let commits = branch.commits else { return "\(branch.branch): not pushed anywhere" }
                return "\(branch.branch): \(commits) \(commits == 1 ? "commit" : "commits") not on origin"
            }
            let more = facts.unpushed.count > 3 ? " · \(facts.unpushed.count - 3) more" : ""
            warn([(shown.joined(separator: " · ") + more, false)])
        }
        if let first = facts.unread.first {
            // A server has no Trash: what goes there is gone.
            let fate = facts.server == nil ? "they go to the Trash too" : "they are erased too"
            var line = TrashLine(
                icon: .warning,
                text: [("Some workspaces or changes could not be read — \(fate)", false)],
                warns: true
            )
            line.reason = (first, facts.unread.count > 1 ? " · \(facts.unread.count - 1) more" : "")
            lines.append(line)
        }
        return lines
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let insets = DialogMetrics.bodyInsets
        let inner = width - insets.left - insets.right
        return insets.top + parts.reduce(0) { $0 + $1.gap + $1.height(inner) } + insets.bottom
    }

    override func layout() {
        super.layout()
        let insets = DialogMetrics.bodyInsets
        let inner = bounds.width - insets.left - insets.right
        var y = insets.top
        for part in parts {
            y += part.gap
            let height = part.height(inner)
            part.view.frame = NSRect(x: insets.left, y: y, width: inner, height: height)
            y += height
        }
    }
}

/// One line of WHAT GOES or WARNINGS.
private final class LineView: FlippedView {
    private let icon: IconView
    private let text: TextLabel
    private let detail: TextLabel?
    private let size: TextLabel?
    /// The reason cut to the width and what follows it, in place of `detail`.
    private let reason: (text: TextLabel, more: TextLabel)?

    init(_ line: TrashLine) {
        icon = IconView(
            line.icon,
            size: TrashDialogMetrics.icon,
            color: line.warns ? Theme.Color.statusWaiting : Theme.Color.textMuted
        )
        text = TextLabel("", style: DesignTokens.Text.body, color: Theme.Color.textBody).wraps()
        let words = NSMutableAttributedString()
        for (part, mono) in line.text {
            let style =
                mono ? DesignTokens.Text.code.resizedStyle(DesignTokens.Text.small.size) : DesignTokens.Text.body
            let color = mono ? Theme.Color.textPrimary : Theme.Color.textBody
            words.append(
                NSAttributedString(string: part, attributes: [.font: style.nsFont, .foregroundColor: color.nsColor])
            )
        }
        text.attributedStringValue = words
        detail = line.detail.map { TextLabel($0, style: DesignTokens.Text.small, color: Theme.Color.textMuted).wraps() }
        size = line.size.map { TextLabel($0, style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted) }
        size?.alignment = .right
        reason = line.reason.map {
            (
                TextLabel($0.text, style: DesignTokens.Text.small, color: Theme.Color.textMuted),
                TextLabel($0.more, style: DesignTokens.Text.small, color: Theme.Color.textMuted)
            )
        }
        super.init(frame: .zero)
        [icon, text, detail, size, reason?.text, reason?.more].compactMap(\.self).forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var textX: CGFloat { TrashDialogMetrics.icon + DesignTokens.Space.s8 }

    private func textWidth(_ width: CGFloat) -> CGFloat {
        let sizeWidth = size.map { $0.fittingWidth + DesignTokens.Space.s8 } ?? 0
        return max(0, width - textX - sizeWidth)
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let inner = textWidth(width)
        let reasonHeight = reason == nil ? 0 : DesignTokens.Text.small.lineHeight
        let lines = text.fittingHeight(width: inner) + (detail?.fittingHeight(width: inner) ?? 0) + reasonHeight
        return max(TrashDialogMetrics.rowMinHeight, lines + TrashDialogMetrics.rowPadding * 2)
    }

    override func layout() {
        super.layout()
        let padding = TrashDialogMetrics.rowPadding
        let line = DesignTokens.Text.body.lineHeight
        let side = TrashDialogMetrics.icon
        icon.frame = NSRect(x: 0, y: padding + (line - side) / 2, width: side, height: side)
        let width = textWidth(bounds.width)
        let textHeight = text.fittingHeight(width: width)
        text.frame = NSRect(x: textX, y: padding, width: width, height: textHeight)
        if let detail {
            detail.frame = NSRect(
                x: textX,
                y: padding + textHeight,
                width: width,
                height: detail.fittingHeight(width: width)
            )
        }
        if let reason {
            let height = DesignTokens.Text.small.lineHeight
            let moreWidth = min(reason.more.fittingWidth, width)
            let textWidth = min(reason.text.fittingWidth, width - moreWidth)
            reason.text.frame = NSRect(x: textX, y: padding + textHeight, width: textWidth, height: height)
            reason.more.frame = NSRect(x: textX + textWidth, y: padding + textHeight, width: moreWidth, height: height)
        }
        if let size {
            let sizeWidth = size.fittingWidth
            size.frame = NSRect(
                x: bounds.width - sizeWidth,
                y: padding + (line - DesignTokens.Text.monoSmall.lineHeight) / 2,
                width: sizeWidth,
                height: DesignTokens.Text.monoSmall.lineHeight
            )
        }
    }
}
