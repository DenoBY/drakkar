#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Keeps what Drakkar knows about each project between launches, on the host of its machine.
package protocol ProjectPreferencesStorage: Sendable {
    /// Reads what is kept for every project, with every change kept before.
    ///
    /// - Returns: The entries in the order they are kept, empty when none are; `nil` when they cannot be read.
    func load() async -> [ProjectPreferences]?

    /// Keeps the change from `previous` to `entry`, setting by setting, over what other clients changed.
    ///
    /// The entry then goes last, and an entry with nothing in it is dropped. Changes go out a moment
    /// later, off the caller's actor, one after the other.
    ///
    /// - Parameters:
    ///   - entry: The project's entry after the change.
    ///   - previous: The entry before it, as the caller last loaded or kept it.
    func keep(_ entry: ProjectPreferences, previous: ProjectPreferences)

    /// Sends what waits to be kept and returns once it is.
    func flush() async

    /// Returns the roots of the projects whose entry another client changed, as the host tells them: `nil` when
    /// the host cannot tell which, as when the subscription starts, so any may have changed.
    func changes() -> AsyncStream<URL?>

    /// Gives `next`, which takes this storage's place, the changes that did not reach the machine yet: they go out
    /// through it, and this one sends nothing more of them.
    func handOver(to next: any ProjectPreferencesStorage)
}

extension ProjectPreferencesStorage {
    /// No other client changes the entries.
    package func changes() -> AsyncStream<URL?> {
        AsyncStream { $0.finish() }
    }

    /// A storage that keeps each change as it is made holds none to hand over.
    package func handOver(to next: any ProjectPreferencesStorage) {}
}

/// The settings of one project's entry one client changed: the host lays them over its own entry, so the
/// settings other clients changed stay.
package struct ProjectPreferencesChange: Codable, Sendable, Hashable {
    /// The project's root, as the entry names it.
    package var root: URL
    /// The settings with a new value, by their key in the entry.
    package var values: [String: JSONValue]
    /// The settings back at their default, which the entry no longer holds.
    package var removed: [String]

    package init(root: URL, values: [String: JSONValue], removed: [String]) {
        self.root = root
        self.values = values
        self.removed = removed
    }

    /// The settings that differ between `old` and `new`, by the keys they are kept under.
    ///
    /// - Throws: When an entry does not encode.
    package init(from old: ProjectPreferences, to new: ProjectPreferences) throws {
        let before = try Self.fields(of: old)
        let after = try Self.fields(of: new)
        root = new.root
        values = after.filter { before[$0.key] != $0.value }
        removed = before.keys.filter { after[$0] == nil }.sorted()
    }

    /// True when it changes no setting.
    package var isEmpty: Bool { values.isEmpty && removed.isEmpty }

    /// Returns `entries` with the change laid over the project's: the entry goes last, as an entry kept
    /// does, and one left with nothing in it is gone.
    ///
    /// - Parameters:
    ///   - entries: The entries as the host keeps them.
    ///   - key: The project a root names: entries whose roots have one key are one project's.
    /// - Returns: The new entries.
    /// - Throws: When the changed entry does not decode.
    package func applied(
        to entries: [ProjectPreferences],
        key: (URL) -> String = Self.key(of:)
    ) throws -> [ProjectPreferences] {
        let project = key(root)
        var fields = try entries.last { key($0.root) == project }.map(Self.fields(of:)) ?? [:]
        for name in removed { fields[name] = nil }
        fields.merge(values) { _, new in new }
        fields["root"] = try Self.fields(of: ProjectPreferences(root: root))["root"]
        let entry = try JSONDecoder().decode(
            ProjectPreferences.self,
            from: JSONEncoder().encode(JSONValue.object(fields))
        )
        var entries = entries.filter { key($0.root) != project }
        if !entry.isEmpty { entries.append(entry) }
        return entries
    }

    /// The entry's settings by the keys it is kept under.
    private static func fields(of entry: ProjectPreferences) throws -> [String: JSONValue] {
        guard case .object(let fields) = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(entry))
        else { return [:] }
        return fields
    }

    /// The root's path without a trailing slash: one project however the slash was written.
    package static func key(of root: URL) -> String {
        PathKey.plain(root)
    }
}
