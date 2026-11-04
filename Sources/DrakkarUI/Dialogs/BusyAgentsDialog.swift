import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the confirmations before busy agents stop, in the style of the project close dialog.
private enum BusyAgentsMetrics {
    static let width = Scale.length(460)
    /// Places listed by name; more are counted.
    static let listed = 6
    /// A project's caps header above its places, 4 points below the place before it.
    static let headerHeight = Scale.length(24)
    static let headerGap = Scale.length(4)
}

/// A confirmation before busy agents stop, as on quit or when a project tab closes: a summary, the
/// places they work in, Cancel and a destructive action.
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
    ///   - extra: Views under the list, such as "Don't ask again".
    init(
        title: String,
        consequence: String,
        places: [BusyPlace],
        action: String,
        note: String? = nil,
        extra: [NSView] = []
    ) {
        var parts: [NSView] = [
            TextLabel(
                Self.summary(places, consequence: consequence, note: note),
                style: DesignTokens.Text.body,
                color: Theme.Color.textBody
            )
            .wraps()
        ]
        if !places.isEmpty { parts.append(PlaceList(places)) }
        parts += extra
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

    /// "4 agents are still working or waiting for you." followed by `consequence`.
    ///
    /// `note` comes before it: "2 agent worktrees still working."
    static func summary(_ places: [BusyPlace], consequence: String, note: String? = nil) -> String {
        var sentences: [String] = []
        let agents = places.reduce(0) { $0 + $1.agents }
        if agents > 0 {
            let count = agents == 1 ? "An agent is" : "\(agents) agents are"
            sentences.append("\(count) still working or waiting for you.")
        }
        if let note { sentences.append("\(note).") }
        return (sentences + [consequence]).joined(separator: " ")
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

/// The places in a busy-agents confirmation, under a caps header per project when they are in more than one,
/// at most ``BusyAgentsMetrics/listed`` and then `and N more`.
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
        let projects = places.reduce(into: [String]()) { if !$0.contains($1.project) { $0.append($1.project) } }
        let shown = Array(places.prefix(BusyAgentsMetrics.listed))
        var project: String?
        for place in shown {
            if projects.count > 1, place.project != project {
                let header = TextLabel(
                    place.project.uppercased(),
                    style: DesignTokens.Text.labelCaps,
                    color: Theme.Color.textMuted
                )
                let gap = rows.isEmpty ? 0 : BusyAgentsMetrics.headerGap
                rows.append(Row(view: header, height: BusyAgentsMetrics.headerHeight, gap: gap))
            }
            project = place.project
            rows.append(Row(view: PlaceLine(place), height: DesignTokens.Size.controlSm, gap: 0))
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

/// `main   your branch   3 agents        ● needs you` in a busy-agents confirmation.
private final class PlaceLine: FlippedView {
    private let name: TextLabel
    private let kind: TextLabel
    private let count: TextLabel?
    private let status = StatusWordView()

    init(_ place: BusyPlace) {
        name = TextLabel(place.name, style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
        kind = TextLabel(
            BusyAgentsDialog.kindNote(place.kind),
            style: DesignTokens.Text.small,
            color: Theme.Color.textMuted
        )
        count =
            place.agents > 1
            ? TextLabel("\(place.agents) agents", style: DesignTokens.Text.small, color: Theme.Color.textMuted) : nil
        super.init(frame: .zero)
        status.show(place.status)
        [name, kind, count, status].compactMap(\.self).forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let gap = DesignTokens.Space.s8
        let statusWidth = status.fittingSize.width
        status.frame = NSRect(x: bounds.width - statusWidth, y: 0, width: statusWidth, height: height)
        // The name gives way first; the notes keep their words.
        let notes = [kind, count].compactMap(\.self)
        let notesWidth = notes.reduce(0) { $0 + gap + $1.fittingWidth }
        let room = bounds.width - statusWidth - gap - notesWidth
        let nameWidth = max(0, min(name.fittingWidth, room))
        place(name, x: 0, height: height, width: nameWidth)
        var x = nameWidth
        for note in notes {
            x += gap
            place(note, x: x, height: height, width: note.fittingWidth)
            x += note.fittingWidth
        }
    }
}
