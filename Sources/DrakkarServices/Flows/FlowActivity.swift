import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// Which lines of each flow worked when Drakkar last read or changed the flows, kept on this Mac in
/// `<AppSupport>/flow-activity.json`, outside `flows/`.
///
/// A line turned on in its file while Drakkar was not running looks on disk just like one the user
/// turned on, so the state Drakkar last knew is kept here: a line that works now and did not then
/// waits for Allow again, as for an edit outside Drakkar while it runs.
struct FlowActivity: Sendable, Hashable {
    private static let log = DrakkarLog(.flows)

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
        let found = file(in: folder).read()
        switch found {
        case .missing, .content:
            break
        case .newer(let version), .older(let version):
            log.error("Flow activity of version \(version), flows on disk taken as known")
        case .unreadable(let reason):
            log.error("Unreadable flow activity, flows on disk taken as known", detail: reason)
        case .broken(let error):
            log.error("Unreadable flow activity, flows on disk taken as known", error: error)
        }
        return found.content.map(FlowActivity.init(stored:))
    }

    /// Writes the activity to `folder`; a broken file is set aside first, and one that could not be is not written
    /// over.
    ///
    /// - Throws: `PersistenceError.writeFailed`, `.readFailed`, `.unsupportedVersion` over a newer Drakkar's file.
    func write(folder: AppSupportFolder) throws(PersistenceError) {
        let file = Self.file(in: folder)
        do throws(VersionedFileError) {
            _ = try file.contentToChange()
            try file.write(Stored(flows: flows))
        } catch {
            throw PersistenceError(writing: file.url, error)
        }
    }

    /// The file: `{"version": 1, …}`.
    static func file(in folder: AppSupportFolder) -> VersionedFile<Stored> {
        VersionedFile(url: folder.file(fileName), versions: Versions.self)
    }

    private enum Versions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.cache

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    private init(stored: Stored) {
        flows = stored.flows
    }

    struct Stored: Codable, Sendable {
        var flows: [String: Lines]
    }
}
