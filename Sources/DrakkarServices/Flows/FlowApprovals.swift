import CryptoKit
import DrakkarCore
import Foundation
import os

/// The flow lines the user allowed to run, kept on this Mac in `<AppSupport>/flow-approvals.json`.
///
/// The file lives outside `flows/` on purpose: anything that can write a line file, claude's own
/// file tools included, must not be able to approve the command in it. An approval is the SHA-256 of
/// ``FlowLine/approvalText(inFlow:)``, so a line whose command or hook changes by one byte waits for
/// Allow again.
package struct FlowApprovals: Sendable {
    private static let log = Logger(subsystem: "dev.drakkar", category: "flows")

    /// Name of the approvals file in the Application Support folder.
    package static let fileName = "flow-approvals.json"

    private let file: URL
    /// Approval keys, see ``key(for:inFlow:)``.
    package private(set) var keys: Set<String>

    /// Reads the approvals in `folder`; a missing or unreadable file approves nothing.
    package static func read(folder: AppSupportFolder) -> FlowApprovals {
        let file = folder.file(fileName)
        do {
            guard let data = try JSONFile.read(file) else { return FlowApprovals(file: file, keys: []) }
            let stored = try JSONDecoder().decode(Stored.self, from: data)
            return FlowApprovals(file: file, keys: Set(stored.approved))
        } catch {
            // Losing approvals only asks again; it never lets a command run unapproved.
            log.error(
                "Unreadable flow approvals, nothing is approved: \(ErrorKind.of(error), privacy: .public) \(error, privacy: .private)"
            )
            return FlowApprovals(file: file, keys: [])
        }
    }

    /// The key an approval of `line` in `flow` is stored under, `nil` when the line runs nothing.
    package static func key(for line: FlowLine, inFlow flow: String) -> String? {
        line.approvalText(inFlow: flow).map { text in
            SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }

    /// Whether `line` may run: it runs nothing, or the user allowed its current text.
    package func isApproved(_ line: FlowLine, inFlow flow: String) -> Bool {
        guard let key = Self.key(for: line, inFlow: flow) else { return true }
        return keys.contains(key)
    }

    /// Records the approval `key` and saves the file.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    package mutating func approve(_ key: String) throws(PersistenceError) {
        guard !keys.contains(key) else { return }
        var updated = keys
        updated.insert(key)
        try save(updated)
    }

    /// Removes the approval `key` and saves the file.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    package mutating func revoke(_ key: String) throws(PersistenceError) {
        guard keys.contains(key) else { return }
        var updated = keys
        updated.remove(key)
        try save(updated)
    }

    private mutating func save(_ updated: Set<String>) throws(PersistenceError) {
        try JSONFile.write(JSONFile.encode(Stored(approved: updated.sorted()), for: file), to: file)
        keys = updated
    }

    private struct Stored: Codable {
        var version = 1
        var approved: [String]
    }
}
