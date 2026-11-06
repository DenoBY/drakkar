import AppKit
import DrakkarCore
import DrakkarState

/// The strip under a terminal whose agent ended or which did not start: what happened on the left, the
/// way on to the right.
///
/// One strip serves a pane whose agent exited, a pane whose workspace was deleted, a pane whose terminal
/// did not start, and the Scratch window; `Kind` picks the note, the key's hint and the buttons.
final class ExitStrip: Surface {
    /// Which strip it is.
    enum Kind {
        /// A pane's agent exited: Restart and Open shell here.
        case paneExited
        /// A pane's workspace was deleted, merged first or not: Resume and Close tab.
        case retired
        /// A pane's terminal did not start: Retry.
        case startFailed
        /// The Scratch agent exited: New session and Resume.
        case scratchExited

        /// The muted sentence after the code and time; `nil` for none.
        var note: String? {
            switch self {
            case .paneExited, .scratchExited: "Its last output is above."
            case .retired: "Its last answer is above."
            case .startFailed: nil
            }
        }

        /// What ↵ does.
        var key: KeyHint {
            switch self {
            case .paneExited: KeyHint("↵", "restart")
            case .retired: KeyHint("↵", "resume")
            case .startFailed: KeyHint("↵", "retry")
            case .scratchExited: KeyHint("↵", "new session")
            }
        }

        /// The primary button's title, rightmost.
        var primary: String {
            switch self {
            case .paneExited: "Restart"
            case .retired: "Resume"
            case .startFailed: "Retry"
            case .scratchExited: ScratchStore.newSessionTitle
            }
        }

        /// The secondary button's title, left of the primary; `nil` for none.
        var secondary: String? {
            switch self {
            case .paneExited: "Open shell here"
            case .retired: "Close tab"
            case .startFailed: nil
            case .scratchExited: "Resume"
            }
        }
    }

    /// What leads the strip.
    enum Lead: Equatable {
        /// The agent's mark in its colour.
        case mark(AgentKind)
        /// A large status dot.
        case dot(DotStyle)
    }

    /// What the strip says.
    struct Shown: Equatable {
        var lead: Lead
        var title: String
        /// The muted code and time after the title; empty for none.
        var detail: String

        /// An agent that exited; a code of 0 tells nothing, as it is often the code of the program's wrapper.
        static func exited(_ exit: PaneExit, of agent: AgentKind) -> Shown {
            Shown(
                lead: .mark(agent),
                title: "\(agent.name) exited",
                detail: exit.code == 0 ? "" : "(code \(exit.code)) · \(time(exit.date))"
            )
        }

        /// An agent whose workspace was deleted: green after a merge, the idle ring after a Delete without one.
        static func retired(_ retirement: PaneRetirement) -> Shown {
            Shown(
                lead: .dot(retirement.mergedInto == nil ? .idle : .done),
                title: retirement.title,
                detail: time(retirement.date)
            )
        }

        /// A terminal whose last start failed at `date`.
        static func startFailed(at date: Date) -> Shown {
            Shown(lead: .dot(.error), title: "Terminal didn’t start", detail: time(date))
        }

        private static func time(_ date: Date) -> String {
            date.formatted(date: .omitted, time: .shortened)
        }
    }

    /// Which of the strip's quieter parts fit, as it narrows.
    struct Fit: Equatable {
        var showsNote = true
        var showsDetail = true
        var showsKey = true

        /// What fits in `room`: the note goes first, then the code and time, then the key's hint.
        ///
        /// - Parameters:
        ///   - room: The width between the title and the buttons.
        ///   - note: The width the note takes.
        ///   - detail: The width the code and time take.
        ///   - key: The width the key's hint takes.
        init(room: CGFloat, note: CGFloat, detail: CGFloat, key: CGFloat) {
            var needed = note + detail + key
            if needed > room {
                showsNote = false
                needed -= note
            }
            if needed > room {
                showsDetail = false
                needed -= detail
            }
            if needed > room { showsKey = false }
        }
    }

    var onPrimary: (() -> Void)?
    var onSecondary: (() -> Void)?
    private let glyph = TextLabel("", font: Typography.glyph, color: Theme.Color.accent)
    private let dot = StatusDotView(.done, diameter: Metrics.dotLarge)
    private let title = TextLabel("", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    private let detail = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let note: TextLabel?
    private let key: KeyHintLine
    private let primary: ChromeButton
    private let secondary: ChromeButton?

    init(_ kind: Kind) {
        note = kind.note.map { TextLabel($0, style: DesignTokens.Text.small, color: Theme.Color.textMuted) }
        key = KeyHintLine([kind.key])
        primary = ChromeButton(kind.primary, style: .primary)
        secondary = kind.secondary.map { ChromeButton($0, style: .secondary) }
        super.init(background: Theme.Color.surfaceChrome)
        dividers = [.top]
        primary.onPress = { [weak self] in self?.onPrimary?() }
        secondary?.onPress = { [weak self] in self?.onSecondary?() }
        let parts: [NSView?] = [glyph, dot, title, detail, note, key, secondary, primary]
        parts.compactMap(\.self).forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ shown: Shown) {
        var marked = false
        switch shown.lead {
        case .mark(let agent):
            glyph.stringValue = agent.mark
            glyph.color = agent.markColor
            marked = true
        case .dot(let style):
            dot.style = style
        }
        glyph.isHidden = !marked
        dot.isHidden = marked
        title.stringValue = shown.title
        detail.stringValue = shown.detail
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let gap = DesignTokens.Space.s10 - PaneMetrics.stripSlack
        var x = DesignTokens.Space.s16
        if dot.isHidden {
            let width = glyph.fittingWidth
            place(glyph, x: x, height: height, width: width)
            x += width + gap
        } else {
            let side = Metrics.dotLarge
            dot.frame = NSRect(x: x, y: (height - side) / 2, width: side, height: side)
            x += side + DesignTokens.Space.s10
        }
        let titleWidth = title.fittingWidth
        place(title, x: x, height: height, width: titleWidth)
        x += titleWidth + gap
        var right = bounds.width - DesignTokens.Space.s12
        for button in [primary, secondary].compactMap(\.self) {
            let width = button.intrinsicContentSize.width
            let buttonHeight = PaneMetrics.buttonHeight
            button.frame = NSRect(x: right - width, y: (height - buttonHeight) / 2, width: width, height: buttonHeight)
            right -= width + DesignTokens.Space.s10
        }
        let detailWidth = detail.stringValue.isEmpty ? 0 : detail.fittingWidth + gap
        let noteWidth = note.map { $0.fittingWidth + gap } ?? 0
        let keyWidth = key.fittingWidth
        let fit = Fit(room: right - x, note: noteWidth, detail: detailWidth, key: keyWidth)
        detail.isHidden = !fit.showsDetail || detailWidth == 0
        if !detail.isHidden {
            place(detail, x: x, height: height, width: detailWidth - gap)
            x += detailWidth
        }
        if let note {
            note.isHidden = !fit.showsNote
            place(note, x: x, height: height, width: noteWidth - gap)
        }
        key.isHidden = !fit.showsKey
        place(key, x: right - keyWidth, height: height, width: keyWidth)
    }
}
