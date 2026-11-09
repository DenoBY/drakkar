#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A project's backlog as one machine's replica of it: each task a record of fields, so machines that change it apart
/// come together field by field.
///
/// - A task's fields: `number`, `title`, `body`, `label`, `projects`, `createdAt`, `state` (status with what goes
///   with it: when done, the link, the commit, the deletion), `order` and `removed`. The fields of `state` change
///   together, so a task is never done on one machine's word with another's link.
/// - `order` is a fraction: a task goes between its neighbours without moving them. Two tasks of one order keep the
///   order of their ids.
/// - A removed task stays as `removed`, and nothing brings it back: the removal wins, as on one host. Its title,
///   body, label and projects are emptied with it: no replica keeps or passes on the text of a removed task.
/// - Two machines may number two tasks alike while apart. The task that took the number first keeps it, the other
///   takes the next free one, and the replica that sees it writes so.
/// - The record `""` keeps each replica's next number in a field of its own (`nextNumber.<replica>`), and the
///   backlog's is the highest: a number a removed task had is never given again, on any machine.
/// - A client's change names tasks by the numbers it read; one another machine's task took since goes to the task
///   made at the same moment (``BacklogChanges/retargeted(in:)``).
package struct BacklogReplica: Codable, Hashable, Sendable {
    package private(set) var replica: Replica

    /// The record of what belongs to the backlog as a whole.
    static let backlogRecord = ""

    private enum Field {
        static let number = "number"
        static let title = "title"
        static let body = "body"
        static let label = "label"
        static let projects = "projects"
        static let createdAt = "createdAt"
        static let state = "state"
        static let order = "order"
        static let removed = "removed"
        static let nextNumber = "nextNumber"
        /// The task's keys that go in `state`, as `BacklogTask` encodes them.
        static let stateKeys = ["status", "doneAt", "link", "commit", "deletion"]
    }

    /// The backlog as the replica shows it, and the record of each task by its number.
    package struct View: Sendable, Hashable {
        package var backlog: Backlog
        package var records: [Int: String]
    }

    /// An empty replica of id `id`.
    package init(id: String) {
        replica = Replica(id: id)
    }

    /// A replica of id `id` holding `backlog` as its own writes, for a backlog kept before replicas.
    ///
    /// - Parameters:
    ///   - id: The new replica's id.
    ///   - backlog: The backlog kept before.
    ///   - now: The wall clock in milliseconds since 1970.
    package init(id: String, holding backlog: Backlog, now: Int64) {
        replica = Replica(id: id)
        for (index, task) in backlog.tasks.enumerated() {
            write(task, as: Self.newRecord(), order: Double(index), now: now)
        }
        if !backlog.isUnused { keepNextNumber(backlog.nextNumber, now: now) }
    }

    /// True for a replica that never had a write.
    package var isUnused: Bool { replica.records.isEmpty }

    /// How far the replica's journal goes.
    package var position: ReplicaPosition { replica.position }

    /// The backlog the replica holds.
    package var backlog: Backlog { view.backlog }

    /// The backlog the replica holds, with the record of each task.
    package var view: View {
        struct Live {
            var record: String
            var task: BacklogTask
            var order: Double
            var numbered: HybridTime
        }
        var live: [Live] = []
        var highest = 0
        for (record, fields) in replica.records where record != Self.backlogRecord {
            if let number = fields[Field.number]?.value.intValue { highest = max(highest, number) }
            guard fields[Field.removed]?.value != .bool(true),
                let task = Self.task(of: fields),
                let numbered = fields[Field.number]?.time
            else { continue }
            live.append(
                Live(record: record, task: task, order: fields[Field.order]?.value.doubleValue ?? 0, numbered: numbered)
            )
        }
        var next = max(keptNextNumber, highest + 1)
        // The first to take a number keeps it; the others take the next free ones in the order they took theirs.
        var holders: [Int: Live] = [:]
        var others: [Live] = []
        for task in live.sorted(by: { ($0.numbered, $0.record) < ($1.numbered, $1.record) }) {
            if holders[task.task.number] == nil {
                holders[task.task.number] = task
            } else {
                others.append(task)
            }
        }
        var numbers: [String: Int] = [:]
        for task in holders.values { numbers[task.record] = task.task.number }
        for task in others {
            numbers[task.record] = next
            next += 1
        }
        let ordered = live.sorted { ($0.order, $0.record) < ($1.order, $1.record) }
        var tasks: [BacklogTask] = []
        var records: [Int: String] = [:]
        for entry in ordered {
            let number = numbers[entry.record] ?? entry.task.number
            tasks.append(number == entry.task.number ? entry.task : entry.task.numbered(number))
            records[number] = entry.record
        }
        return View(backlog: Backlog(tasks: tasks, nextNumber: next), records: records)
    }

    /// The writes `position` does not cover.
    package func changes(since position: ReplicaPosition) -> ReplicaChanges {
        replica.changes(since: position)
    }

    /// Lays a client's changes over the backlog as this replica's writes.
    ///
    /// - Parameters:
    ///   - changes: The changes, by the client's numbers.
    ///   - now: The wall clock in milliseconds since 1970.
    /// - Returns: The added tasks numbered anew, as ``BacklogChanges/applied(to:)`` gives them.
    package mutating func change(_ changes: BacklogChanges, now: Int64) -> [Int: Int] {
        let before = view
        // A task numbered anew by another machine's since the client read: the change goes to the task it meant.
        let (after, renumbered) = changes.retargeted(in: before.backlog).applied(to: before.backlog)
        let old = Dictionary(before.backlog.tasks.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
        let kept = Set(after.tasks.map(\.number))
        for task in before.backlog.tasks where !kept.contains(task.number) {
            guard let record = before.records[task.number] else { continue }
            replica.write(.bool(true), to: Field.removed, of: record, now: now)
            for (field, empty) in Self.emptyText { replica.write(empty, to: field, of: record, now: now) }
        }
        var orders: [Double?] = after.tasks.map { task in
            guard old[task.number] != nil, let record = before.records[task.number] else { return nil }
            return replica.value(of: Field.order, in: record)?.doubleValue ?? 0
        }
        for (index, task) in after.tasks.enumerated() {
            if let was = old[task.number], let record = before.records[task.number] {
                if was != task { write(task, as: record, order: nil, now: now) }
                continue
            }
            let lower = orders[..<index].last { $0 != nil } ?? nil
            let upper = orders[(index + 1)...].first { $0 != nil } ?? nil
            let order = Self.order(between: lower, and: upper)
            orders[index] = order
            write(task, as: Self.newRecord(), order: order, now: now)
        }
        if after.nextNumber > before.backlog.nextNumber { keepNextNumber(after.nextNumber, now: now) }
        settleNumbers(now: now)
        return renumbered
    }

    /// Lays another replica's changes over this one, and numbers anew a task that came under a number taken.
    ///
    /// - Parameters:
    ///   - changes: The other replica's changes.
    ///   - now: The wall clock in milliseconds since 1970.
    /// - Returns: True when the backlog changed.
    @discardableResult
    package mutating func apply(_ changes: ReplicaChanges, now: Int64) -> Bool {
        let changed = !replica.apply(changes).isEmpty
        let settled = settleNumbers(now: now)
        return changed || settled
    }

    /// Writes the numbers the view gave tasks that came under a number taken, so every replica shows the same.
    ///
    /// - Returns: True when it wrote any.
    @discardableResult
    private mutating func settleNumbers(now: Int64) -> Bool {
        let view = view
        var wrote = false
        for (number, record) in view.records where replica.value(of: Field.number, in: record)?.intValue != number {
            wrote = replica.write(.number(Double(number)), to: Field.number, of: record, now: now) || wrote
        }
        if wrote { keepNextNumber(view.backlog.nextNumber, now: now) }
        return wrote
    }

    /// The highest next number any replica kept: one replica's lower number never takes back another's.
    private var keptNextNumber: Int {
        let fields = replica.records[Self.backlogRecord] ?? [:]
        return fields.filter { $0.key.hasPrefix(Field.nextNumber) }.compactMap(\.value.value.intValue).max() ?? 1
    }

    /// Keeps `number` as this replica's next number, in a field of its own, when it is higher than its last.
    private mutating func keepNextNumber(_ number: Int, now: Int64) {
        let field = "\(Field.nextNumber).\(replica.id)"
        guard number > replica.value(of: field, in: Self.backlogRecord)?.intValue ?? 0 else { return }
        replica.write(.number(Double(number)), to: field, of: Self.backlogRecord, now: now)
    }

    /// The fields of a task's text, as a removed task keeps them: empty.
    private static let emptyText: [(String, JSONValue)] = [
        (Field.title, .string("")), (Field.body, .string("")), (Field.label, .null), (Field.projects, .array([])),
    ]

    /// Writes a task's fields to `record`, the ones that changed.
    private mutating func write(_ task: BacklogTask, as record: String, order: Double?, now: Int64) {
        guard let fields = Self.fields(of: task) else { return }
        for (field, value) in fields.sorted(by: { $0.key < $1.key }) {
            replica.write(value, to: field, of: record, now: now)
        }
        if let order { replica.write(.number(order), to: Field.order, of: record, now: now) }
    }

    /// The order between two neighbours' orders, either `nil` at an end of the list.
    static func order(between lower: Double?, and upper: Double?) -> Double {
        switch (lower, upper) {
        case (nil, nil): return 0
        case (let lower?, nil): return lower + 1
        case (nil, let upper?): return upper - 1
        case (let lower?, let upper?):
            let middle = lower / 2 + upper / 2
            // Neighbours of one order, or too close for a number between: the new task takes the lower's order, and
            // ids order the two.
            return middle > lower && middle < upper ? middle : lower
        }
    }

    private static func newRecord() -> String {
        UUID().uuidString.lowercased()
    }

    /// A task's fields as the replica keeps them; `nil` when the task does not encode.
    private static func fields(of task: BacklogTask) -> [String: JSONValue]? {
        guard let object = (try? JSONValue(encoding: task))?.objectValue else { return nil }
        var state: [String: JSONValue] = [:]
        for key in Field.stateKeys { state[key] = object[key] }
        return [
            Field.number: object[Field.number] ?? .null,
            Field.title: object[Field.title] ?? .string(""),
            Field.body: object[Field.body] ?? .string(""),
            Field.label: object[Field.label] ?? .null,
            Field.projects: object[Field.projects] ?? .array([]),
            Field.createdAt: object[Field.createdAt] ?? .null,
            Field.state: .object(state),
        ]
    }

    /// The task a record's fields make; `nil` when they make none this Drakkar reads.
    private static func task(of fields: [String: Replica.Stamped]) -> BacklogTask? {
        var object: [String: JSONValue] = [:]
        for field in [Field.number, Field.title, Field.body, Field.label, Field.projects, Field.createdAt] {
            if let value = fields[field]?.value, !value.isNull { object[field] = value }
        }
        for (key, value) in fields[Field.state]?.value.objectValue ?? [:] where !value.isNull {
            object[key] = value
        }
        return try? JSONValue.object(object).decode(BacklogTask.self)
    }
}
