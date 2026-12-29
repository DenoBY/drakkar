import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// Sizes of the Inbox.
enum InboxMetrics {
    static let listWidth = Scale.length(360)
    /// The head over the list: as tall as the inner tab strip, its controls on the strip's line.
    static let headHeight = Metrics.tabStripHeight
    static let headRight: CGFloat = DesignTokens.Space.s12
    static let headLeft: CGFloat = DesignTokens.Space.s10
    static let rowsInset = DesignTokens.Space.s6
    static let rowGap = DesignTokens.Space.s2
    static let rowHeight = Scale.length(50)
    static let rowInset = DesignTokens.Space.s8
    static let rowTop: CGFloat = DesignTokens.Space.s7
    static let rowTitle: CGFloat = DesignTokens.Size.s18
    static let rowSub: CGFloat = DesignTokens.Space.s16
    static let cardSide: CGFloat = DesignTokens.Space.s20
    /// An item's column: as wide as this at most, a column width and not a spacing, its left edge where a centred
    /// column of ``centredWidth`` would begin.
    static let columnWidth = Scale.length(760)
    static let centredWidth = Scale.length(720)
    /// The longest line of an item's text, so that it stays readable.
    static let textWidth = Scale.length(680)
    /// Around the column: the top of the area, the least room at the sides, the end of the area.
    static let recordTop = DesignTokens.Space.s28
    static let recordSide = DesignTokens.Space.s24
    static let recordBottom = Scale.length(48)
    /// The head of an item: context line, 8, title, 12, counts; 16 to what follows, 20 after the counts or a
    /// warning.
    static let contextHeight: CGFloat = DesignTokens.Size.s18
    static let contextIcon: CGFloat = 14
    static let contextGap = DesignTokens.Space.s8
    /// The line of an `md-h2` title.
    static let titleLine: CGFloat = DesignTokens.Size.s26
    static let countsGap = DesignTokens.Space.s12
    static let countsTextGap = DesignTokens.Space.s20
    static let headGap = DesignTokens.Space.s16
    static let warningsGap = DesignTokens.Space.s20
    /// The problems and tasks: 28 under the text, 24 between groups, 12 under a group's head and between cards.
    static let stackGap = DesignTokens.Space.s28
    static let sectionGap = DesignTokens.Space.s24
    static let groupInnerGap = DesignTokens.Space.s12
    static let problemGap = DesignTokens.Space.s12
    /// Above and below the line between two tasks.
    static let taskPadding = DesignTokens.Space.s12
    static let questionGap = DesignTokens.Space.s20
    static let boxGap = DesignTokens.Space.s16
    static let boxInset = DesignTokens.Space.s4
    static let boxRadius = DesignTokens.Radius.md
    static let decisionMinHeight = Scale.length(38)
    static let decisionTop = DesignTokens.Space.s6
    static let decisionSide = DesignTokens.Space.s10
    static let decisionName: CGFloat = DesignTokens.Size.s18
    static let decisionResult: CGFloat = DesignTokens.Space.s16
    static let decisionGap: CGFloat = 1
    static let boxHeader: CGFloat = DesignTokens.Size.s26
    static let statusRow: CGFloat = DesignTokens.Size.s30
    static let detailsChevron: CGFloat = 12
    static let terminalClose: CGFloat = 12
    static let filterMenuWidth = Scale.length(230)
    static let projectMenuWidth = Scale.length(220)
    static let rowMenuWidth = Scale.length(240)
    /// Wide enough for what each place means on one line.
    static let placeMenuWidth = Scale.length(300)
    static let barSide: CGFloat = DesignTokens.Space.s14
}

/// How the Inbox writes moments and amounts.
enum InboxFormat {
    /// The time on a row: `08:04` today, `Mon 18:20` this week, `Oct 26` before that.
    static func rowTime(_ date: Date, now: Date, isUnderDay: Bool = false, calendar: Calendar = .current) -> String {
        if isUnderDay || calendar.isDate(date, inSameDayAs: now) { return time(date) }
        if isThisWeek(date, now: now, calendar: calendar) { return "\(weekday(date)) \(time(date))" }
        return day(date)
    }

    /// The moment in a card's last line: `Today 08:04`, `Mon 18:20`, `Oct 26 09:00`.
    static func cardTime(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(time(date))" }
        if isThisWeek(date, now: now, calendar: calendar) { return "\(weekday(date)) \(time(date))" }
        return "\(day(date)) \(time(date))"
    }

    /// `38s`, `3m 12s`, `1h 05m`, `1h`.
    static func duration(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        if whole < 60 { return "\(whole)s" }
        if whole < 3600 { return "\(whole / 60)m \(String(format: "%02d", whole % 60))s" }
        let minutes = whole % 3600 / 60
        return minutes == 0 ? "\(whole / 3600)h" : "\(whole / 3600)h \(String(format: "%02d", minutes))m"
    }

    /// `512 tokens`, `18.4k tokens`, `31k tokens`.
    static func tokens(_ count: Int) -> String {
        guard count >= 1000 else { return "\(count) tokens" }
        let thousands = String(format: "%.1f", Double(count) / 1000)
        return "\(thousands.hasSuffix(".0") ? String(thousands.dropLast(2)) : thousands)k tokens"
    }

    /// When an automation runs next, for the empty Inbox: `tomorrow at 08:00`.
    static func nextRun(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "today at \(time(date))" }
        if calendar.isDateInTomorrow(date) { return "tomorrow at \(time(date))" }
        if isThisWeek(date, now: now, calendar: calendar) { return "\(weekday(date)) at \(time(date))" }
        return "\(day(date)) at \(time(date))"
    }

    private static func isThisWeek(_ date: Date, now: Date, calendar: Calendar) -> Bool {
        abs(date.timeIntervalSince(now)) < 7 * 24 * 3600
    }

    private static func time(_ date: Date) -> String {
        date.formatted(Date.FormatStyle().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    private static func weekday(_ date: Date) -> String {
        date.formatted(Date.FormatStyle().weekday(.abbreviated))
    }

    private static func day(_ date: Date) -> String {
        date.formatted(Date.FormatStyle().month(.abbreviated).day(.defaultDigits))
    }
}

/// What a row and a card say of how an item is getting on.
struct InboxItemLook: Equatable {
    var word: String
    var color: RGBA
    var dot: DotStyle
    /// The working dot's halo.
    var isLive = false
    /// A calm agent status, working, idle or done: a dot beside the word shows alone, the word in its tooltip.
    var isCalm = false

    /// What a session in the terminal says of its item, `nil` without one.
    private static func session(_ state: InboxSessionState) -> InboxItemLook? {
        switch state {
        case .busy:
            InboxItemLook(
                word: AgentStatus.working.word,
                color: Theme.Color.statusWorking,
                dot: .working,
                isLive: true,
                isCalm: true
            )
        case .needsYou:
            InboxItemLook(word: "needs you", color: Theme.Color.statusWaiting, dot: .waiting)
        case .idle:
            InboxItemLook(word: AgentStatus.idle.word, color: Theme.Color.textMuted, dot: .idle, isCalm: true)
        case .noSession:
            nil
        }
    }

    /// Reads the item as it is now: its session first, then what the user did with it, then its kind.
    init(_ item: InboxItem, store: AppStore) {
        let inbox = store.inbox
        if case .started(let task) = item.kind {
            self = Self.started(task.status)
            return
        }
        if let session = Self.session(store.inboxPanes.state(ofItem: item.id)) {
            self = session
            return
        }
        let isRunning = !store.automations.runningRuns(of: item.automationID).isEmpty
        if case .question(_, let answer) = item.kind, answer != nil || inbox.pendingAnswers[item.id] != nil {
            self.init(
                word: "answered",
                color: isRunning || answer == nil ? Theme.Color.statusWorking : Theme.Color.textMuted,
                dot: isRunning || answer == nil ? .working : .done,
                isLive: isRunning || answer == nil
            )
            return
        }
        self = inbox.rerunning.contains(item.id) ? .runningAgain : .of(item.kind)
    }

    private init(word: String, color: RGBA, dot: DotStyle, isLive: Bool = false, isCalm: Bool = false) {
        self.word = word
        self.color = color
        self.dot = dot
        self.isLive = isLive
        self.isCalm = isCalm
    }

    /// A failure the user runs again.
    static let runningAgain = Self(word: "running", color: Theme.Color.statusWorking, dot: .working, isLive: true)

    /// The item's kind, when neither a session, an answer nor a run again speaks for it.
    static func of(_ kind: InboxItem.Kind) -> Self {
        switch kind {
        case .failure: Self(word: "failed", color: Theme.Color.statusError, dot: .error)
        case .question: Self(word: "question", color: Theme.Color.statusWaiting, dot: .waiting)
        case .digest: Self(word: "digest", color: Theme.Color.statusDone, dot: .done)
        case .report, .started: Self(word: "report", color: Theme.Color.statusDone, dot: .done)
        }
    }

    /// The dot of the item's row: grey once it was read and asks nothing.
    ///
    /// It keeps its own colour while the item asks something of the user or work goes on; a ring stays a ring, and
    /// the word keeps its colour.
    func rowDot(isAsking: Bool) -> DotStyle {
        if isAsking || isLive { return dot }
        switch dot {
        case .error, .waiting, .done, .working: return .quiet
        case .idle, .workingRing, .limit, .quiet, .hidden: return dot
        }
    }

    /// The status of a task an automation started.
    static func started(_ status: InboxStartedTask.Status) -> Self {
        switch status {
        case .queued: Self(word: "in queue", color: Theme.Color.textMuted, dot: .idle)
        case .working:
            Self(word: "working", color: Theme.Color.statusWorking, dot: .working, isLive: true, isCalm: true)
        case .done: Self(word: "done", color: Theme.Color.statusDone, dot: .done, isCalm: true)
        case .needsYou: Self(word: "needs you", color: Theme.Color.statusWaiting, dot: .waiting)
        }
    }
}
