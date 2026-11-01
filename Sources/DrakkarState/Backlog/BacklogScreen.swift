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

/// What the Backlog mode of a project shows: its filters, the selected task, the task over the whole area and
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
    /// The task whose card shows beside the list.
    package var selected: Int?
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

    /// The task the arrow keys reach after the selected one, `offset` rows on, among the rows shown.
    ///
    /// - Returns: The next task's number; the first row when none is selected; `nil` past either end.
    package func task(after offset: Int, in tasks: [BacklogTask]) -> Int? {
        let rows = groups(tasks).filter { !$0.isFolded }.flatMap(\.tasks).map(\.number)
        guard let selected, let index = rows.firstIndex(of: selected) else { return rows.first }
        let next = index + offset
        return rows.indices.contains(next) ? rows[next] : nil
    }

    /// Forgets the opened task and the edit of tasks that are gone, as after Delete.
    package func forget(missingFrom tasks: [BacklogTask]) {
        let numbers = Set(tasks.map(\.number))
        if let opened, !numbers.contains(opened) { self.opened = nil }
        if let editing, !numbers.contains(editing) { self.editing = nil }
    }

    /// Keeps a task selected while the filters show any: the selected one while they show it, else the first.
    ///
    /// A folded group keeps its selected task. The task being edited or over the whole area stays selected while
    /// it exists, even hidden by a filter: a new card would end the edit. While the filters show nothing, nothing
    /// is selected, and the task selected before comes back with them.
    package func keepSelection(in tasks: [BacklogTask]) {
        let next = selection(in: tasks)
        if selected != next { selected = next }
    }

    private func selection(in tasks: [BacklogTask]) -> Int? {
        if let selected, selected == editing || selected == opened, tasks.contains(where: { $0.number == selected }) {
            return selected
        }
        let shown = visible(tasks)
        if shown.isEmpty {
            if let selected { hiddenSelection = selected }
            return nil
        }
        let held = selected ?? hiddenSelection
        hiddenSelection = nil
        if let held, shown.contains(where: { $0.number == held }) { return held }
        let shownGroups = groups(tasks)
        let rows = shownGroups.filter { !$0.isFolded }.flatMap(\.tasks)
        return (rows.first ?? shownGroups.flatMap(\.tasks).first)?.number
    }

    /// The task selected once `number` is deleted: the row below it, else the one above; others keep theirs.
    package func selection(afterDeleting number: Int, in tasks: [BacklogTask]) -> Int? {
        guard selected == number else { return selected }
        return task(after: 1, in: tasks) ?? task(after: -1, in: tasks)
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
