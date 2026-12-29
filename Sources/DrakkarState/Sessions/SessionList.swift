import DrakkarModel
import Foundation

/// Which sessions the Branch filter of the Sessions list keeps.
package nonisolated enum SessionBranchFilter: Sendable, Hashable {
    /// Every session.
    case all
    /// Sessions in agent workspaces, removed ones included.
    case workspaces
    /// Sessions whose git branch is this one, wherever they ran.
    case branch(String)
}

/// A branch of the Branch filter's menu: a branch some sessions ran on, and how many did.
package nonisolated struct SessionBranchCount: Sendable, Hashable {
    package var name: String
    package var sessions: Int
    /// True when one of its sessions ran in a workspace: the menu marks it with the workspaces icon.
    package var inWorkspace: Bool

    package init(name: String, sessions: Int, inWorkspace: Bool = false) {
        self.name = name
        self.sessions = sessions
        self.inWorkspace = inWorkspace
    }
}

package nonisolated struct SessionAgentCount: Sendable, Hashable {
    package var agent: AgentKind
    package var sessions: Int
}

/// The filters row of the Sessions list; every filter applies at once.
package nonisolated struct SessionFilter: Sendable, Hashable {
    /// Text looked up in the title (which may be the first prompt) and the branch, ignoring case.
    package var text = ""
    package var branch = SessionBranchFilter.all
    package var agent: AgentKind?
    /// Only sessions running now.
    package var liveOnly = false
    /// Only starred sessions; it narrows like the others and never brings back a hidden one.
    package var favouritesOnly = false
    package var sdk = SDKSessionsFilter.all

    package init(
        text: String = "",
        branch: SessionBranchFilter = .all,
        agent: AgentKind? = nil,
        liveOnly: Bool = false,
        favouritesOnly: Bool = false,
        sdk: SDKSessionsFilter = .all
    ) {
        self.text = text
        self.branch = branch
        self.agent = agent
        self.liveOnly = liveOnly
        self.favouritesOnly = favouritesOnly
        self.sdk = sdk
    }

    /// The text without surrounding spaces, as it is matched.
    package var query: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when a filter that Clear filters resets narrows the list.
    ///
    /// Without sdk is not one: every reset would bring back what the user hid.
    package var narrows: Bool {
        !query.isEmpty || branch != .all || agent != nil || liveOnly || favouritesOnly || sdk == .only
    }

    package var cleared: SessionFilter {
        SessionFilter(sdk: sdk == .without ? .without : .all)
    }

    /// True when the lowercased text `query` is in the title or the branch of `row`.
    fileprivate static func text(_ query: String, matches row: SessionRow) -> Bool {
        query.isEmpty || row.summary.title.lowercased().contains(query) || row.branch.lowercased().contains(query)
    }

    fileprivate func branchMatches(_ row: SessionRow) -> Bool {
        switch branch {
        case .all: true
        case .workspaces: row.place.isWorkspace
        // The project's checkout changes branches; the branch a session recorded tells
        // which one it ran on, its folder does not.
        case .branch(let name): row.summary.branch == name
        }
    }

    fileprivate func agentMatches(_ row: SessionRow) -> Bool {
        agent == nil || agent == row.summary.agent
    }

    fileprivate func sdkMatches(_ row: SessionRow) -> Bool {
        switch sdk {
        case .all: true
        case .without: !row.isSDK
        case .only: row.isSDK
        }
    }

    /// This filter without what hides `row`; what leaves it in the list stays as the user set it.
    package func showing(_ row: SessionRow) -> SessionFilter {
        var shown = self
        if !Self.text(query.lowercased(), matches: row) { shown.text = "" }
        if !branchMatches(row) { shown.branch = .all }
        if !agentMatches(row) { shown.agent = nil }
        if !row.liveness.isLive { shown.liveOnly = false }
        if !row.isFavourite { shown.favouritesOnly = false }
        if !sdkMatches(row) { shown.sdk = .all }
        return shown
    }
}

/// Where a session ran, from its working directory.
package nonisolated enum SessionPlace: Sendable, Hashable {
    /// The project's own checkout, or a folder inside it.
    case main
    /// An agent workspace that still exists.
    case workspace(name: String, path: URL)
    /// A workspace folder that is gone; the session continues in the main checkout and cannot be forked.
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
    /// In an agent Drakkar did not start, such as in another terminal.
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
    /// Starred in this project: ★ after the title.
    package var isFavourite = false
    /// The conversation about code the session is, `nil` for any other.
    package var ask: SessionAsk?

    package var id: String { summary.id }

    /// True for a session a tool started that the Sessions filter tells apart; a conversation about code is not one.
    package var isSDK: Bool {
        summary.isHeadless && ask == nil
    }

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
        liveness.isLive ? "Running now; Fork starts a new conversation from it" : nil
    }
}

/// The mark of a row of a conversation about code: `ask` and the code it was about, `conn.py · +1 file`.
package nonisolated struct SessionAsk: Sendable, Hashable {
    /// The files the questions were sent with, paths from the copy's root, in the order they came.
    package var places: [String]

    package init(places: [String]) {
        self.places = places
    }

    /// The name of the first file and how many others: `conn.py`, `conn.py · +2 files`; empty without code.
    package var placesLabel: String {
        guard let first = places.first else { return "" }
        let name = first.split(separator: "/").last.map(String.init) ?? first
        let others = places.count - 1
        guard others > 0 else { return name }
        return "\(name) · +" + plural(others, "file")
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

    /// The heading, in capitals.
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
    /// Sessions the filters looked at: every one, less the sdk ones hidden by Without sdk.
    package var searched: Int
    /// Live sessions among them.
    package var live: Int
    /// Sessions started through the SDK, conversations about code aside, hidden ones too.
    package var sdk: Int
    package var withoutSDK: Int
    /// Favourites among the sessions the filters looked at, for the Favourites toggle.
    package var favourites: Int
    /// Git branches of the sessions the filters looked at, the one with the newest session first.
    package var branches: [SessionBranchCount]
    package var agents: [SessionAgentCount]
    /// Sessions the filters looked at that ran in agent workspaces, removed ones included.
    package var inWorkspaces: Int

    /// Rows that pass the filters, in list order.
    package var rows: [SessionRow] {
        groups.flatMap(\.rows)
    }

    /// Builds the listing.
    ///
    /// - Parameters:
    ///   - rows: Every session of the project with its place and liveness, in any order.
    ///   - filter: The filters row.
    ///   - now: The current time, which decides the day headings.
    ///   - calendar: Calendar and time zone of the headings.
    package init(rows: [SessionRow], filter: SessionFilter, now: Date, calendar: Calendar) {
        let sorted = rows.sorted { $0.summary.updatedAt > $1.summary.updatedAt }
        let pool = sorted.filter { filter.sdk != .without || !$0.isSDK }
        let query = filter.query.lowercased()
        let listed = pool.filter { row in
            SessionFilter.text(query, matches: row) && filter.branchMatches(row) && filter.agentMatches(row)
                && filter.sdkMatches(row)
                && (!filter.liveOnly || row.liveness.isLive) && (!filter.favouritesOnly || row.isFavourite)
        }
        branches = Self.branches(of: pool)
        agents = AgentKind.agents.compactMap { agent in
            let sessions = pool.count { $0.summary.agent == agent }
            return sessions == 0 ? nil : SessionAgentCount(agent: agent, sessions: sessions)
        }
        favourites = pool.count(where: \.isFavourite)
        inWorkspaces = pool.count { $0.place.isWorkspace }
        var byDay: [SessionDay: [SessionRow]] = [:]
        for row in listed {
            byDay[SessionDates.day(of: row.summary.updatedAt, now: now, calendar: calendar), default: []].append(row)
        }
        groups = SessionDay.allCases.compactMap { day in byDay[day].map { SessionGroup(day: day, rows: $0) } }
        searched = pool.count
        live = pool.count(where: \.liveness.isLive)
        sdk = sorted.count(where: \.isSDK)
        withoutSDK = sorted.count - sdk
    }

    /// Branches of `rows`, newest first, in the order their newest sessions come.
    private static func branches(of rows: [SessionRow]) -> [SessionBranchCount] {
        var counts: [String: Int] = [:]
        var order: [String] = []
        var inWorkspaces: Set<String> = []
        for row in rows {
            guard let name = row.summary.branch, !name.isEmpty else { continue }
            if counts[name] == nil { order.append(name) }
            counts[name, default: 0] += 1
            if row.place.isWorkspace { inWorkspaces.insert(name) }
        }
        return order.map {
            SessionBranchCount(name: $0, sessions: counts[$0] ?? 0, inWorkspace: inWorkspaces.contains($0))
        }
    }
}

/// Dates of the Sessions screens, in 24-hour, English style whatever the locale.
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

    package static func heading(of date: Date, now: Date, calendar: Calendar) -> String {
        let group = day(of: date, now: now, calendar: calendar)
        switch group {
        case .today, .yesterday:
            return group.title
        case .thisWeek, .earlier:
            let parts = calendar.dateComponents([.day, .month, .year], from: date)
            let text = "\(months[((parts.month ?? 1) - 1) % 12]) \(parts.day ?? 1)".uppercased()
            return parts.year == calendar.component(.year, from: now) ? text : "\(text), \(parts.year ?? 0)"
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

    /// When ``ago(_:now:calendar:)`` of `date` next reads differently, as `5m ago` turns `6m ago`;
    /// `nil` once it shows the date.
    package static func agoChanges(_ date: Date, after now: Date) -> Date? {
        let seconds = Int(now.timeIntervalSince(date))
        let step: Int
        switch seconds {
        case ..<0: return date
        case ..<3600: step = 60
        case ..<86_400: step = 3600
        case ..<(86_400 * 7): step = 86_400
        default: return nil
        }
        return date.addingTimeInterval(TimeInterval((seconds / step + 1) * step))
    }

    /// When a session was last written, short, for a menu note: `now`, `5m`, `2h` today, `Yesterday`, then
    /// ``date(_:now:calendar:)``; `now` for a session without a transcript yet.
    package static func short(_ date: Date?, now: Date, calendar: Calendar) -> String {
        guard let date else { return "now" }
        let seconds = Int(now.timeIntervalSince(date))
        switch day(of: date, now: now, calendar: calendar) {
        case .today:
            if seconds < 60 { return "now" }
            return seconds < 3600 ? "\(seconds / 60)m" : "\(seconds / 3600)h"
        case .yesterday:
            return "Yesterday"
        case .thisWeek, .earlier:
            return self.date(date, now: now, calendar: calendar)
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
    ///   - now: The current time, which decides the day headings and the times.
    ///   - calendar: Calendar and time zone of the headings and the times.
    /// - Returns: The listing; partial when the task is cancelled, as a newer change does.
    @concurrent
    package static func make(_ rows: [SessionRow], filter: SessionFilter, now: Date, calendar: Calendar) async
        -> SessionListing
    {
        SessionListing(rows: rows, filter: filter, now: now, calendar: calendar).timed(now: now, calendar: calendar)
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
