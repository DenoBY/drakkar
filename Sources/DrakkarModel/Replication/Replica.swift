#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// One field of one record set to a value: an entry of a replica's journal.
package struct FieldWrite: Codable, Hashable, Sendable {
    /// The record, such as a backlog task's id.
    package var record: String
    package var field: String
    package var value: JSONValue
    /// When it was written, and by which replica.
    package var time: HybridTime

    package init(record: String, field: String, value: JSONValue, time: HybridTime) {
        self.record = record
        self.field = field
        self.value = value
        self.time = time
    }
}

/// How far a replica's journal goes: the latest time of each replica's writes it holds, every earlier write of that
/// replica held too or overwritten by a later one.
package struct ReplicaPosition: Codable, Hashable, Sendable {
    /// The latest time by replica.
    package var latest: [String: HybridTime]

    package init(latest: [String: HybridTime] = [:]) {
        self.latest = latest
    }

    /// True when a write of `time` is held, or overwritten by a later one.
    package func covers(_ time: HybridTime) -> Bool {
        guard let latest = latest[time.node] else { return false }
        return time <= latest
    }

    /// True when it holds everything `other` holds.
    package func covers(_ other: ReplicaPosition) -> Bool {
        other.latest.values.allSatisfy(covers)
    }

    /// Takes in what `other` holds.
    package mutating func merge(_ other: ReplicaPosition) {
        latest.merge(other.latest) { max($0, $1) }
    }
}

/// The writes of a replica another one has not seen, and how far the replica's journal goes.
package struct ReplicaChanges: Codable, Hashable, Sendable {
    /// How far the journal of the replica they come from went: the one that applies them holds that much after.
    package var position: ReplicaPosition
    /// The writes in the order of their times.
    package var writes: [FieldWrite]

    package init(position: ReplicaPosition, writes: [FieldWrite]) {
        self.position = position
        self.writes = writes
    }
}

/// Records of fields that machines change apart and bring together: each field keeps the write with the latest
/// time (last write wins, field by field).
///
/// A replica changes only by writes, its own or another's; applying a write again changes nothing, so changes can
/// go between replicas any number of times through any of them. A field is never forgotten: a record that goes
/// keeps a field saying so, so a write that comes late cannot bring it back.
package struct Replica: Codable, Hashable, Sendable {
    /// A field's value and the time it was written.
    package struct Stamped: Codable, Hashable, Sendable {
        package var value: JSONValue
        package var time: HybridTime
    }

    package private(set) var clock: HybridClock
    package private(set) var position: ReplicaPosition
    /// Each record's fields, by record.
    package private(set) var records: [String: [String: Stamped]]

    /// The replica's own id, which its writes carry.
    package var id: String { clock.node }

    /// An empty replica of id `id`: a new id for each new replica, so a replica that lost its data and starts
    /// again is not taken for the one that wrote before.
    package init(id: String) {
        clock = HybridClock(node: id)
        position = ReplicaPosition()
        records = [:]
    }

    /// The value of a record's field, `nil` when never written.
    package func value(of field: String, in record: String) -> JSONValue? {
        records[record]?[field]?.value
    }

    /// The time a record's field was last written.
    package func time(of field: String, in record: String) -> HybridTime? {
        records[record]?[field]?.time
    }

    /// Sets a field as this replica's write; a field that already has the value is left as it is.
    ///
    /// - Parameters:
    ///   - value: The new value.
    ///   - field: The field.
    ///   - record: Its record.
    ///   - now: The wall clock in milliseconds since 1970.
    /// - Returns: True when the field changed.
    @discardableResult
    package mutating func write(_ value: JSONValue, to field: String, of record: String, now: Int64) -> Bool {
        if records[record]?[field]?.value == value { return false }
        let time = clock.tick(now: now)
        records[record, default: [:]][field] = Stamped(value: value, time: time)
        position.latest[id] = time
        return true
    }

    /// The writes `position` does not cover, latest per field: what another replica, as far as `position`, lacks.
    package func changes(since position: ReplicaPosition) -> ReplicaChanges {
        var writes: [FieldWrite] = []
        for (record, fields) in records {
            for (field, stamped) in fields where !position.covers(stamped.time) {
                writes.append(FieldWrite(record: record, field: field, value: stamped.value, time: stamped.time))
            }
        }
        writes.sort { $0.time < $1.time }
        return ReplicaChanges(position: self.position, writes: writes)
    }

    /// Lays another replica's changes over this one's: a field takes a write later than the one it has.
    ///
    /// - Returns: The records whose fields changed.
    @discardableResult
    package mutating func apply(_ changes: ReplicaChanges) -> Set<String> {
        var changed = Set<String>()
        for write in changes.writes {
            clock.observe(write.time)
            if let kept = records[write.record]?[write.field], kept.time >= write.time { continue }
            records[write.record, default: [:]][write.field] = Stamped(value: write.value, time: write.time)
            changed.insert(write.record)
        }
        // A replica that lost its data comes back by its id: its next writes must still be later than the ones
        // others hold from it.
        for time in changes.position.latest.values { clock.observe(time) }
        position.merge(changes.position)
        return changed
    }
}
