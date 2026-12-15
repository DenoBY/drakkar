import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// The flow lines the user allowed to run, kept on this Mac in `<AppSupport>/flow-approvals.json`.
///
/// The file lives outside `flows/` on purpose: anything that can write a line file, the agent's own
/// file tools included, must not be able to approve the command in it. An approval is the SHA-256 of
/// ``FlowLine/approvalText(inFlow:loading:)``, so a line whose command or hook changes by one byte waits for
/// Allow again.
package struct FlowApprovals: Sendable {
    private static let log = DrakkarLog(.flows)

    /// Name of the approvals file in the Application Support folder.
    package static let fileName = "flow-approvals.json"

    /// How many texts written by agents and not yet allowed are remembered; older ones are forgotten
    /// and then read as changed outside Drakkar.
    static let changeLimit = 200

    private let url: URL
    /// Approval keys, see ``key(for:inFlow:loading:)``.
    package private(set) var keys: Set<String>
    /// Who wrote each text still waiting for Allow, a ``FlowChange/mark`` (an agent, `imported`,
    /// `outside`), by its key.
    ///
    /// It only says who to name on the page; it never approves anything.
    package private(set) var changedBy: [String: String]

    /// Reads the approvals in `folder`; a missing or unreadable file approves nothing.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's Application Support folder.
    ///   - name: The file: ``fileName`` for flow lines, another for the imported plugins, whose keys
    ///     their own store keeps.
    /// - Returns: The approvals, empty when the file is missing, unreadable or a newer Drakkar's.
    package static func read(folder: AppSupportFolder, name: String = fileName) -> FlowApprovals {
        let url = folder.file(name)
        let found = file(url).read()
        // Losing approvals only asks again; it never lets a command run unapproved.
        switch found {
        case .missing, .content:
            break
        case .newer(let version), .older(let version):
            log.error("Flow approvals of version \(version), nothing is approved", detail: name)
        case .unreadable(let reason):
            log.error("Unreadable flow approvals, nothing is approved", detail: "\(name): \(reason)")
        case .broken(let error):
            log.error("Unreadable flow approvals, nothing is approved", error: error, context: name)
        }
        let stored = found.content
        return FlowApprovals(
            url: url,
            keys: Set(stored?.approved ?? []),
            changedBy: stored?.changedBy ?? [:]
        )
    }

    /// The ``FlowChange/mark`` of the current text of `line`, when it waits for Allow and has one.
    package func author(of line: FlowLine, inFlow flow: String, loading: any FlowLoadCommands) -> String? {
        guard let key = Self.key(for: line, inFlow: flow, loading: loading), !keys.contains(key) else { return nil }
        return changedBy[key]
    }

    /// Records that `author` (a ``FlowChange/mark``) wrote the text with approval `key`, and saves the file.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    package mutating func recordChange(_ key: String, by author: String) throws(PersistenceError) {
        guard !keys.contains(key), changedBy[key] != author else { return }
        var changes = changedBy
        changes[key] = author
        if changes.count > Self.changeLimit {
            // Keys carry no time; dropping arbitrary extra entries only loses names, never approvals.
            for extra in changes.keys.filter({ $0 != key }).prefix(changes.count - Self.changeLimit) {
                changes[extra] = nil
            }
        }
        try save(keys, changes)
    }

    /// The key an approval of `line` in `flow` is stored under.
    ///
    /// - Parameters:
    ///   - line: The line.
    ///   - flow: The slug of the flow it belongs to.
    ///   - loading: What the agents run as they load a skill's text.
    /// - Returns: The SHA-256 of its approval text in hex, `nil` when the line runs nothing.
    package static func key(for line: FlowLine, inFlow flow: String, loading: any FlowLoadCommands) -> String? {
        line.approvalText(inFlow: flow, loading: loading).map { Data($0.utf8).sha256Hex }
    }

    /// Whether `line` may run: it runs nothing, or the user allowed its current text.
    package func isApproved(_ line: FlowLine, inFlow flow: String, loading: any FlowLoadCommands) -> Bool {
        guard let key = Self.key(for: line, inFlow: flow, loading: loading) else { return true }
        return keys.contains(key)
    }

    /// Records the approval `key` and saves the file.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    package mutating func approve(_ key: String) throws(PersistenceError) {
        guard !keys.contains(key) else { return }
        var updated = keys
        updated.insert(key)
        var changes = changedBy
        changes[key] = nil
        try save(updated, changes)
    }

    /// Removes the approval `key` and saves the file.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    package mutating func revoke(_ key: String) throws(PersistenceError) {
        guard keys.contains(key) else { return }
        var updated = keys
        updated.remove(key)
        try save(updated, changedBy)
    }

    private mutating func save(_ updated: Set<String>, _ changes: [String: String]) throws(PersistenceError) {
        let stored = Stored(approved: updated.sorted(), changedBy: changes.isEmpty ? nil : changes)
        do throws(VersionedFileError) {
            try Self.file(url).write(stored)
        } catch {
            throw PersistenceError(writing: url, error)
        }
        keys = updated
        changedBy = changes
    }

    private static func file(_ url: URL) -> VersionedFile<Stored> {
        url.lastPathComponent == fileName
            ? VersionedFile(url: url, versions: LineApprovalsVersions.self)
            : VersionedFile(url: url, versions: PluginApprovalsVersions.self)
    }

    private enum LineApprovalsVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    private enum PluginApprovalsVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    /// The file: `{"version": 1, …}`.
    private struct Stored: Codable, Sendable {
        var approved: [String]
        /// Missing in files written before agents were named.
        var changedBy: [String: String]?
    }
}
