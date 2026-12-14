import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the confirmations before busy agents stop, in the style of the project close dialog.
private enum BusyAgentsMetrics {
    static let width = Scale.length(460)
    /// Places listed by name; more are counted.
    static let listed = 6
    /// A project's caps header above its places, 4 points below the place before it.
    static let headerHeight: CGFloat = DesignTokens.Space.s24
    static let headerGap: CGFloat = DesignTokens.Space.s4
}

/// A confirmation before busy agents stop, as on quit or when a project tab closes: a summary, the
/// places they work in, on quit the background activities under them, Cancel and a destructive action.
@MainActor
struct BusyAgentsDialog {
    let dialog: DialogView
    let cancel: ChromeButton
    let confirm: ChromeButton

    /// Builds the dialog; the caller wires the buttons and shows it.
    ///
    /// - Parameters:
    ///   - title: Such as "Quit Drakkar?".
    ///   - consequence: What the action does to the agents, after the count of them.
    ///   - places: The places with busy agents to list.
    ///   - action: Title of the destructive button.
    ///   - note: What else works, such as "2 agent worktrees still working".
    ///   - tasks: The background activities quitting stops, listed under the places.
    ///   - extra: Views under the list, such as "Don't ask again".
    init(
        title: String,
        consequence: String,
        places: [BusyPlace],
        action: String,
        note: String? = nil,
        tasks: [Activity] = [],
        extra: [NSView] = []
    ) {
        let parts = Self.parts(places, consequence: consequence, note: note, tasks: tasks) + extra
        cancel = ChromeButton("Cancel", style: .plain)
        confirm = ChromeButton(action, style: .destructive)
        dialog = DialogView(
            title: title,
            width: BusyAgentsMetrics.width,
            body: TextDialogBody(parts, spacing: DesignTokens.Space.s8),
            hint: [.confirm("\(action.lowercased())"), .cancel],
            buttons: [cancel, confirm]
        )
    }

    /// The summary, the places and the background activities under it, as the dialog's body shows them.
    ///
    /// - Parameters:
    ///   - places: The places with busy agents to list.
    ///   - consequence: What the action does to the agents, after the count of them.
    ///   - note: What else works, such as "2 agent worktrees still working".
    ///   - tasks: The background activities the action stops.
    /// - Returns: The views, top to bottom.
    static func parts(_ places: [BusyPlace], consequence: String, note: String?, tasks: [Activity]) -> [NSView] {
        var parts: [NSView] = [
            TextLabel(
                summary(places, consequence: consequence, note: note, tasks: tasks.count),
                style: DesignTokens.Text.body,
                color: Theme.Color.textBody
            )
            .wraps()
        ]
        if !places.isEmpty { parts.append(PlaceList(places)) }
        if !tasks.isEmpty { parts.append(TaskList(tasks)) }
        return parts
    }

    /// "4 agents are still working or waiting for you." followed by `consequence`.
    ///
    /// `note` comes before it: "2 agent worktrees still working.", then the background activities: "3 tasks are still
    /// running."
    static func summary(_ places: [BusyPlace], consequence: String, note: String? = nil, tasks: Int = 0) -> String {
        var sentences: [String] = []
        let agents = places.reduce(0) { $0 + $1.agents }
        if agents > 0 {
            let count = agents == 1 ? "An agent is" : "\(agents) agents are"
            sentences.append("\(count) still working or waiting for you.")
        }
        if let note { sentences.append("\(note).") }
        if tasks > 0 { sentences.append(tasks == 1 ? "A task is still running." : "\(tasks) tasks are still running.") }
        return (sentences + [consequence]).joined(separator: " ")
    }

    /// What the action does to the agents and the background activities, after the count of them.
    ///
    /// One agent alone: `Quitting stops it; its session can be resumed later.`; one among background activities:
    /// `stops them; its session…`; more agents or working agent worktrees: `stops them; their sessions…`; the
    /// activities alone: `Quitting stops it:`, listed after it.
    ///
    /// - Parameters:
    ///   - verb: `Quitting`, `Restarting`, `Closing`.
    ///   - resumed: When the sessions can be resumed, such as `later` or `after the update`.
    ///   - places: The places with busy agents.
    ///   - note: The line of the working agent worktrees, when there are any.
    ///   - tasks: How many background activities the action stops.
    /// - Returns: The sentence.
    static func consequence(
        _ verb: String,
        resumed: String,
        places: [BusyPlace],
        note: String? = nil,
        tasks: Int = 0
    ) -> String {
        let agents = places.reduce(0) { $0 + $1.agents }
        if agents == 0, note == nil { return tasks == 1 ? "\(verb) stops it:" : "\(verb) stops them:" }
        if agents == 1, note == nil {
            return "\(verb) stops \(tasks == 0 ? "it" : "them"); its session can be resumed \(resumed)."
        }
        return "\(verb) stops them; their sessions can be resumed \(resumed)."
    }

    /// What a place's note says it is, in the sidebar's words.
    static func kindNote(_ kind: BusyPlace.Kind) -> String {
        switch kind {
        case .yourBranch: "your branch"
        case .yourFolder: "your folder"
        case .workspace: "workspace"
        case .agentWorktree: "agent worktree"
        case .external: "external"
        case .scratch: "scratch"
        case .inbox: "inbox"
        }
    }
}

/// The places in a busy-agents confirmation, under a caps header per project, at most ``BusyAgentsMetrics/listed`` and then `and N more`.
private final class PlaceList: FlippedView {
    private struct Row {
        let view: NSView
        let height: CGFloat
        /// Space above it.
        let gap: CGFloat
    }

    private var rows: [Row] = []

    init(_ places: [BusyPlace]) {
        super.init(frame: .zero)
        let shown = Array(places.prefix(BusyAgentsMetrics.listed))
        var project: String?
        for place in shown {
            if place.project != project {
                let header = TextLabel(
                    place.project.uppercased(),
                    style: DesignTokens.Text.labelCaps,
                    color: Theme.Color.textMuted
                )
                let gap = rows.isEmpty ? 0 : BusyAgentsMetrics.headerGap
                rows.append(Row(view: header, height: BusyAgentsMetrics.headerHeight, gap: gap))
            }
            project = place.project
            let line = PlaceLine(
                agent: place.agent,
                name: place.name,
                kind: place.kind,
                agents: place.agents,
                status: place.status
            )
            rows.append(Row(view: line, height: line.fittingSize.height, gap: 0))
        }
        if places.count > shown.count {
            let more = TextLabel(
                "and \(places.count - shown.count) more",
                style: DesignTokens.Text.small,
                color: Theme.Color.textMuted
            )
            rows.append(Row(view: more, height: DesignTokens.Size.controlSm, gap: 0))
        }
        rows.forEach { addSubview($0.view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        NSSize(width: 0, height: rows.reduce(0) { $0 + $1.gap + $1.height })
    }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for row in rows {
            y += row.gap
            if let label = row.view as? TextLabel {
                place(label, x: 0, top: y, height: row.height, width: bounds.width)
            } else {
                row.view.frame = NSRect(x: 0, y: y, width: bounds.width, height: row.height)
            }
            y += row.height
        }
    }
}

/// `✻ main   your branch   3 agents        ● needs you` in a busy-agents confirmation.
final class PlaceLine: FlippedView {
    private let mark: TextLabel
    private let name: TextLabel
    private let kind: TextLabel
    private let count: TextLabel?
    private let status = StatusWordView()

    /// Makes the line of a place where agents would stop.
    ///
    /// - Parameters:
    ///   - agent: The agent there, for its mark.
    ///   - name: The branch, workspace or session, as its own row reads.
    ///   - kind: What the place is.
    ///   - agents: Busy agents there; more than one are counted.
    ///   - status: The most important status among them.
    ///   - word: The word in place of the status's own, such as "starting".
    init(
        agent: AgentKind,
        name: String,
        kind: BusyPlace.Kind,
        agents: Int = 1,
        status: AgentStatus,
        word: String? = nil
    ) {
        mark = TextLabel(mark: agent, style: DesignTokens.Text.body)
        self.name = TextLabel(name, style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
        self.kind = TextLabel(
            BusyAgentsDialog.kindNote(kind),
            style: DesignTokens.Text.small,
            color: Theme.Color.textMuted
        )
        count =
            agents > 1
            ? TextLabel("\(agents) agents", style: DesignTokens.Text.small, color: Theme.Color.textMuted) : nil
        super.init(frame: .zero)
        self.status.show(status, word: word)
        [mark, self.name, self.kind, count, self.status].compactMap(\.self).forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        NSSize(width: 0, height: DesignTokens.Size.controlSm)
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let gap = DesignTokens.Space.s8
        let markWidth = mark.fittingWidth
        place(mark, x: 0, height: height, width: markWidth)
        let statusWidth = status.fittingSize.width
        status.frame = NSRect(x: bounds.width - statusWidth, y: 0, width: statusWidth, height: height)
        // The name gives way first; the mark and the notes keep their words.
        let nameX = markWidth + gap - PaneMetrics.headerSlack
        let notes = [kind, count].compactMap(\.self)
        let notesWidth = notes.reduce(0) { $0 + gap + $1.fittingWidth }
        let room = bounds.width - statusWidth - gap - notesWidth - nameX
        let nameWidth = max(0, min(name.fittingWidth, room))
        place(name, x: nameX, height: height, width: nameWidth)
        var x = nameX + nameWidth
        for note in notes {
            x += gap
            place(note, x: x, height: height, width: note.fittingWidth)
            x += note.fittingWidth
        }
    }
}

/// The background activities in the quit confirmation, a line each.
private final class TaskList: FlippedView {
    private let lines: [TaskLine]

    init(_ tasks: [Activity]) {
        lines = tasks.map(TaskLine.init)
        super.init(frame: .zero)
        lines.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        NSSize(width: 0, height: CGFloat(lines.count) * DesignTokens.Size.controlSm)
    }

    override func layout() {
        super.layout()
        let height = DesignTokens.Size.controlSm
        for (index, line) in lines.enumerated() {
            line.frame = NSRect(x: 0, y: CGFloat(index) * height, width: bounds.width, height: height)
        }
    }
}

/// `● Adding drakkar to HardBox  42%        starts over` in the quit confirmation: what runs, how far, and what quitting
/// does to it.
private final class TaskLine: FlippedView {
    private let dot = StatusDotView(.working, diameter: Metrics.dotMedium)
    private let name: TextLabel
    private let share: TextLabel?
    private let after: TextLabel

    init(_ task: Activity) {
        name = TextLabel(task.title, style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
        share = task.progress.map { TextLabel($0.text, style: DesignTokens.Text.small, color: Theme.Color.textMuted) }
        after = TextLabel(task.afterQuit.words, style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
        super.init(frame: .zero)
        [dot, name, share, after].compactMap(\.self).forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let gap = DesignTokens.Space.s8
        let side = Metrics.dotMedium
        dot.frame = NSRect(x: 0, y: (height - side) / 2, width: side, height: side)
        let afterWidth = after.fittingWidth
        place(after, x: bounds.width - afterWidth, height: height, width: afterWidth)
        // The name gives way first; the share and what quitting does keep their words.
        let nameX = side + gap - PaneMetrics.headerSlack
        let shareWidth = share.map { gap + $0.fittingWidth } ?? 0
        let room = bounds.width - afterWidth - gap - shareWidth - nameX
        let nameWidth = max(0, min(name.fittingWidth, room))
        place(name, x: nameX, height: height, width: nameWidth)
        if let share { place(share, x: nameX + nameWidth + gap, height: height, width: share.fittingWidth) }
    }
}
