import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// How a status dot looks: a filled colour, a ring, or nothing.
package enum DotStyle: Sendable, Hashable {
    case working
    case waiting
    case done
    /// A grey fill: the agent's turn ended at the usage limit.
    case limit
    case error
    /// A ring without fill: the agent is idle or stopped.
    case idle
    /// The idle ring in the working colour: the agent's turn is over, its background subagents work.
    case workingRing
    /// A filled grey: something the user has read, which asks nothing of them now.
    case quiet
    /// Takes the space but draws nothing.
    case hidden

    /// Fill colour, `nil` for the ring and the hidden dot.
    package var fill: RGBA? {
        switch self {
        case .working: Theme.Color.statusWorking
        case .waiting: Theme.Color.statusWaiting
        case .done: Theme.Color.statusDone
        case .limit: Theme.Color.statusIdle
        case .error: Theme.Color.statusError
        case .quiet: Theme.Color.statusIdle
        case .idle, .workingRing, .hidden: nil
        }
    }
}

extension DotStyle {
    /// Colour of this style's own middle, the fill or the ring; `idleRing` for the idle ring, `nil` for the hidden dot.
    fileprivate func ownColor(idleRing: RGBA) -> RGBA? {
        switch self {
        case .idle: idleRing
        case .workingRing: Theme.Color.statusWorking
        default: fill
        }
    }

    /// Colour of the ring of this unseen event: its fill, the limit's lighter grey, which reads on the dark rows.
    fileprivate var ringColor: RGBA? {
        self == .limit ? Theme.Color.textMuted : fill
    }

    /// Colour of this calm middle under the ring of an unseen event of another colour: its hue muted, a grey
    /// fainter.
    fileprivate var mutedColor: RGBA? {
        switch self {
        case .working, .workingRing: Theme.Color.statusWorkingMuted
        case .done: Theme.Color.statusDoneMuted
        case .limit, .quiet: Theme.Color.textFaint
        case .waiting, .error, .idle, .hidden: ownColor(idleRing: Theme.Color.statusIdle)
        }
    }
}

/// What a status dot draws: the live state in the middle and, past a dark gap, the ring of an event the user has not
/// seen.
///
/// Under a ring of another colour a calm middle (working, waiting, done, the usage limit) keeps its shape and hue,
/// muted, so the ring speaks first; a ring of its own colour leaves it as it is. Idle has no middle under a ring: the
/// dot shows the event itself. Needs you and error take the whole dot: anything unseen rings it in their own colour.
package struct DotLook: Equatable {
    /// The shape in the middle; ``DotStyle/hidden`` draws none.
    package var middle: DotStyle
    /// Colour of the middle, `nil` for none.
    package var middleColor: RGBA?
    /// Colour of the ring of an unseen event, `nil` without one.
    package var ring: RGBA?

    /// The look of a dot of `style` ringed by `unseen`, an event not seen yet; `idleRing` colours an idle middle.
    package init(_ style: DotStyle, unseen: DotStyle?, idleRing: RGBA = Theme.Color.statusIdle) {
        guard let unseen, let eventColor = unseen.fill else {
            self.init(middle: style, middleColor: style.ownColor(idleRing: idleRing), ring: nil)
            return
        }
        switch style {
        case .waiting:
            self.init(middle: style, middleColor: Theme.Color.statusWaiting, ring: Theme.Color.statusWaiting)
        case .error:
            self.init(middle: style, middleColor: Theme.Color.statusError, ring: Theme.Color.statusErrorRing)
        case .idle, .hidden:
            self.init(unseen, unseen: unseen)
        case .working, .workingRing, .done, .limit, .quiet:
            let isSameColor = style.fill == eventColor
            self.init(middle: style, middleColor: isSameColor ? style.fill : style.mutedColor, ring: unseen.ringColor)
        }
    }

    private init(middle: DotStyle, middleColor: RGBA?, ring: RGBA?) {
        self.middle = middle
        self.middleColor = middleColor
        self.ring = ring
    }
}

extension AgentStatus {
    /// The tooltip of this status's dot: `word`, or the status's own, and the event the user has not seen,
    /// `waiting · not seen: done`.
    package func dotTip(word: String? = nil, unseen: AgentStatus?) -> String {
        let own = word ?? self.word
        guard let unseen else { return own }
        return "\(own) · not seen: \(unseen.wordParts.word)"
    }

    /// The dot of this status: working blue, needs you yellow, done green, the usage limit grey, errors red,
    /// idle ring; a blue ring while the agent waits for its background subagents.
    package var dotStyle: DotStyle {
        switch self {
        case .working: .working
        case .waiting: .workingRing
        case .needsYou: .waiting
        case .done: .done
        case .limit: .limit
        case .error, .exited, .notFound: .error
        case .idle, .stopped: .idle
        }
    }
}

/// A status dot: filled circle, or a ring for idle and waiting; an unseen event rings it past a dark gap
/// (``DotLook``).
package final class StatusDotView: NSView {
    /// The dot drawn.
    package var style: DotStyle {
        didSet { needsDisplay = true }
    }
    /// Draws the 3-point halo around a working dot.
    package var showsHalo = false {
        didSet { needsDisplay = true }
    }
    /// An event the user has not seen, drawn as a ring of its colour around the dot; `nil` for none.
    package var unseenRing: DotStyle? {
        didSet { if unseenRing != oldValue { needsDisplay = true } }
    }
    /// True while the dot wears the ring of an unseen event.
    package var showsUnseenRing: Bool { unseenRing != nil }
    /// What the dot draws: its middle, muted under a ring of another colour, and the ring.
    package var look: DotLook { DotLook(style, unseen: unseenRing, idleRing: ringColor) }
    /// Colour of the idle ring: muted, or yellow and red for an abandoned copy and a missing folder.
    package var ringColor = Theme.Color.statusIdle {
        didSet { needsDisplay = true }
    }
    /// Fades the dot out and in while something runs, such as a teardown run again; it stays still when
    /// the user asked for less motion.
    package var pulses = false {
        didSet { if pulses != oldValue { updatePulse() } }
    }
    private let diameter: CGFloat

    /// Creates a dot `diameter` points wide.
    package init(_ style: DotStyle = .hidden, diameter: CGFloat = Metrics.dotLarge) {
        self.style = style
        self.diameter = diameter
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var intrinsicContentSize: NSSize {
        NSSize(width: diameter, height: diameter)
    }

    override package var fittingSize: NSSize { intrinsicContentSize }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if pulses { updatePulse() }
    }

    private func updatePulse() {
        let key = "pulse"
        wantsLayer = true
        layer?.removeAnimation(forKey: key)
        guard pulses, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = Metrics.pulseOpacity
        fade.duration = Metrics.pulseHalfPeriod
        fade.autoreverses = true
        fade.repeatCount = .infinity
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer?.add(fade, forKey: key)
    }

    override package func hitTest(_ point: NSPoint) -> NSView? { nil }

    override package func draw(_ dirtyRect: NSRect) {
        let rect = NSRect(
            x: (bounds.width - diameter) / 2,
            y: (bounds.height - diameter) / 2,
            width: diameter,
            height: diameter
        )
        let look = look
        let gapIsFree = look.ring == nil
        if showsHalo, style == .working, gapIsFree {
            Theme.Color.statusWorkingHalo.nsColor.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: -Metrics.haloWidth, dy: -Metrics.haloWidth)).fill()
        }
        if let color = look.middleColor {
            color.nsColor.set()
            switch look.middle {
            case .idle: stroke(rect, width: Metrics.idleRingWidth)
            case .workingRing: stroke(rect, width: diameter * Metrics.waitingRingShare)
            case .hidden: break
            default: NSBezierPath(ovalIn: rect).fill()
            }
        }
        if let ring = look.ring {
            ring.nsColor.setStroke()
            let outerEdge = Metrics.unseenRingGap + Metrics.unseenRingWidth
            stroke(rect.insetBy(dx: -outerEdge, dy: -outerEdge), width: Metrics.unseenRingWidth)
        }
    }

    /// Strokes a ring `width` wide inside `rect`, in the current stroke colour.
    private func stroke(_ rect: NSRect, width: CGFloat) {
        let ring = NSBezierPath(ovalIn: rect.insetBy(dx: width / 2, dy: width / 2))
        ring.lineWidth = width
        ring.stroke()
    }
}

/// A status dot with its word, such as `● needs you`; a calm status shows its dot alone, the word in the tooltip,
/// unless the view has room for it (`showsCalmWords`).
package final class StatusWordView: FlippedView {
    private let dot: StatusDotView
    private let label: TextLabel
    /// True when the word stands before the dot, which then ends the view: the sidebar's status column.
    private let wordLeads: Bool
    /// True when a calm status keeps its word beside the dot too: the pane's header, which has the room.
    private let showsCalmWords: Bool

    /// Creates the pair; `wordColor` defaults to the muted caption colour, `wordLeads` puts the word before the dot,
    /// `showsCalmWords` keeps a calm status's word beside its dot.
    package init(
        _ status: AgentStatus = .idle,
        diameter: CGFloat = Metrics.dotMedium,
        style: TextStyle = DesignTokens.Text.caption,
        wordColor: RGBA = Theme.Color.textMuted,
        wordLeads: Bool = false,
        showsCalmWords: Bool = false
    ) {
        dot = StatusDotView(status.dotStyle, diameter: diameter)
        label = TextLabel(showsCalmWords ? status.word : status.shownWord(status.word), style: style, color: wordColor)
        self.wordLeads = wordLeads
        self.showsCalmWords = showsCalmWords
        super.init(frame: .zero)
        if wordLeads { label.alignment = .right }
        addSubview(dot)
        addSubview(label)
        toolTip = label.stringValue.isEmpty ? status.word : nil
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Draws the halo around a working dot.
    package var showsHalo: Bool {
        get { dot.showsHalo }
        set { dot.showsHalo = newValue }
    }

    /// The word beside the dot, empty while a calm status shows its dot alone.
    package var shownWord: String { label.stringValue }

    /// Shows `status` with its word, or `word` instead when given; a calm status's own word goes to the tooltip
    /// unless the view shows calm words.
    ///
    /// - Parameters:
    ///   - status: The status of the word and of the dot.
    ///   - word: The word in place of the status's own.
    ///   - color: The word's colour.
    ///   - unseen: An event the user has not seen: a ring of its colour around the dot.
    package func show(_ status: AgentStatus, word: String? = nil, color: RGBA? = nil, unseen: AgentStatus? = nil) {
        let whole = word ?? status.word
        dot.style = status.dotStyle
        dot.unseenRing = unseen?.dotStyle
        show(word: showsCalmWords ? whole : status.shownWord(whole), whole: whole, color: color)
    }

    /// Shows a dot style with free text; `isCalm` shows the dot alone and puts `word` in the tooltip, unless the view
    /// shows calm words.
    package func show(_ style: DotStyle, word: String, color: RGBA? = nil, isCalm: Bool = false) {
        dot.style = style
        dot.unseenRing = nil
        show(word: isCalm && !showsCalmWords ? "" : word, whole: word, color: color)
    }

    private func show(word: String, whole: String, color: RGBA?) {
        label.stringValue = word
        label.isHidden = word.isEmpty
        toolTip = word == whole ? nil : whole
        if let color { label.color = color }
        needsLayout = true
        invalidateIntrinsicContentSize()
    }

    override package var intrinsicContentSize: NSSize {
        let height = max(dot.intrinsicContentSize.height, label.fittingSize.height)
        return NSSize(width: dot.intrinsicContentSize.width + wordWidth, height: height)
    }

    override package var fittingSize: NSSize { intrinsicContentSize }

    /// The word and its gap to the dot, 0 without a word.
    private var wordWidth: CGFloat {
        label.stringValue.isEmpty ? 0 : DesignTokens.Space.s6 + label.fittingWidth
    }

    override package func layout() {
        super.layout()
        let dotSize = dot.intrinsicContentSize
        let dotX = wordLeads ? bounds.width - dotSize.width : 0
        dot.frame = NSRect(
            x: dotX,
            y: (bounds.height - dotSize.height) / 2,
            width: dotSize.width,
            height: dotSize.height
        )
        let labelHeight = label.fittingSize.height
        let x = wordLeads ? 0 : dotSize.width + DesignTokens.Space.s6
        let width = max(0, bounds.width - dotSize.width - DesignTokens.Space.s6)
        label.frame = NSRect(x: x, y: (bounds.height - labelHeight) / 2, width: width, height: labelHeight)
    }
}
