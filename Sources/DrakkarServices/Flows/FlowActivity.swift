import DrakkarModel
import Foundation
import os

/// Which lines of each flow worked when Drakkar last read or changed the flows, kept on this Mac in
/// `<AppSupport>/flow-activity.json`, outside `flows/`.
///
/// A line turned on in its file while Drakkar was not running looks on disk just like one the user
/// turned on, so the state Drakkar last knew is kept here: a line that works now and did not then
/// waits for Allow again, as for an edit outside Drakkar while it runs.
struct FlowActivity: Sendable, Hashable {
    private static let log = Logger(subsystem: "dev.drakkar", category: "flows")

    /// Name of the file in the Application Support folder.
    static let fileName = "flow-activity.json"

    /// The lines of one flow.
    struct Lines: Sendable, Hashable, Codable {
        /// Lines that work, by id.
        var active: [String] = []
        /// Lines that would work if every set were on, as `<line> <set>`, the set empty for none.
        var armed: [String] = []
    }

    /// By flow slug.
    private(set) var flows: [String: Lines]

    /// The lines of `flows` as they work now.
    init(flows: [Flow]) {
        var lines: [String: Lines] = [:]
        for flow in flows {
            lines[flow.slug] = Lines(
                active: flow.lines.filter(flow.isActive).map(\.id).sorted(),
                armed: flow.lines.filter(flow.isArmed).map { Self.armed($0, in: flow) }.sorted()
            )
        }
        self.flows = lines
    }

    /// The lines of `flow` that work, or would work with every set on, now but did not then, as
    /// ``Flow/needsAllowAgain(from:)`` finds them; a flow not known then counts as empty.
    func newlyWorking(in flow: Flow) -> [FlowLine] {
        let before = flows[flow.slug] ?? Lines()
        let active = Set(before.active)
        let armed = Set(before.armed)
        return flow.lines.filter { line in
            if flow.isActive(line) { return !active.contains(line.id) }
            return flow.isArmed(line) && !armed.contains(Self.armed(line, in: flow))
        }
    }

    private static func armed(_ line: FlowLine, in flow: Flow) -> String {
        "\(line.id) \(flow.setOf(line) ?? "")"
    }

    /// The activity kept in `folder`, `nil` when there is none yet or it cannot be read: then the
    /// flows on disk are taken as known.
    ///
    /// Failing open is deliberate: the file sits next to `flow-approvals.json`, and whatever can
    /// break or delete this one can write approvals into that one.
    static func read(folder: AppSupportFolder) -> FlowActivity? {
        let file = folder.file(fileName)
        do {
            guard let data = try JSONFile.read(file) else { return nil }
            return FlowActivity(stored: try JSONDecoder().decode(Stored.self, from: data))
        } catch {
            log.error(
                "Unreadable flow activity, flows on disk taken as known: \(ErrorKind.of(error), privacy: .public) \(error, privacy: .private)"
            )
            return nil
        }
    }

    /// Writes the activity to `folder`.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    func write(folder: AppSupportFolder) throws(PersistenceError) {
        let file = folder.file(Self.fileName)
        try JSONFile.write(JSONFile.encode(Stored(flows: flows), for: file), to: file)
    }

    private init(stored: Stored) {
        flows = stored.flows
    }

    private struct Stored: Codable {
        var version = 1
        var flows: [String: Lines]
    }
}
