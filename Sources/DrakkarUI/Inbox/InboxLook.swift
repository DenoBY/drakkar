import AppKit
import DrakkarCore
import DrakkarState

/// Sizes of the Inbox.
enum InboxMetrics {
    static let listWidth = Scale.length(360)
    static let headHeight = Scale.length(40)
    static let headRight = Scale.length(12)
    static let headLeft = Scale.length(10)
    static let rowsInset = DesignTokens.Space.s6
    static let rowGap = DesignTokens.Space.s2
    static let rowHeight = Scale.length(50)
    static let rowInset = DesignTokens.Space.s8
    static let rowTop = Scale.length(7)
    static let rowTitle = Scale.length(18)
    static let rowSub = Scale.length(16)
    static let cardTop = DesignTokens.Space.s16
    static let cardSide = Scale.length(20)
    static let cardTitleGap = DesignTokens.Space.s10
    /// The card's column: narrower than a wide window, so lines stay readable, and centred in it.
    static let textWidth = Scale.length(720)
    static let boxGap = DesignTokens.Space.s16
    static let boxInset = DesignTokens.Space.s4
    static let boxRadius = DesignTokens.Radius.md
    static let decisionMinHeight = Scale.length(38)
    static let decisionTop = DesignTokens.Space.s6
    static let decisionSide = DesignTokens.Space.s10
    static let decisionName = Scale.length(18)
    static let decisionResult = Scale.length(16)
    static let decisionGap: CGFloat = 1
    static let boxHeader = Scale.length(26)
    static let statusRow = Scale.length(30)
    /// Its text starts where the text of a row of decisions does, in from the box's edge.
    static let problemSide = boxInset + decisionSide
    static let problemTop = DesignTokens.Space.s10
    static let problemGap = DesignTokens.Space.s8
    static let problemActionsGap = DesignTokens.Space.s8
    static let problemDetailGap = DesignTokens.Space.s10
    static let detailsChevron: CGFloat = 10
    static let countsGap = DesignTokens.Space.s4
    static let groupGap = DesignTokens.Space.s16
    static let groupBelow = DesignTokens.Space.s6
    static let secondaryGap = DesignTokens.Space.s8
    static let statsGap = Scale.length(18)
    static let logGap = DesignTokens.Space.s8
    static let emptyIcon: CGFloat = 40
    static let emptyTextWidth = Scale.length(400)
    static let filterMenuWidth = Scale.length(230)
    static let projectMenuWidth = Scale.length(220)
    static let placeMenuWidth = Scale.length(180)
    static let barSide = Scale.length(14)
    static let backHeight = Scale.length(20)
}

/// How the Inbox writes moments and amounts.
enum InboxFormat {
    /// The time on a row: `08:04` today, `Mon 18:20` this week, `Oct 26` before that.
    static func rowTime(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return time(date) }
        if isThisWeek(date, now: now, calendar: calendar) { return "\(weekday(date)) \(time(date))" }
        return day(date)
    }

    /// The moment in a card's last line: `Today 08:04`, `Mon 18:20`, `Oct 26 09:00`.
    static func cardTime(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(time(date))" }
        if isThisWeek(date, now: now, calendar: calendar) { return "\(weekday(date)) \(time(date))" }
        return "\(day(date)) \(time(date))"
    }

    /// `38s`, `3m 12s`, `1h 00m`.
    static func duration(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        if whole < 60 { return "\(whole)s" }
        if whole < 3600 { return "\(whole / 60)m \(String(format: "%02d", whole % 60))s" }
        return "\(whole / 3600)h \(String(format: "%02d", whole % 3600 / 60))m"
    }

    /// `512 tokens`, `18.4k tokens`.
    static func tokens(_ count: Int) -> String {
        count < 1000 ? "\(count) tokens" : "\(String(format: "%.1f", Double(count) / 1000))k tokens"
    }

    /// `Urgent: 2 · High: 1 · Normal: 8`, urgent and high in their colours and a count of none left out.
    static func counts(_ counts: InboxPlanLayout.Counts) -> NSAttributedString {
        let font = DesignTokens.Text.small.nsFont
        let parts: [(String, RGBA)] = [
            counts.urgent > 0 ? ("Urgent: \(counts.urgent)", Theme.Color.statusError) : nil,
            counts.high > 0 ? ("High: \(counts.high)", Theme.Color.statusWaiting) : nil,
            counts.normal > 0 ? ("Normal: \(counts.normal)", Theme.Color.textMuted) : nil,
        ].compactMap(\.self)
        let line = NSMutableAttributedString()
        for (index, part) in parts.enumerated() {
            let muted: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.Color.textMuted.nsColor]
            if index > 0 { line.append(NSAttributedString(string: " · ", attributes: muted)) }
            line.append(
                NSAttributedString(string: part.0, attributes: [.font: font, .foregroundColor: part.1.nsColor])
            )
        }
        return line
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

    /// What a session in the terminal says of its item, `nil` without one.
    private static func session(_ state: InboxSessionState) -> InboxItemLook? {
        switch state {
        case .busy:
            InboxItemLook(word: AgentStatus.working.word, color: Theme.Color.statusWorking, dot: .working, isLive: true)
        case .needsYou:
            InboxItemLook(word: "needs you", color: Theme.Color.statusWaiting, dot: .waiting)
        case .idle:
            InboxItemLook(word: AgentStatus.idle.word, color: Theme.Color.textMuted, dot: .idle)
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

    private init(word: String, color: RGBA, dot: DotStyle, isLive: Bool = false) {
        self.word = word
        self.color = color
        self.dot = dot
        self.isLive = isLive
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
        case .working: Self(word: "working", color: Theme.Color.statusWorking, dot: .working, isLive: true)
        case .done: Self(word: "done", color: Theme.Color.statusDone, dot: .done)
        case .needsYou: Self(word: "needs you", color: Theme.Color.statusWaiting, dot: .waiting)
        }
    }
}
