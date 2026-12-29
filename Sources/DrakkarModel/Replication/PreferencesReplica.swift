#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The settings of a project every machine of it shares, by the key a project's entry keeps them under; the
/// others are the machine's own.
///
/// Shared: the lines of the copy list kept the same on every machine (`sharedCopyList`), the names of workspaces, the
/// starred sessions and branches, the Sessions list's filters, the last branch type, the database warning put away and
/// the flow. The machine's own: its copy list (`copyPaths`, `syncPaths`, `removedPresets`: `vendor/` and `.env` differ
/// between machines), setup, full setup and teardown with what waits for Allow and what was allowed or skipped
/// (`approvedCommands`, `skippedCommands`: Allow is given where a command runs), the copy lines waiting for Allow,
/// the answer about language servers (they run on the machine) and where `.drakkar/workspace/` is kept.
///
/// A replica's writes of the keys it no longer shares, such as `copyPaths` from before, are left out of the entry.
package enum SharedPreferences {
    /// How a shared setting comes together from several machines' writes.
    package enum Shape: Sendable, Hashable {
        /// The whole value: the latest write wins.
        case whole
        /// A set of strings: each member is in or out by its latest write, so two machines' stars both stay.
        case set
        /// A map: each key by its latest write.
        case map
    }

    /// The shared settings by key, with their shape.
    package static let keys: [String: Shape] = [
        "sharedCopyList": .whole,
        "workspaceNames": .map,
        "favouriteSessions": .set,
        "favouritesOnly": .whole,
        "sdkSessions": .whole,
        "favouriteBranches": .set,
        "unstarredBranches": .set,
        "lastBranchType": .whole,
        "hideSharedDatabaseWarning": .whole,
        "flow": .whole,
    ]
}

/// The shared settings of one project as one machine's replica of them (``SharedPreferences``): a record per
/// setting, a field per member of a set or key of a map, the field `""` for a whole value.
package struct PreferencesReplica: Codable, Hashable, Sendable {
    package private(set) var replica: Replica

    private static let wholeField = ""

    /// An empty replica of id `id`.
    package init(id: String) {
        replica = Replica(id: id)
    }

    /// How far the replica's journal goes.
    package var position: ReplicaPosition { replica.position }

    /// The writes `position` does not cover.
    package func changes(since position: ReplicaPosition) -> ReplicaChanges {
        replica.changes(since: position)
    }

    /// Lays another replica's changes over this one.
    ///
    /// - Returns: True when a setting changed.
    @discardableResult
    package mutating func apply(_ changes: ReplicaChanges) -> Bool {
        !replica.apply(changes).isEmpty
    }

    /// True for a replica that never had a write.
    package var isUnused: Bool { replica.records.isEmpty }

    /// Takes the shared settings an entry kept before replicas as this replica's writes: only what it set, never a
    /// removal, so it undoes nothing another machine wrote.
    ///
    /// - Parameters:
    ///   - entry: The project's entry as the machine keeps it.
    ///   - now: The wall clock in milliseconds since 1970.
    /// - Returns: True when it wrote any.
    @discardableResult
    package mutating func seed(_ entry: ProjectPreferences, now: Int64) -> Bool {
        let fields = Self.settings(of: entry)
        var wrote = false
        for (key, shape) in SharedPreferences.keys.sorted(by: { $0.key < $1.key }) {
            guard let value = fields[key], !Self.isDefault(value, shape: shape) else { continue }
            let held = replica.records[key] ?? [:]
            switch shape {
            case .whole:
                guard held[Self.wholeField] == nil else { continue }
                wrote = replica.write(value, to: Self.wholeField, of: key, now: now) || wrote
            case .set:
                for member in Set((value.arrayValue ?? []).compactMap(\.stringValue)).sorted() where held[member] == nil
                {
                    wrote = replica.write(.bool(true), to: member, of: key, now: now) || wrote
                }
            case .map:
                for (name, value) in (value.objectValue ?? [:]).sorted(by: { $0.key < $1.key }) where held[name] == nil
                {
                    wrote = replica.write(value, to: name, of: key, now: now) || wrote
                }
            }
        }
        return wrote
    }

    /// Takes the shared settings among `keys` of `entry` as this replica's writes where they differ from what it
    /// holds: the settings a change of the entry named, a removal too.
    ///
    /// - Parameters:
    ///   - entry: The project's entry after the change.
    ///   - keys: The keys the change named; the machine's own settings among them are left out.
    ///   - now: The wall clock in milliseconds since 1970.
    /// - Returns: True when it wrote any.
    @discardableResult
    package mutating func record(_ entry: ProjectPreferences, keys: some Sequence<String>, now: Int64) -> Bool {
        let fields = Self.settings(of: entry)
        var wrote = false
        for key in Set(keys).sorted() {
            guard let shape = SharedPreferences.keys[key] else { continue }
            let value = fields[key] ?? .null
            switch shape {
            case .whole:
                // A setting at its default is no word on it: a machine that never set it does not undo another's.
                let value = Self.isDefault(value, shape: .whole) ? JSONValue.null : value
                if replica.value(of: Self.wholeField, in: key) ?? .null != value {
                    wrote = replica.write(value, to: Self.wholeField, of: key, now: now) || wrote
                }
            case .set:
                let members = Set((value.arrayValue ?? []).compactMap(\.stringValue))
                let held = self.members(of: key)
                for member in members.subtracting(held).sorted() {
                    wrote = replica.write(.bool(true), to: member, of: key, now: now) || wrote
                }
                for member in held.subtracting(members).sorted() {
                    wrote = replica.write(.bool(false), to: member, of: key, now: now) || wrote
                }
            case .map:
                let map = value.objectValue ?? [:]
                let held = self.map(of: key)
                for (name, value) in map.sorted(by: { $0.key < $1.key }) where held[name] != value {
                    wrote = replica.write(value, to: name, of: key, now: now) || wrote
                }
                for name in held.keys.sorted() where map[name] == nil {
                    wrote = replica.write(.null, to: name, of: key, now: now) || wrote
                }
            }
        }
        return wrote
    }

    /// Returns the change that brings the shared settings of `entry` to what the replica holds.
    ///
    /// - Parameter entry: The project's entry as the machine keeps it.
    /// - Returns: The change; `nil` when they are the same.
    package func change(of entry: ProjectPreferences) -> ProjectPreferencesChange? {
        let fields = Self.settings(of: entry)
        var values: [String: JSONValue] = [:]
        var removed: [String] = []
        for (key, shape) in SharedPreferences.keys {
            let held: JSONValue? =
                switch shape {
                case .whole:
                    replica.value(of: Self.wholeField, in: key).flatMap { $0.isNull ? nil : $0 }
                case .set:
                    members(of: key).isEmpty ? nil : .array(members(of: key).sorted().map(JSONValue.string))
                case .map:
                    map(of: key).isEmpty ? nil : .object(map(of: key))
                }
            if let held {
                if !Self.same(fields[key], held, shape: shape) { values[key] = held }
            } else if let value = fields[key], !Self.isDefault(value, shape: shape) {
                removed.append(key)
            }
        }
        guard !values.isEmpty || !removed.isEmpty else { return nil }
        return ProjectPreferencesChange(root: entry.root, values: values, removed: removed.sorted())
    }

    private func members(of key: String) -> Set<String> {
        Set((replica.records[key] ?? [:]).filter { $0.value.value == .bool(true) }.keys)
    }

    private func map(of key: String) -> [String: JSONValue] {
        (replica.records[key] ?? [:]).compactMapValues { $0.value.isNull ? nil : $0.value }
    }

    /// The entry's settings by the key it keeps them under.
    private static func settings(of entry: ProjectPreferences) -> [String: JSONValue] {
        (try? JSONValue(encoding: entry))?.objectValue ?? [:]
    }

    /// True for the value an entry holds for a setting at its default.
    ///
    /// None or false for a whole value, no member, no key; an empty Copy list is not the default list.
    private static func isDefault(_ value: JSONValue, shape: SharedPreferences.Shape) -> Bool {
        switch shape {
        case .whole: value.isNull || value == .bool(false)
        case .set: value.arrayValue?.isEmpty ?? true
        case .map: value.objectValue?.isEmpty ?? true
        }
    }

    private static func same(_ value: JSONValue?, _ held: JSONValue, shape: SharedPreferences.Shape) -> Bool {
        guard let value else { return false }
        if shape == .set {
            return Set((value.arrayValue ?? []).compactMap(\.stringValue))
                == Set((held.arrayValue ?? []).compactMap(\.stringValue))
        }
        return value == held
    }
}
