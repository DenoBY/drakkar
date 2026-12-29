import DrakkarModel
import Foundation

package nonisolated struct InboxGroup: Sendable, Hashable {
    package nonisolated enum Heading: Sendable, Hashable {
        case needsAnswer
        case day(String)

        package var title: String {
            switch self {
            case .needsAnswer: "NEEDS AN ANSWER"
            case .day(let words): words
            }
        }
    }

    package var heading: Heading?
    package var items: [InboxItem]

    static func inOrder(_ items: [InboxItem], needsAnswer: (InboxItem) -> Bool, calendar: Calendar) -> [InboxItem] {
        var asking: [InboxItem] = []
        var days: [Date: [InboxItem]] = [:]
        for item in items {
            if needsAnswer(item) {
                asking.append(item)
            } else {
                days[calendar.startOfDay(for: item.createdAt), default: []].append(item)
            }
        }
        return asking + days.keys.sorted(by: >).flatMap { days[$0] ?? [] }
    }

    static func groups(
        of items: [InboxItem],
        needsAnswer: (InboxItem) -> Bool,
        now: Date,
        calendar: Calendar
    ) -> [InboxGroup] {
        var groups: [InboxGroup] = []
        for item in items {
            let heading =
                needsAnswer(item)
                ? Heading.needsAnswer
                : .day(SessionDates.heading(of: item.createdAt, now: now, calendar: calendar))
            if let last = groups.indices.last, groups[last].heading == heading {
                groups[last].items.append(item)
            } else {
                groups.append(InboxGroup(heading: heading, items: [item]))
            }
        }
        return groups
    }
}

extension InboxStore {
    package func groups(of items: [InboxItem], now: Date, calendar: Calendar = .current) -> [InboxGroup] {
        guard view == .inbox else { return items.isEmpty ? [] : [InboxGroup(heading: nil, items: items)] }
        return InboxGroup.groups(of: items, needsAnswer: { needsAnswer($0) }, now: now, calendar: calendar)
    }

    func needsAnswer(_ item: InboxItem) -> Bool {
        guard case .question(_, nil) = item.kind else { return false }
        return pendingAnswers[item.id] == nil
    }
}
