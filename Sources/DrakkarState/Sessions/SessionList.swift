import DrakkarCore
import Foundation

/// Which sessions the Branch filter of the Sessions list keeps.
package nonisolated enum SessionBranchFilter: Sendable, Hashable, CaseIterable {
    /// Every session.
    case all
    /// Sessions in the project's own checkout on the branch it has now.
    case main
    /// Sessions in agent workspaces, removed ones included.
    case workspaces
}

/// The filters row of the Sessions list; every filter applies at once.
package nonisolated struct SessionFilter: Sendable, Hashable {
    /// Text looked up in the title (which may be the first prompt) and the branch, ignoring case.
    package var text = ""
    package var branch = SessionBranchFilter.all
    /// Only sessions running now.
    package var liveOnly = false
    /// Sessions started by tools through the SDK; hidden by default.
    package var showsSDK = false

    package init(text: String = "", branch: SessionBranchFilter = .all, liveOnly: Bool = false, showsSDK: Bool = false)
    {
        self.text = text
        self.branch = branch
        self.liveOnly = liveOnly
        self.showsSDK = showsSDK
    }

    /// The text without surrounding spaces, as it is matched.
    package var query: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when a filter that Clear filters resets narrows the list; the sdk toggle is not one.
    package var narrows: Bool {
        !query.isEmpty || branch != .all || liveOnly
    }
}

/// Where a session ran, from its working directory.
package nonisolated enum SessionPlace: Sendable, Hashable {
    /// The project's own checkout, or a folder inside it.
    case main
    /// An agent workspace that still exists.
    case workspace(name: String, path: URL)
    /// A workspace folder that is gone; the session can be read but not continued there.
    case removedWorkspace(name: String)
    /// Outside the project.
    case elsewhere

    /// True for workspaces, removed ones included.
    package var isWorkspace: Bool {
        switch self {
        case .workspace, .removedWorkspace: true
        case .main, .elsewhere: false
        }
    }
}

/// Whether a session runs now, and where.
package nonisolated enum SessionLiveness: Sendable, Hashable {
    case ended
    /// In a pane of a Drakkar tab: Go to tab opens it.
    case inTab(tabID: UUID, paneID: UUID, status: AgentStatus)
    /// In a `claude` Drakkar did not start, such as in another terminal.
    case elsewhere(status: AgentStatus)

    /// True while a process runs the session.
    package var isLive: Bool {
        self != .ended
    }

    /// Status of the dot, `nil` for an ended session.
    package var status: AgentStatus? {
        switch self {
        case .ended: nil
        case .inTab(_, _, let status), .elsewhere(let status): status
        }
    }
}

/// One row of the Sessions list.
package nonisolated struct SessionRow: Sendable, Hashable, Identifiable {
    package var summary: SessionSummary
    package var place: SessionPlace
    package var liveness: SessionLiveness
    /// Time in the last column: `now`, `15:20`, `Sun 21:40`, `2 Oct`.
    package var when: String

    package var id: String { summary.id }

    /// The branch column: the session's git branch, or the folder of its workspace.
    package var branch: String {
        if let branch = summary.branch, !branch.isEmpty { return branch }
        switch place {
        case .workspace(let name, _), .removedWorkspace(let name): return name
        case .main, .elsewhere: return "—"
        }
    }

    /// Why Continue cannot run, `nil` when it can.
    package var continueProblem: String? {
        if case .removedWorkspace(let name) = place { return "Workspace \(name) was removed" }
        if liveness.isLive { return "Running now; Fork starts a new conversation from it" }
        return nil
    }
}

/// A day heading of the Sessions list and its rows.
package nonisolated struct SessionGroup: Sendable, Hashable, Identifiable {
    package var day: SessionDay
    package var rows: [SessionRow]

    package var id: SessionDay { day }
}

/// Day headings of the Sessions list, newest first.
package nonisolated enum SessionDay: Sendable, Hashable, CaseIterable {
    case today
    case yesterday
    /// The five days before yesterday.
    case thisWeek
    case earlier

    /// The heading, in capitals as the board has it.
    package var title: String {
        switch self {
        case .today: "TODAY"
        case .yesterday: "YESTERDAY"
        case .thisWeek: "THIS WEEK"
        case .earlier: "EARLIER"
        }
    }
}

/// What the Sessions list shows for a set of summaries and filters.
package nonisolated struct SessionListing: Sendable, Hashable {
    /// Rows that pass the filters, by day.
    package var groups: [SessionGroup]
    /// Rows the filters looked at: every session, without sdk ones unless they are shown.
    package var searched: Int
    /// Sessions that are not sdk ones, for the status bar.
    package var total: Int
    /// Live sessions among them.
    package var live: Int
    /// Sessions started through the SDK.
    package var sdk: Int

    /// Rows that pass the filters, in list order.
    package var rows: [SessionRow] {
        groups.flatMap(\.rows)
    }

    /// Builds the listing.
    ///
    /// - Parameters:
    ///   - rows: Every session of the project with its place and liveness, in any order.
    ///   - filter: The filters row.
    ///   - mainBranch: The branch of the project's own checkout, `nil` without git. The checkout
    ///     changes branches, so ``SessionBranchFilter/main`` leaves out sessions that ran there on
    ///     another one.
    ///   - now: The current time, which decides the day headings.
    ///   - calendar: Calendar and time zone of the headings.
    package init(rows: [SessionRow], filter: SessionFilter, mainBranch: String?, now: Date, calendar: Calendar) {
        let sorted = rows.sorted { $0.summary.updatedAt > $1.summary.updatedAt }
        let pool = sorted.filter { filter.showsSDK || !$0.summary.isSDK }
        let query = filter.query.lowercased()
        let listed = pool.filter { row in
            let matchesText =
                query.isEmpty || row.summary.title.lowercased().contains(query)
                || row.branch.lowercased().contains(query)
            let matchesBranch =
                switch filter.branch {
                case .all: true
                case .main: row.place == .main && (mainBranch == nil || row.summary.branch == mainBranch)
                case .workspaces: row.place.isWorkspace
                }
            return matchesText && matchesBranch && (!filter.liveOnly || row.liveness.isLive)
        }
        var byDay: [SessionDay: [SessionRow]] = [:]
        for row in listed {
            byDay[SessionDates.day(of: row.summary.updatedAt, now: now, calendar: calendar), default: []].append(row)
        }
        groups = SessionDay.allCases.compactMap { day in byDay[day].map { SessionGroup(day: day, rows: $0) } }
        searched = pool.count
        let interactive = sorted.filter { !$0.summary.isSDK }
        total = interactive.count
        live = interactive.filter(\.liveness.isLive).count
        sdk = sorted.count - interactive.count
    }
}

/// Dates of the Sessions screens, in the board's 24-hour, English style whatever the locale.
package nonisolated enum SessionDates {
    private static let weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    /// Days before yesterday that still count as this week.
    private static let weekDays = 6

    /// The day heading `date` falls under.
    package static func day(of date: Date, now: Date, calendar: Calendar) -> SessionDay {
        let days =
            calendar.dateComponents(
                [.day],
                from: calendar.startOfDay(for: date),
                to: calendar.startOfDay(for: now)
            ).day ?? 0
        switch days {
        case ..<1: return .today
        case 1: return .yesterday
        case ...weekDays: return .thisWeek
        default: return .earlier
        }
    }

    /// The last column of a row: `now` while the agent works or waits, the time today and
    /// yesterday, the weekday this week, the date before that.
    package static func when(_ date: Date, isBusy: Bool, now: Date, calendar: Calendar) -> String {
        if isBusy { return "now" }
        switch day(of: date, now: now, calendar: calendar) {
        case .today, .yesterday:
            return time(date, calendar: calendar)
        case .thisWeek:
            let weekday = calendar.component(.weekday, from: date)
            return "\(weekdays[(weekday - 1) % 7]) \(time(date, calendar: calendar))"
        case .earlier:
            return self.date(date, now: now, calendar: calendar)
        }
    }

    /// `14:02`.
    package static func time(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// `12 Oct`, with the year when it is not this year: `12 Oct 2025`.
    package static func date(_ date: Date, now: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.day, .month, .year], from: date)
        let text = "\(parts.day ?? 1) \(months[((parts.month ?? 1) - 1) % 12])"
        return parts.year == calendar.component(.year, from: now) ? text : "\(text) \(parts.year ?? 0)"
    }

    /// How long ago: `just now`, `5m ago`, `2h ago`, `3d ago`, then the date.
    package static func ago(_ date: Date, now: Date, calendar: Calendar) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        switch seconds {
        case ..<60: return "just now"
        case ..<3600: return "\(seconds / 60)m ago"
        case ..<86_400: return "\(seconds / 3600)h ago"
        case ..<(86_400 * 7): return "\(seconds / 86_400)d ago"
        default: return "on " + self.date(date, now: now, calendar: calendar)
        }
    }

    /// `12 Oct, 14:02 – 15:20`, or with both dates when the session spans days.
    package static func span(from start: Date?, to end: Date, now: Date, calendar: Calendar) -> String {
        let endText = "\(self.date(end, now: now, calendar: calendar)), \(time(end, calendar: calendar))"
        guard let start else { return endText }
        let startText = "\(self.date(start, now: now, calendar: calendar)), \(time(start, calendar: calendar))"
        if calendar.isDate(start, inSameDayAs: end) {
            return "\(startText) – \(time(end, calendar: calendar))"
        }
        return "\(startText) – \(endText)"
    }
}

extension SessionListing {
    /// Builds the listing off the main actor, then the time column of the rows it lists.
    ///
    /// - Parameters:
    ///   - rows: Every session with its place and liveness; the time column is filled here.
    ///   - filter: The filters row.
    ///   - mainBranch: The branch of the project's own checkout, `nil` without git.
    ///   - now: The current time, which decides the day headings and the times.
    ///   - calendar: Calendar and time zone of the headings and the times.
    /// - Returns: The listing; partial when the task is cancelled, as a newer change does.
    @concurrent
    package static func make(
        _ rows: [SessionRow],
        filter: SessionFilter,
        mainBranch: String?,
        now: Date,
        calendar: Calendar
    ) async -> SessionListing {
        SessionListing(rows: rows, filter: filter, mainBranch: mainBranch, now: now, calendar: calendar)
            .timed(now: now, calendar: calendar)
    }

    /// The listing with the time column of every listed row: only those, a filter leaves few.
    nonisolated func timed(now: Date, calendar: Calendar) -> SessionListing {
        var listing = self
        for group in listing.groups.indices {
            for index in listing.groups[group].rows.indices {
                if Task.isCancelled { return listing }
                let row = listing.groups[group].rows[index]
                listing.groups[group].rows[index].when = SessionDates.when(
                    row.summary.updatedAt,
                    isBusy: row.liveness.status?.isBusy ?? false,
                    now: now,
                    calendar: calendar
                )
            }
        }
        return listing
    }
}
