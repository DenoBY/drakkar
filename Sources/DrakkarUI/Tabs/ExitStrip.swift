import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The strip under a terminal whose agent ended or which did not start: what happened on the left, the
/// way on to the right.
///
/// One strip serves a pane whose agent exited, a pane whose terminal did not start, and the Scratch window; `Kind`
/// picks the note, the key's hint and the buttons.
final class ExitStrip: Surface {
    /// Which strip it is.
    enum Kind {
        /// A pane's agent exited: Restart and Open shell here.
        case paneExited
        /// A pane's terminal did not start: Retry.
        case startFailed
        /// A server did not start a pane's agent for a reason Drakkar does not fix: why, and Retry.
        case serverStartFailed
        /// A server did not start a pane's agent as it lacks its program: why, Retry and Set up….
        case serverSetUp
        /// The Scratch agent exited: New session and Resume.
        case scratchExited
        /// The Scratch agent's session ended with its server: Resume.
        case scratchLost
        /// A server's session ended with its machine: Resume and Open shell here.
        case linkLost
        /// Claude's sign-in on a server expired: Sign in….
        case linkSignIn
        case linkUpdate
        /// A server is reconnecting, offline or updating: grey words, no buttons; it goes by itself.
        case linkQuiet
        /// The running agent didn't accept Drakkar's hooks: Restart. The terminal keeps ↵.
        case hooksRefused
        /// The running agent didn't take its flow's hooks: Restart. The terminal keeps ↵.
        case flowRefused

        init(_ caution: AgentCaution) {
            switch caution {
            case .hooksRefused: self = .hooksRefused
            case .flowRefused, .hooksLeftOut: self = .flowRefused
            }
        }

        /// The muted sentence after the code and time; `nil` for none.
        var note: String? {
            switch self {
            case .paneExited, .scratchExited: "Its last output is above."
            case .startFailed: nil
            case .linkLost, .linkSignIn, .linkUpdate, .linkQuiet, .scratchLost, .serverStartFailed, .serverSetUp,
                .hooksRefused, .flowRefused:
                ""
            }
        }

        /// What ↵ does; `nil` for a strip without a key.
        var key: KeyHint? {
            switch self {
            case .paneExited: KeyHint("↵", "restart")
            case .linkLost, .scratchLost: KeyHint("↵", "resume")
            case .startFailed, .serverStartFailed: KeyHint("↵", "retry")
            case .serverSetUp: KeyHint("↵", "set up")
            case .scratchExited: KeyHint("↵", "new session")
            case .linkSignIn: KeyHint("↵", "sign in")
            case .linkUpdate, .linkQuiet, .hooksRefused, .flowRefused: nil
            }
        }

        /// The primary button's title, rightmost; `nil` for none.
        var primary: String? {
            switch self {
            case .paneExited, .hooksRefused, .flowRefused: "Restart"
            case .linkLost, .scratchLost: "Resume"
            case .startFailed, .serverStartFailed: "Retry"
            case .serverSetUp: "Set up…"
            case .scratchExited: ScratchStore.newSessionTitle
            case .linkSignIn: "Sign in…"
            case .linkUpdate: NewerServer.action
            case .linkQuiet: nil
            }
        }

        /// The secondary button's title, left of the primary; `nil` for none.
        var secondary: String? {
            switch self {
            case .paneExited, .linkLost: "Open shell here"
            case .startFailed, .linkSignIn, .linkUpdate, .linkQuiet, .scratchLost, .serverStartFailed, .hooksRefused,
                .flowRefused:
                nil
            case .serverSetUp: "Retry"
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
        /// Nothing: a quiet strip of a server.
        case none
    }

    /// What the strip says.
    struct Shown: Equatable {
        var lead: Lead
        var title: String
        /// The muted code and time after the title; empty for none.
        var detail: String
        /// The muted sentence in place of the kind's own; `nil` keeps it.
        var note: String?
        /// Grey and regular, as a server's strip that goes by itself.
        var isQuiet = false

        /// An agent that exited; a code of 0 tells nothing, as it is often the code of the program's wrapper.
        ///
        /// - Parameters:
        ///   - exit: How it ended.
        ///   - agent: The agent.
        ///   - keepsSession: Whether Restart goes on with its session, which a crash makes worth saying.
        /// - Returns: What the strip says.
        static func exited(_ exit: PaneExit, of agent: AgentKind, keepsSession: Bool = false) -> Shown {
            Shown(
                lead: .mark(agent),
                title: "\(agent.displayName) exited",
                detail: exit.code == 0 ? "" : "(code \(exit.code)) · \(time(exit.date))",
                note: exit.code != 0 && keepsSession ? "Its session is kept." : nil
            )
        }

        static func caution(_ caution: AgentCaution, of agent: AgentKind) -> Shown {
            let refused = { (what: String, answer: String) in
                "\(agent.displayName) refused \(what): \(answer.replacing("\n", with: " "))"
            }
            let (title, note) =
                switch caution {
                case .hooksRefused: ("The flow’s checks are off here", "\(agent.displayName) didn’t accept them.")
                case .flowRefused(let answer): ("The flow’s checks are off here", refused("them", answer))
                case .hooksLeftOut(let names, let answer):
                    (
                        names.count == 1 ? "A check of the flow is off here" : "Some checks of the flow are off here",
                        refused(names.joined(separator: ", "), answer)
                    )
                }
            return Shown(lead: .dot(.waiting), title: title, detail: "", note: note)
        }

        /// A terminal whose last start failed at `date`.
        static func startFailed(at date: Date) -> Shown {
            Shown(lead: .dot(.error), title: "Terminal didn’t start", detail: time(date))
        }

        /// A server's agent whose start failed at `date` for `reason`, which follows the time.
        static func startFailed(at date: Date, because reason: String) -> Shown {
            Shown(lead: .dot(.error), title: "Terminal didn’t start", detail: time(date), note: "· \(reason)")
        }

        /// How a pane reaches its agent, or its shell when not `isAgent`, on `machine`, when not plainly: a red dot
        /// when the user acts, grey words when it goes by itself.
        static func link(_ link: PaneLink, on machine: String, isAgent: Bool = true) -> Shown {
            let words = link.strip(on: machine, isAgent: isAgent)
            let lead: Lead =
                switch link {
                case .reconnecting, .updating: .none
                case .detached: .dot(.quiet)
                case .lost, .signInExpired, .serverIsNewer: .dot(.error)
                }
            return Shown(lead: lead, title: words.title, detail: "", note: words.note, isQuiet: link.isQuiet)
        }

        /// How the Scratch window reaches its `agent` on `machine`, when not plainly: as a pane's, but while the link
        /// reconnects a grey dot leads and the agent is named, as the window has no other pane to tell it apart.
        static func scratchLink(_ link: PaneLink, on machine: String, agent: AgentKind) -> Shown {
            guard case .reconnecting = link else { return .link(link, on: machine) }
            return Shown(
                lead: .dot(.quiet),
                title: "Reconnecting to \(machine)…",
                detail: "",
                note: "\(agent.displayName) keeps running there",
                isQuiet: true
            )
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
    /// Cancel of the Review notes that wait in the pane.
    var onCancelWaiting: (() -> Void)?
    private let glyph = TextLabel("", font: Typography.glyph, color: Theme.Color.accent)
    private let dot = StatusDotView(.done, diameter: Metrics.dotLarge)
    private let title = TextLabel("", style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary)
    private let detail = TextLabel("", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)
    private let note: TextLabel?
    private let key: KeyHintLine
    private let primary: ChromeButton?
    private let secondary: ChromeButton?
    /// The Review notes that wait in the pane for its server, at the right: `3 notes wait for dev-1 · `, then Cancel.
    private let waiting = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.textBody)
    private let cancelWaiting = ChromeButton("Cancel", style: .link)
    /// A quiet strip without a dot starts with its words.
    private var isLeadless = false
    private let cutsNote: Bool

    init(_ kind: Kind) {
        cutsNote = kind == .flowRefused
        note = kind.note.map { TextLabel($0, style: DesignTokens.Text.small, color: Theme.Color.textMuted) }
        key = KeyHintLine(kind.key.map { [$0] } ?? [])
        primary = kind.primary.map { ChromeButton($0, style: .primary) }
        secondary = kind.secondary.map { ChromeButton($0, style: .secondary) }
        super.init(background: Theme.Color.surfaceChrome)
        dividers = [.top]
        primary?.onPress = { [weak self] in self?.onPrimary?() }
        secondary?.onPress = { [weak self] in self?.onSecondary?() }
        cancelWaiting.textFont = DesignTokens.Text.small.nsFont
        cancelWaiting.onPress = { [weak self] in self?.onCancelWaiting?() }
        let parts: [NSView?] = [glyph, dot, title, detail, note, key, secondary, primary, waiting, cancelWaiting]
        parts.compactMap(\.self).forEach(addSubview)
        showWaiting(nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ shown: Shown) {
        var marked = false
        switch shown.lead {
        case .mark(let agent):
            glyph.showMark(of: agent)
            marked = true
        case .dot(let style):
            dot.style = style
        case .none:
            break
        }
        isLeadless = shown.lead == .none
        glyph.isHidden = !marked
        dot.isHidden = marked || isLeadless
        title.stringValue = shown.title
        title.font = (shown.isQuiet ? DesignTokens.Text.body : DesignTokens.Text.bodyStrong).nsFont
        title.color = shown.isQuiet ? Theme.Color.textMuted : Theme.Color.textPrimary
        detail.stringValue = shown.detail
        if let words = shown.note { note?.stringValue = words }
        needsLayout = true
    }

    /// Shows `words` of the Review notes that wait in the pane, such as `3 notes wait for dev-1`, with Cancel;
    /// `nil` for none.
    func showWaiting(_ words: String?) {
        waiting.stringValue = words.map { $0 + " · " } ?? ""
        waiting.isHidden = words == nil
        cancelWaiting.isHidden = words == nil
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let gap = DesignTokens.Space.s10 - PaneMetrics.stripSlack
        var x = DesignTokens.Space.s16
        var right = bounds.width - DesignTokens.Space.s12
        // The waiting notes stay as the strip narrows: its sentence goes first, then its title.
        if !waiting.isHidden {
            let link = cancelWaiting.intrinsicContentSize
            right -= link.width
            cancelWaiting.frame = NSRect(
                x: right,
                y: (height - link.height) / 2,
                width: link.width,
                height: link.height
            )
            let width = waiting.fittingWidth
            right -= width
            place(waiting, x: right, height: height, width: width)
            right -= gap
        }
        if isLeadless {
        } else if dot.isHidden {
            let width = glyph.fittingWidth
            place(glyph, x: x, height: height, width: width)
            x += width + gap
        } else {
            let side = Metrics.dotLarge
            dot.frame = NSRect(x: x, y: (height - side) / 2, width: side, height: side)
            x += side + DesignTokens.Space.s10
        }
        let titleWidth = title.fittingWidth
        title.isHidden = !waiting.isHidden && x + titleWidth > right
        place(title, x: x, height: height, width: titleWidth)
        x += titleWidth + gap
        for button in [primary, secondary].compactMap(\.self) {
            let width = button.intrinsicContentSize.width
            let buttonHeight = PaneMetrics.buttonHeight
            button.frame = NSRect(x: right - width, y: (height - buttonHeight) / 2, width: width, height: buttonHeight)
            right -= width + DesignTokens.Space.s10
        }
        let detailWidth = detail.stringValue.isEmpty ? 0 : detail.fittingWidth + gap
        let keyWidth = key.fittingWidth
        let widest = cutsNote ? max(right - x - keyWidth - detailWidth, 0) : .infinity
        let noteWidth = min(note.map { $0.fittingWidth + gap } ?? 0, widest)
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
        key.isHidden = !fit.showsKey || key.fittingWidth == 0
        place(key, x: right - keyWidth, height: height, width: keyWidth)
    }
}

/// What a pane on a server shows of how it reaches it: the strip under its terminal and, only for a link the user
/// acts on, the word of its header; a quiet link's words are the strip's alone.
struct PaneLinkLook: Equatable {
    var strip: ExitStrip.Kind
    var shown: ExitStrip.Shown
    /// The header's word in place of the agent's status, red; `nil` keeps the status.
    var headerWord: String?

    /// Creates the look of the pane's link, or `nil` when the pane shows nothing of it.
    ///
    /// - Parameters:
    ///   - link: How the pane reaches its server; `nil` when plainly.
    ///   - machine: The server's name.
    ///   - kind: What the pane runs: a shell's strip names the shell.
    init?(_ link: PaneLink?, on machine: String, kind: AgentKind) {
        guard let link = link?.of(kind) else { return nil }
        strip =
            switch link {
            case .lost: .linkLost
            case .signInExpired: .linkSignIn
            case .serverIsNewer: .linkUpdate
            case .reconnecting, .detached, .updating: .linkQuiet
            }
        shown = .link(link, on: machine, isAgent: kind.isAgent)
        headerWord = link.isQuiet || !kind.isAgent ? nil : link.word
    }
}
