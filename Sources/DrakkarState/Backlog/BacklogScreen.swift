import DrakkarCore
import Foundation
import Observation

/// One of the Backlog's filters; the counts of its choices leave it out.
package enum BacklogFacet: Sendable, Hashable {
    case status, label, project
}

/// How many tasks each choice of the Backlog's filters would show, with the other filters on.
package struct BacklogCounts: Sendable, Hashable {
    /// Every task the label and project filters let through: the count of Status All.
    package var all = 0
    /// Every task the status and project filters let through: the count of Label Any.
    package var anyLabel = 0
    /// Every task the status and label filters let through: the count of Project Any.
    package var anyProject = 0
    package var byStatus: [BacklogStatus: Int] = [:]
    package var byLabel: [BacklogLabel: Int] = [:]
    package var byProject: [String: Int] = [:]
}

/// One status group of the Backlog's list.
package struct BacklogGroup: Sendable, Hashable {
    package var status: BacklogStatus
    package var tasks: [BacklogTask]
    /// True when the group shows only its heading.
    package var isFolded: Bool
}

/// What the Backlog mode of a project shows: its filters, the selected tasks, the task over the whole area and
/// the task being edited.
///
/// The tasks themselves are the root's ``BacklogStore``; this is only how the window looks at them.
@Observable
package final class BacklogScreen {
    /// The status filter; `nil` for All.
    package var status: BacklogStatus?
    /// The label filter; `nil` for every label.
    package var label: BacklogLabel?
    /// The project filter of a folder of several repositories; `nil` for every project.
    package var project: String?
    /// The text of Filter by title or #number.
    package var query = ""
    /// The task whose card shows beside the list while one is selected, and the row the arrow keys move from.
    package private(set) var cursor: Int?
    /// The tasks selected, ``cursor`` among them; empty only while nothing is shown.
    package private(set) var selection: Set<Int> = []
    /// The row a range starts from: the last one clicked, or the first of Select All.
    @ObservationIgnored private var anchor: Int?
    /// The task shown over the whole work area, the list hidden.
    package var opened: Int?
    /// The task whose title and description are being edited.
    package var editing: Int?
    /// The groups that show only their heading while the status filter is All; Done starts folded.
    package var folded: Set<BacklogStatus> = [.done]
    /// The task selected before the filters showed nothing; selected again once they show it.
    @ObservationIgnored private var hiddenSelection: Int?

    /// Creates the look of a project's backlog: every task, Done folded; ``keepSelection(in:)`` picks the task.
    package init() {}

    /// The task under the cursor; setting it leaves that one task selected.
    package var selected: Int? {
        get { cursor }
        set {
            settle(cursor: newValue, selection: newValue.map { [$0] } ?? [])
            anchor = newValue
        }
    }

    /// True while any filter or the text narrows the list.
    package var isFiltered: Bool {
        status != nil || label != nil || project != nil || !query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Clears the filters and the text (Clear filters).
    package func clearFilters() {
        status = nil
        label = nil
        project = nil
        query = ""
    }

    // MARK: - Filters

    /// Tells whether the Backlog's filters let `task` through; `skipping` leaves one of them out, for its counts.
    package func matches(_ task: BacklogTask, skipping facet: BacklogFacet? = nil) -> Bool {
        (facet == .status || status == nil || task.status == status)
            && (facet == .label || label == nil || task.label == label)
            && (facet == .project || project.map(task.projects.contains) ?? true)
    }

    /// Tells whether Filter by title or #number finds `task`: `#26` or `26` by its number, else by its title.
    package func found(_ task: BacklogTask) -> Bool {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return true }
        let digits = text.hasPrefix("#") ? String(text.dropFirst()) : text
        if !digits.isEmpty, digits.allSatisfy(\.isASCII), let number = Int(digits) { return task.number == number }
        return task.title.localizedCaseInsensitiveContains(text)
    }

    /// The tasks the filters and the text show, in the backlog's order.
    package func visible(_ tasks: [BacklogTask]) -> [BacklogTask] {
        tasks.filter { matches($0) && found($0) }
    }

    /// The counts of each choice of the Backlog's filters, each with the other filters on.
    package func counts(_ tasks: [BacklogTask], projects: [String]) -> BacklogCounts {
        var counts = BacklogCounts()
        for status in BacklogStatus.allCases { counts.byStatus[status] = 0 }
        for label in BacklogLabel.allCases { counts.byLabel[label] = 0 }
        for project in projects { counts.byProject[project] = 0 }
        for task in tasks {
            if matches(task, skipping: .status) {
                counts.all += 1
                counts.byStatus[task.status, default: 0] += 1
            }
            if matches(task, skipping: .label) {
                counts.anyLabel += 1
                if let label = task.label { counts.byLabel[label, default: 0] += 1 }
            }
            if matches(task, skipping: .project) {
                counts.anyProject += 1
                for project in task.projects where counts.byProject[project] != nil {
                    counts.byProject[project, default: 0] += 1
                }
            }
        }
        return counts
    }

    /// The groups of the shown tasks: Todo, In progress, Done, those with tasks only.
    ///
    /// Todo and In progress keep the backlog's order; Done shows the last done first. A group folds only
    /// while the status filter is All: picking Done shows it open.
    package func groups(_ tasks: [BacklogTask]) -> [BacklogGroup] {
        let shown = visible(tasks)
        return BacklogStatus.allCases.compactMap { status in
            var members = shown.filter { $0.status == status }
            guard !members.isEmpty else { return nil }
            if status == .done { members = Self.lastDoneFirst(members) }
            return BacklogGroup(
                status: status,
                tasks: members,
                isFolded: self.status == nil && folded.contains(status)
            )
        }
    }

    /// Done tasks, the last done first; ties, and tasks with no time of Done, keep their order.
    private static func lastDoneFirst(_ tasks: [BacklogTask]) -> [BacklogTask] {
        tasks.enumerated()
            .sorted { first, second in
                let left = first.element.doneAt ?? .distantPast
                let right = second.element.doneAt ?? .distantPast
                return left != right ? left > right : first.offset < second.offset
            }
            .map(\.element)
    }

    /// Folds or unfolds a group; only while the status filter is All.
    package func toggleFold(_ status: BacklogStatus) {
        guard self.status == nil else { return }
        if folded.contains(status) { folded.remove(status) } else { folded.insert(status) }
    }

    // MARK: - Selection

    /// Returns the rows of the list: the tasks of the groups that are not folded, in their order.
    package func rows(_ tasks: [BacklogTask]) -> [BacklogTask] {
        groups(tasks).filter { !$0.isFolded }.flatMap(\.tasks)
    }

    private func rowNumbers(_ tasks: [BacklogTask]) -> [Int] {
        rows(tasks).map(\.number)
    }

    /// True while more than one task is selected.
    package var isSeveral: Bool { selection.count > 1 }

    /// Returns the tasks selected, in the order of the rows.
    ///
    /// With no selected row to show, as while every group is folded, it is the task of the card.
    package func selectedTasks(in tasks: [BacklogTask]) -> [BacklogTask] {
        let selectedRows = rows(tasks).filter { selection.contains($0.number) }
        return selectedRows.isEmpty ? tasks.filter { $0.number == cursor } : selectedRows
    }

    /// Returns what ⌘C copies: a ``BacklogTask/copyLine`` per selected task, with no newline at the end.
    package func selectedLines(in tasks: [BacklogTask]) -> String {
        selectedTasks(in: tasks).map(\.copyLine).joined(separator: "\n")
    }

    /// Adds a row to the selection or takes it off (⌘-click); the last one selected stays.
    ///
    /// The row clicked starts the next range. The cursor goes to it, or off it to the last row still selected.
    package func toggle(_ number: Int, in tasks: [BacklogTask]) {
        anchor = number
        if !selection.contains(number) {
            settle(cursor: number, selection: selection.union([number]))
            return
        }
        let others = rowNumbers(tasks).filter { $0 != number && selection.contains($0) }
        guard let last = others.last else { return }
        settle(cursor: last, selection: Set(others))
    }

    /// Selects the rows from the start of the range to `number`, across groups (⇧-click).
    package func extend(to number: Int, in tasks: [BacklogTask]) {
        let rows = rowNumbers(tasks)
        guard let end = rows.firstIndex(of: number) else { return }
        let start = anchor.flatMap(rows.firstIndex(of:)) ?? end
        anchor = rows[start]
        settle(cursor: number, selection: Set(rows[min(start, end)...max(start, end)]))
    }

    /// Moves the end of the range `offset` rows on (⇧↑↓), growing or shrinking it; past either end nothing moves.
    package func extendSelection(by offset: Int, in tasks: [BacklogTask]) {
        let rows = rowNumbers(tasks)
        guard let cursor, let index = rows.firstIndex(of: cursor), rows.indices.contains(index + offset) else { return }
        extend(to: rows[index + offset], in: tasks)
    }

    /// Selects every row of the list (⌘A); the tasks of folded groups are not among them.
    package func selectAll(in tasks: [BacklogTask]) {
        let rows = rowNumbers(tasks)
        guard let first = rows.first, let last = rows.last else { return }
        anchor = first
        settle(cursor: last, selection: Set(rows))
    }

    /// Leaves selected only the task under the cursor.
    package func collapse() {
        selected = cursor
    }

    private func settle(cursor next: Int?, selection kept: Set<Int>) {
        if cursor != next { cursor = next }
        if selection != kept { selection = kept }
    }

    /// The task the arrow keys reach after the one under the cursor, `offset` rows on, among the rows shown.
    ///
    /// - Returns: The next task's number; the first row when the cursor is on none; `nil` past either end.
    package func task(after offset: Int, in tasks: [BacklogTask]) -> Int? {
        let rows = rowNumbers(tasks)
        guard let cursor, let index = rows.firstIndex(of: cursor) else { return rows.first }
        let next = index + offset
        return rows.indices.contains(next) ? rows[next] : nil
    }

    /// Forgets the opened task and the edit of tasks that are gone, as after Delete.
    package func forget(missingFrom tasks: [BacklogTask]) {
        let numbers = Set(tasks.map(\.number))
        if let opened, !numbers.contains(opened) { self.opened = nil }
        if let editing, !numbers.contains(editing) { self.editing = nil }
    }

    /// Keeps what is selected on what the list shows.
    ///
    /// A row a folded group or a filter hides leaves the selection; the cursor then goes to the last row still
    /// selected, else to the first row. While every group is folded, the top task of the first group is selected:
    /// the card shows it. The task being edited or over the whole area stays the one selected while it exists,
    /// even hidden by a filter: a new card would end the edit. While the filters show nothing, nothing is selected,
    /// and the task under the cursor before comes back with them.
    package func keepSelection(in tasks: [BacklogTask]) {
        if let cursor, cursor == editing || cursor == opened, tasks.contains(where: { $0.number == cursor }) {
            selected = cursor
            return
        }
        let shown = groups(tasks)
        guard let top = shown.first?.tasks.first?.number else {
            if let cursor { hiddenSelection = cursor }
            selected = nil
            return
        }
        let held = cursor ?? hiddenSelection
        hiddenSelection = nil
        let rows = rowNumbers(tasks)
        guard let first = rows.first else {
            selected = top
            return
        }
        let kept = selection.intersection(rows)
        let next = rows.first { $0 == held } ?? rows.last(where: kept.contains) ?? first
        settle(cursor: next, selection: kept.union([next]))
        if kept.isEmpty || !rows.contains(where: { $0 == anchor }) { anchor = next }
    }

    /// The task selected once `number` is deleted: the row below it, else the one above; others keep theirs.
    package func selection(afterDeleting number: Int, in tasks: [BacklogTask]) -> Int? {
        guard selected == number else { return selected }
        return task(after: 1, in: tasks) ?? task(after: -1, in: tasks)
    }

    /// The task selected once the rows `numbers` leave the list: the nearest row below the last of them, else above
    /// it, that is neither among them nor selected. Call it before they leave.
    ///
    /// - Returns: The row's number; `nil` when no such row shows.
    package func selection(afterRemoving numbers: Set<Int>, in tasks: [BacklogTask]) -> Int? {
        let rows = rowNumbers(tasks)
        guard let last = rows.lastIndex(where: numbers.contains) else { return nil }
        let leaving = numbers.union(selection)
        return rows[(last + 1)...].first { !leaving.contains($0) } ?? rows[..<last].last { !leaving.contains($0) }
    }
}

/// When a backlog task was added or done, as the Backlog shows it.
package enum BacklogDates {
    /// The last column of a row: `now`, `12 min`, `3 h` today, `Yesterday`, the weekday this week, the date
    /// before that.
    package static func when(_ date: Date, now: Date, calendar: Calendar) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        switch SessionDates.day(of: date, now: now, calendar: calendar) {
        case .today:
            if seconds < 60 { return "now" }
            return seconds < 3600 ? "\(seconds / 60) min" : "\(seconds / 3600) h"
        case .yesterday:
            return "Yesterday"
        case .thisWeek:
            return weekdays[(calendar.component(.weekday, from: date) - 1) % 7]
        case .earlier:
            return SessionDates.date(date, now: now, calendar: calendar)
        }
    }

    /// The same time in a sentence, after Added or Merged: `just now`, `12 min ago`, `yesterday`, `on Mon`.
    package static func ago(_ date: Date, now: Date, calendar: Calendar) -> String {
        let short = when(date, now: now, calendar: calendar)
        if short == "now" { return "just now" }
        if short.hasSuffix(" min") || short.hasSuffix(" h") { return "\(short) ago" }
        if short == "Yesterday" { return "yesterday" }
        return "on \(short)"
    }

    private static let weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
}
